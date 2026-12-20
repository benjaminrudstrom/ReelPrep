import AVFoundation
import CryptoKit
import Foundation
import Vision
import ReelCore

/// Measures how the camera moved over a clip, for the steadying (Vision's image registration, frame to frame, on a
/// small upright copy of the picture). Runs on the Mac, no network. Read from the preview copy when there is one
/// (small, quick to decode), else the clip. Kept in ~/Library/Caches/ReelPrep/Motion, keyed like the proxies.
public enum MotionAnalyzer {
    public static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/ReelPrep/Motion", isDirectory: true)
    }

    /// Bumped when the analysis changes, so older results are made again.
    static let version = 1

    public static func cacheURL(for clip: URL, folder: URL = MotionAnalyzer.folder) -> URL {
        let v = try? clip.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let key = "\(version)|\(clip.standardizedFileURL.path)|\(v?.fileSize ?? 0)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        let h = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(h + ".json")
    }

    /// The clip's camera path if it was measured before.
    public static func cached(for clip: URL, folder: URL = MotionAnalyzer.folder) -> CameraPath? {
        guard let data = try? Data(contentsOf: cacheURL(for: clip, folder: folder)) else { return nil }
        return try? JSONDecoder().decode(CameraPath.self, from: data)
    }

    /// The clip's camera path: kept, or measured on `source` (its preview copy, same timing) and kept.
    public static func path(for clip: URL, source: URL? = nil, folder: URL = MotionAnalyzer.folder,
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> CameraPath {
        if let p = cached(for: clip, folder: folder) { return p }
        let p = try await measure(source ?? clip, progress: progress)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(p) { try? data.write(to: cacheURL(for: clip, folder: folder), options: .atomic) }
        return p
    }

    /// Measures the camera path of `url`: every frame, upright, scaled so its long side is `maxSide`.
    public static func measure(_ url: URL, maxSide: CGFloat = 480,
                               progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> CameraPath {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaError.unsupported("\(url.lastPathComponent) has no video.")
        }
        let (natural, preferred, minFD, range) = try await track.load(.naturalSize, .preferredTransform, .minFrameDuration, .timeRange)
        let upright = CGRect(origin: .zero, size: natural).applying(preferred)
        let scale = min(1, maxSide / max(abs(upright.width), abs(upright.height)))
        func even(_ v: CGFloat) -> Int { max(2, Int((v * scale / 2).rounded()) * 2) }
        let w = even(abs(upright.width)), h = even(abs(upright.height))

        // Upright and small, as the reader hands the frames over.
        let composition = AVMutableVideoComposition()
        composition.renderSize = CGSize(width: w, height: h)
        composition.frameDuration = minFD.isValid && minFD.seconds > 0 ? minFD : CMTime(value: 1, timescale: 30)
        let instruction = AVMutableVideoCompositionInstruction()
        // The whole asset (its sound may run longer than the picture), or the composition is refused.
        let length = CMTimeMaximum(range.end, try await asset.load(.duration))
        instruction.timeRange = CMTimeRange(start: .zero, duration: length)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(preferred.concatenating(CGAffineTransform(translationX: -upright.minX, y: -upright.minY))
                                    .concatenating(CGAffineTransform(scaleX: scale, y: scale)), at: .zero)
        instruction.layerInstructions = [layer]
        composition.instructions = [instruction]

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw MediaError.unsupported(reader.error?.localizedDescription ?? "can't read") }

        var path = CameraPath(width: Double(w), height: Double(h))
        var previous: CVPixelBuffer?
        let total = max(range.duration.seconds, 0.001), start = range.start.seconds
        var lastReport = -1.0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let frame = CMSampleBufferGetImageBuffer(sample) else { continue }
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds - start
            if let prev = previous {
                let m = register(frame, onto: prev, w: Double(w), h: Double(h))
                path.append(time: t, dx: m.dx, dy: m.dy, turn: m.turn)
            } else {
                path.append(time: t, dx: 0, dy: 0, turn: 0)
            }
            previous = frame
            let p = t / total
            if p - lastReport > 0.02 { lastReport = p; progress(min(p, 1)) }
        }
        if reader.status == .failed { throw MediaError.unsupported(reader.error?.localizedDescription ?? "reading failed") }
        progress(1)
        return path
    }

    /// How `frame` maps onto `previous`: the shift of its centre and its turn (pixels, y up, radians
    /// counter-clockwise). A failed or implausible match counts as no movement.
    static func register(_ frame: CVPixelBuffer, onto previous: CVPixelBuffer, w: Double, h: Double)
        -> (dx: Double, dy: Double, turn: Double) {
        let handler = VNImageRequestHandler(cvPixelBuffer: previous, options: [:])
        let request = VNHomographicImageRegistrationRequest(targetedCVPixelBuffer: frame, options: [:])
        guard (try? handler.perform([request])) != nil,
              let m = (request.results?.first as? VNImageHomographicAlignmentObservation)?.warpTransform else { return (0, 0, 0) }
        // Where the centre lands, and the turn of the upper-left 2×2 part.
        let cx = w / 2, cy = h / 2
        let X = Double(m.columns.0.x) * cx + Double(m.columns.1.x) * cy + Double(m.columns.2.x)
        let Y = Double(m.columns.0.y) * cx + Double(m.columns.1.y) * cy + Double(m.columns.2.y)
        let Z = Double(m.columns.0.z) * cx + Double(m.columns.1.z) * cy + Double(m.columns.2.z)
        guard abs(Z) > 1e-6 else { return (0, 0, 0) }
        let dx = X / Z - cx, dy = Y / Z - cy
        let turn = atan2(Double(m.columns.0.y) - Double(m.columns.1.x), Double(m.columns.0.x) + Double(m.columns.1.y))
        // More than a fifth of the picture or 8° between two frames is a failed match (or a cut), not shake.
        if abs(dx) > w / 5 || abs(dy) > h / 5 || abs(turn) > 8 * .pi / 180 || !dx.isFinite || !dy.isFinite { return (0, 0, 0) }
        return (dx, dy, turn)
    }
}

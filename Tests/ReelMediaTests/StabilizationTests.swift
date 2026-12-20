import AVFoundation
import CoreImage
import Foundation
import Testing
import ReelCore
@testable import ReelMedia

/// The steadying measured on a clip shaken by a known amount: a noise texture moved and turned frame by frame.
@Suite struct MotionAnalyzerTests {
    /// Frame i's picture moved right by `jx[i]`, down by `jy[i]` (pixels) and turned clockwise by `roll[i]` degrees.
    static func writeShakyClip(to url: URL, w: Int, h: Int, jx: [Double], jy: [Double], roll: [Double]) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                           AVVideoWidthKey: w, AVVideoHeightKey: h])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 1.5])
            .transformed(by: CGAffineTransform(scaleX: 3, y: 3))
        let ctx = CIContext()
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        for i in jx.indices {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            let c = CGPoint(x: Double(w) / 2, y: Double(h) / 2)
            // Core Image is y up: down on screen is -y, clockwise is a negative angle.
            let t = CGAffineTransform(translationX: -c.x, y: -c.y)
                .concatenating(CGAffineTransform(rotationAngle: -roll[i] * .pi / 180))
                .concatenating(CGAffineTransform(translationX: c.x + jx[i], y: c.y - jy[i]))
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            ctx.render(noise.transformed(by: t).cropped(to: rect), to: pb!)
            adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    @Test func measuresTheShakeAndSteadiesIt() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let n = 90, w = 480, h = 270
        // Shake: a few pixels each way at a few hertz, a little roll, and no drift.
        let jx: [Double] = (0..<n).map { i -> Double in let t = Double(i); return 6 * sin(t * 1.1) + 3 * sin(t * 2.3) }
        let jy: [Double] = (0..<n).map { i -> Double in 4 * sin(Double(i) * 0.9 + 1) }
        let roll: [Double] = (0..<n).map { i -> Double in 0.6 * sin(Double(i) * 0.7) }
        let url = folder.appendingPathComponent("shaky.mov")
        try await Self.writeShakyClip(to: url, w: w, h: h, jx: jx, jy: jy, roll: roll)

        let p = try await MotionAnalyzer.measure(url, maxSide: 480)
        #expect(p.count == n)
        // The camera went the other way: the picture moved right, so the frame's centre sits left in the first
        // frame's picture; moved down (y up here: the centre sits higher); turned clockwise: the camera rolled
        // counter-clockwise.
        var worst = (x: 0.0, y: 0.0, a: 0.0)
        for i in 0..<n {
            worst.x = max(worst.x, abs((p.x[i] - p.x[0]) + (jx[i] - jx[0])))
            worst.y = max(worst.y, abs((p.y[i] - p.y[0]) - (jy[i] - jy[0])))
            // The roll frame to frame (a noise texture squeezed into H.264 matches less well than a room; summed up it
            // drifts slowly, which the smoothing takes out anyway).
            if i > 0 { worst.a = max(worst.a, abs((p.angle[i] - p.angle[i - 1]) * 180 / .pi - (roll[i] - roll[i - 1]))) }
        }
        #expect(worst.x < 1.5 && worst.y < 1.5 && worst.a < 0.25, "worst error \(worst)")

        // Steadied, each frame is moved back by about its shake (the smooth path is near the average).
        let s = Stabilizer.steadying(p)
        let mx = jx.reduce(0, +) / Double(n), my = jy.reduce(0, +) / Double(n)
        var off = 0.0
        for i in 20..<(n - 20) {
            let ex: Double = s.dx[i] * Double(w) + (jx[i] - mx)
            let ey: Double = s.dy[i] * Double(h) + (jy[i] - my)
            off = max(off, abs(ex), abs(ey))
        }
        #expect(off < 3, "steadied frames are \(off) px off")
        #expect(s.zoom > 1 && s.zoom < 1.12)
    }
}

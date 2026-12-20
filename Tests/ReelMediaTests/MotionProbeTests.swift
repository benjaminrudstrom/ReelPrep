import Foundation
import Testing
import ReelCore
@testable import ReelMedia

/// A look at real clips: REELPREP_MOTION_CLIPS="a.mp4:b.mov" prints each clip's measuring time, zoom and shake.
@Test(.enabled(if: ProcessInfo.processInfo.environment["REELPREP_MOTION_CLIPS"] != nil))
func motionOnRealClips() async throws {
    for path in ProcessInfo.processInfo.environment["REELPREP_MOTION_CLIPS"]!.split(separator: ":") {
        let url = URL(fileURLWithPath: String(path))
        let source = Proxies.exists(for: url) ? Proxies.url(for: url) : url
        let t0 = Date()
        let p = try await MotionAnalyzer.measure(source)
        let secs = Date().timeIntervalSince(t0)
        let s = Stabilizer.steadying(p)
        func rms(_ v: [Double]) -> Double { (v.map { $0 * $0 }.reduce(0, +) / Double(max(v.count, 1))).squareRoot() }
        print(String(format: "%@ (%@): %d frames in %.1f s, zoom %.3f, shake x %.2f %% y %.2f %% roll %.2f°",
                     url.lastPathComponent, source == url ? "original" : "proxy", p.count, secs, s.zoom,
                     rms(s.dx) * 100, rms(s.dy) * 100, rms(s.angle) * 180 / .pi))
    }
}

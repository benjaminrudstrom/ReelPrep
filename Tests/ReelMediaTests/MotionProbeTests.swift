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
        let s = Stabilizer.steadying(p), k = s.shake
        print(String(format: "%@: %d frames in %.1f s, jitter x %.3f %% y %.3f %% roll %.3f° -> %@, zoom %.3f",
                     url.lastPathComponent, p.count, secs, k.x, k.y, k.roll, k.isShaky ? "steadied" : "left alone", s.zoom))
    }
}

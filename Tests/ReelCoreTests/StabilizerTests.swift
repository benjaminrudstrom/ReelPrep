import CoreGraphics
import Foundation
import Testing
@testable import ReelCore

@Suite struct StabilizerTests {
    static func path(_ n: Int, x: (Int) -> Double, y: (Int) -> Double = { _ in 0 }, a: (Int) -> Double = { _ in 0 }) -> CameraPath {
        CameraPath(width: 480, height: 270, times: (0..<n).map { Double($0) / 30 },
                   x: (0..<n).map(x), y: (0..<n).map(y), angle: (0..<n).map(a))
    }

    @Test func aSteadyPanIsFollowedNotFought() {
        // The camera turning at an even pace: nothing to steady, no zoom.
        let s = Stabilizer.steadying(Self.path(120, x: { Double($0) * 2 }, y: { Double($0) * -0.5 }))
        #expect(s.dx.allSatisfy { abs($0) < 1e-9 } && s.dy.allSatisfy { abs($0) < 1e-9 })
        #expect(abs(s.zoom - 1) < 1e-9)
    }

    @Test func shakeIsTakenOutAndTheZoomCoversIt() {
        let s = Stabilizer.steadying(Self.path(300, x: { 5 * sin(Double($0) * 1.3) }))
        // Moved with the camera's shake: the camera went right, so the picture slid left and is moved back right.
        for i in 100..<200 { #expect(abs(s.dx[i] * 480 - 5 * sin(Double(i) * 1.3)) < 0.2) }
        // A pure sideways shift t needs zoom (w/2) / (w/2 - |t|).
        let biggest = s.dx.map { abs($0) * 480 }.max()!
        #expect(abs(s.zoom - 240 / (240 - biggest)) < 1e-6)
    }

    @Test func aBigSwingIsLimitedToTheMostZoom() {
        // A jerk of a fifth of the picture: steadying it fully would need far more than the most zoom.
        let s = Stabilizer.steadying(Self.path(120, x: { $0 < 60 ? 0 : 96 }))
        #expect(s.zoom <= Stabilizer.maxZoom + 1e-9)
        #expect(Stabilizer.zoomNeeded(s, w: 480, h: 270) <= Stabilizer.maxZoom + 1e-9)
    }

    @Test func pathAddsUpTheFrameToFrameMoves() {
        var p = CameraPath(width: 100, height: 100)
        p.append(time: 0, dx: 0, dy: 0, turn: 0)
        p.append(time: 1, dx: 10, dy: 0, turn: .pi / 2)
        // Turned a quarter turn: the next move to the right lands upwards in the first frame's picture.
        p.append(time: 2, dx: 10, dy: 0, turn: 0)
        #expect(abs(p.x[2] - 60) < 1e-9 && abs(p.y[2] - 60) < 1e-9)
        #expect(abs(p.angle[2] - .pi / 2) < 1e-9)
    }

    @Test func correctionBetweenFramesIsInterpolated() {
        let s = Steadying(times: [0, 1], dx: [0, 0.1], dy: [0.2, 0], angle: [0, 0.02], zoom: 1.05)
        let c = s.at(0.5)
        #expect(abs(c.dx - 0.05) < 1e-12 && abs(c.dy - 0.1) < 1e-12 && abs(c.angle - 0.01) < 1e-12)
        // Down on screen is +y with y down, -y with y up.
        let d = s.centredTransform(w: 100, h: 100, at: 0), u = s.centredTransformYUp(w: 100, h: 100, at: 0)
        #expect(abs(d.ty - 20 * 1.05) < 1e-9 && abs(u.ty + 20 * 1.05) < 1e-9)
    }
}

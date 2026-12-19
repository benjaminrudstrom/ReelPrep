import Foundation
import Testing
import FCPXMLKit
@testable import ReelCore

/// Clips filmed turned (portrait written as landscape): framed as the turned clip, exported as a rotation.
@Suite struct TurnTests {
    @Test func sizesAndLabels() {
        #expect(Turn.size(w: 1920, h: 1080, turns: 1) == (1080, 1920))
        #expect(Turn.size(w: 1920, h: 1080, turns: 2) == (1920, 1080))
        #expect(Turn.normalized(-1) == 3 && Turn.normalized(5) == 1)
        #expect(Turn.label(3) == "90° left")
    }

    @Test func aQuarterTurnFillsTheVerticalFrameAtTheFilesOwnSize() {
        // A 1920×1080 clip turned right is 1080×1920: in the vertical frame it needs no scaling at all. Final Cut
        // fills with the file's own size (×1920/1080) and then turns it, so the scale on top is 1080/1920.
        let t = Reframe.centred.fcpTransform(w: 1920, h: 1080, turns: 1, in: .vertical)
        #expect(abs(t.scale - 1080.0 / 1920) < 1e-9)
        #expect(t.rotation == -90)
        #expect(Reframe(angle: 2).clamped(w: 1080, h: 1920, in: .vertical).fcpTransform(w: 1920, h: 1080, turns: 3, in: .vertical).rotation == 92)
        #expect(Reframe.centred.fcpTransform(w: 1920, h: 1080, turns: 2, in: .vertical).rotation == 180)
        // Untouched without a turn.
        #expect(Reframe(zoom: 1.2).fcpTransform(w: 1920, h: 1080, turns: 0, in: .vertical)
                == Reframe(zoom: 1.2).fcpTransform(w: 1920, h: 1080, in: .vertical))
    }

    @Test(arguments: ReelShape.allCases) func turnsComeBackFromTheFCPXML(shape: ReelShape) throws {
        let clips = (0..<4).map { i in
            ClipInfo(url: URL(fileURLWithPath: "/tmp/turn/\(i).mov"), name: "\(i)", duration: RationalTime(10),
                     frameDuration: .fd30, fps: 30, width: 1920, height: 1080)
        }
        let turns = [0: 1, 1: 3, 2: 2]
        let reframes: [Int: Reframe] = [0: Reframe(zoom: 1.3, dx: 60, dy: -40, angle: 3, push: 2), 1: Reframe(angle: -2.5),
                                        2: Reframe(zoom: 1.1, dy: 30)]
        let beats = (1...60).map { Double($0) * 0.5 }
        let plan = EditPlanner.plan(clips: clips, beats: beats, songDuration: 30, settings: PlanSettings())
        var transforms: [Int: FCPTransform] = [:]
        var want: [Int: Reframe] = [:]
        for (i, c) in clips.enumerated() {
            let (w, h) = Turn.size(w: Double(c.width), h: Double(c.height), turns: turns[i] ?? 0)
            want[i] = (reframes[i] ?? .centred).clamped(w: w, h: h, in: shape)
            transforms[i] = want[i]!.fcpTransform(w: Double(c.width), h: Double(c.height), turns: turns[i] ?? 0, in: shape)
        }
        let song = SongInfo(url: URL(fileURLWithPath: "/tmp/turn/song.m4a"), name: "song", duration: RationalTime(30),
                            channels: 2, sampleRate: 44100)
        let timeline = ReelTimelineBuilder.timeline(plan: plan, clips: clips, song: song, logo: nil, settings: PlanSettings(),
                                                    projectName: "Turns", transforms: transforms, format: shape.format)
        let reel = try FCPXMLReader.read(xml: try FCPXMLWriter.document(for: timeline))
        let e = ReelImport.edit(from: reel, clips: clips, beats: beats, songDuration: 30, settings: PlanSettings(), logo: nil,
                                frameWidth: shape.width, frameHeight: shape.height)
        #expect(e.turns == turns)
        for i in clips.indices {
            let w = want[i]!, got = e.reframes[i] ?? .centred
            #expect(abs(got.zoom - w.zoom) < 1e-3 && abs(got.dx - w.dx) < 0.05 && abs(got.dy - w.dy) < 0.05
                    && abs(got.angle - w.angle) < 0.01 && abs(got.push - w.push) < 0.05, "clip \(i): \(got) vs \(w)")
        }
    }
}

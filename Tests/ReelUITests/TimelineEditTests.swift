import Foundation
import Testing
import FCPXMLKit
@testable import ReelCore
@testable import ReelUI

@MainActor @Suite struct TimelineEditTests {
    func clip(_ n: String) -> ClipInfo {
        ClipInfo(url: URL(fileURLWithPath: "/tmp/\(n).mov"), name: n, duration: RationalTime(10), frameDuration: .fd30,
                 fps: 30, width: 1920, height: 1080)
    }

    @Test func insertMovesCutsAlongIntoTheNextEmptySlotAndUndoes() {
        let p = ReelProject()
        let a = clip("A"), b = clip("B"), c = clip("C"), d = clip("D"), gap = ClipInfo.placeholder()
        p.setClipsForTesting([a, b, gap, c, d], excluded: [d.url])
        p.insert(d.url, before: b.url)
        // D goes in before B; B moves along into the empty slot, so C stays where it was.
        #expect(p.clips.map(\.name) == ["A", "D", "B", "C"])
        #expect(!p.excluded.contains(d.url))
        #expect(p.beats.canUndo)
        p.undo()
        #expect(p.clips.map(\.name) == ["A", "B", "Empty", "C", "D"])
        #expect(p.excluded == [d.url])
        p.redo()
        #expect(p.clips.map(\.name) == ["A", "D", "B", "C"])
    }

    @Test func insertWithoutAnEmptySlotPushesTheRestAlong() {
        let p = ReelProject()
        let a = clip("A"), b = clip("B"), c = clip("C"), d = clip("D")
        p.setClipsForTesting([a, b, c, d], excluded: [d.url])
        p.insert(d.url, before: b.url)
        #expect(p.clips.map(\.name) == ["A", "D", "B", "C"])
    }

    @Test func growingCutEatsTheEmptySlotAfterIt() {
        let p = ReelProject()
        p.projectsFolder = nil
        let a = clip("A"), b = clip("B"), c = clip("C"), gap = ClipInfo.placeholder()
        p.setClipsForTesting([a, b, gap, c])
        p.setSongForTesting(SongInfo(url: URL(fileURLWithPath: "/tmp/song.m4a"), name: "song", duration: RationalTime(30),
                                     channels: 2, sampleRate: 44100), beats: (1...59).map { Double($0) * 0.5 })
        p.halfBeatCounts = [a.url: 4, b.url: 4, gap.url: 8, c.url: 4]
        func start(_ u: URL) -> Int64? { p.slot(for: u, in: p.plan)?.startFrame }
        let cAt = start(c.url)
        let r = try! #require(p.beginResize(b.url))
        p.resize(b.url, to: 8, from: r)           // half the slot eaten: C stays put
        #expect(p.halfBeatCounts[gap.url] == 4 && start(c.url) == cAt)
        p.resize(b.url, to: 12, from: r)          // all of it: the slot is gone, C still put
        #expect(!p.clips.contains { $0.url == gap.url } && start(c.url) == cAt)
        p.resize(b.url, to: 14, from: r)          // beyond it: C moves along
        #expect(start(c.url)! > cAt!)
        p.resize(b.url, to: 6, from: r)           // back: the slot comes back where it was
        #expect(p.clips.map(\.url) == [a.url, b.url, gap.url, c.url])
        #expect(p.halfBeatCounts[gap.url] == 6 && start(c.url) == cAt)
    }

    @Test func playerWithoutATimeShowsTheCutsFirstFrame() {
        let c = clip("A")
        let slot = Slot(clipIndex: 0, startFrame: 30, endFrame: 90, halfBeats: 4, sourceIn: RationalTime(1), speed: RationalTime(1))
        let plan = ReelPlan(frameDuration: .fd29_97, slots: [slot], beatFrames: [], songInFrames: 0, warnings: [])
        let cut = CutContext(clip: c, slot: slot, plan: plan)
        #expect(cut.reelFrame(atPlayerSeconds: .nan) == 30)
        #expect(cut.reelFrame(atPlayerSeconds: .infinity) == 30)
        #expect(cut.reelFrame(atPlayerSeconds: 1.5) == 44)
    }

    @Test func clearAllForgetsTheSavedEdit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rp-clear-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let p = ReelProject()
        p.projectsFolder = folder
        p.discard = { try? FileManager.default.removeItem(at: $0) }
        let a = clip("A"), b = clip("B")
        p.setClipsForTesting([a, b])
        p.setSongForTesting(SongInfo(url: URL(fileURLWithPath: "/tmp/song.m4a"), name: "song", duration: RationalTime(30),
                                     channels: 2, sampleRate: 44100), beats: (1...59).map { Double($0) * 0.5 })
        p.autosave()
        let saved = try #require(p.documentURL(for: p.exportFolder))
        #expect(FileManager.default.fileExists(atPath: saved.path))
        p.clearAll()
        #expect(!FileManager.default.fileExists(atPath: saved.path))
        #expect(UserDefaults.standard.string(forKey: "lastProject") == nil)
        #expect(p.clips.isEmpty && p.plan.slots.isEmpty)
    }

    @Test func framingAndBeatEditsShareOneHistory() {
        let p = ReelProject()
        let a = clip("A")
        p.setClipsForTesting([a])
        p.reframes[a.url] = Reframe(zoom: 1.5)
        p.undo()
        #expect(p.reframes[a.url] == nil)
        p.beats.restore(BeatList([1, 2], duration: 10))
        p.clearUndo()   // as after loading a song
        p.beats.beats.add(at: 3)
        #expect(p.beats.canUndo)
        p.beats.undo()   // ⌘Z in the beat editor goes to the project's history
        #expect(p.beats.beats.times == [1, 2])
    }

    @Test func turningAClipFramesItTurnedAndIsSavedAndUndone() throws {
        let p = ReelProject()
        let a = clip("A"), b = clip("B")
        p.setClipsForTesting([a, b])
        // A 1920×1080 clip in the vertical reel: wide, so it can slide left and right.
        p.setFraming(Reframe(zoom: 1.2, dx: 300, angle: 1), for: a)
        p.turn(a.url, by: 1)
        #expect(p.turns(of: a.url) == 1)
        #expect(p.size(of: a) == (1080, 1920))
        // Turned to portrait: it just fills the frame, so the position starts over (zoom and tilt kept).
        #expect(p.reframe(for: a).dx == 0 && p.reframe(for: a).zoom == 1.2 && p.reframe(for: a).angle == 1)
        p.setSongForTesting(SongInfo(url: URL(fileURLWithPath: "/tmp/song.m4a"), name: "song", duration: RationalTime(30),
                                     channels: 2, sampleRate: 44100), beats: (1...59).map { Double($0) * 0.5 })
        let tl = try #require(try p.timeline(name: "T", forFinalCut: false))
        #expect(tl.clips.first?.transform.rotation == -89)   // the turn, plus the 1° tilt counter-clockwise
        // Every clip from the same camera like this one.
        p.setTurns(p.turns(of: a.url), for: [a.url, b.url])
        #expect(p.turns(of: b.url) == 1)
        // Saved and opened.
        let doc = p.document
        #expect(doc.turns == [ReelDocument.key(a.url): 1, ReelDocument.key(b.url): 1])
        #expect(try JSONDecoder().decode(ReelDocument.self, from: JSONEncoder().encode(doc)) == doc)
        // Back to upright, a turn at a time the other way.
        p.turn(a.url, by: -1)
        #expect(p.turns(of: a.url) == 0 && p.document.turns?[ReelDocument.key(a.url)] == nil)
    }

    @Test func stabilizationOffForAClipIsInTheTimelineSavedAndUndone() async throws {
        let p = ReelProject()
        let a = clip("A"), b = clip("B")
        p.setClipsForTesting([a, b])
        p.setSongForTesting(SongInfo(url: URL(fileURLWithPath: "/tmp/song.m4a"), name: "song", duration: RationalTime(30),
                                     channels: 2, sampleRate: 44100), beats: (1...59).map { Double($0) * 0.5 })
        #expect(try #require(try p.timeline(name: "T", forFinalCut: false)).clips.allSatisfy(\.stabilize))
        p.unsteady.insert(a.url)
        let tl = try #require(try p.timeline(name: "T", forFinalCut: false))
        // Final Cut gets no stabilization for A only (its own, in the FCPXML; ReelPrep's in the render).
        #expect(tl.clips.map { tl.assets[$0.assetIndex].url == a.url ? !$0.stabilize : $0.stabilize }.allSatisfy { $0 })
        #expect(p.steadying(for: a.url) == nil)
        let doc = p.document
        #expect(doc.unsteady == [ReelDocument.key(a.url)])
        #expect(try JSONDecoder().decode(ReelDocument.self, from: JSONEncoder().encode(doc)) == doc)
        try await Task.sleep(for: .milliseconds(700))
        p.undo()
        #expect(p.unsteady.isEmpty && p.document.unsteady == nil)
    }

    @Test func eachShapeKeepsItsOwnFramingAndCropsFromLandscape() throws {
        let p = ReelProject()
        let a = clip("A"), b = clip("B")
        let wide = ClipInfo(url: URL(fileURLWithPath: "/tmp/W.mov"), name: "W", duration: RationalTime(10), frameDuration: .fd30,
                            fps: 30, width: 3840, height: 2160)
        p.setClipsForTesting([a, b, wide])
        p.switchShape(to: .landscape, crop: false)
        #expect(p.shape == .landscape)
        p.setFraming(Reframe(zoom: 1.4, dx: 200), for: wide)
        let landscape = p.reframe(for: wide)

        // Crop to vertical: the middle of the landscape framing; then position it left to right.
        p.switchShape(to: .vertical, crop: true)
        #expect(p.shape == .vertical)
        #expect(abs(p.reframe(for: wide).dx - 200 * 16 / 9) < 1e-6 && p.reframe(for: wide).zoom == 1.4)
        p.setFraming(Reframe(zoom: 1.4, dx: -900), for: wide)
        let vertical = p.reframe(for: wide)

        // Back to landscape: the landscape framing as it was, not the vertical position.
        p.switchShape(to: .landscape, crop: false)
        #expect(p.reframe(for: wide) == landscape)
        #expect(p.framing(of: wide, in: .vertical) == vertical)
        // And to vertical again without cropping: the vertical position as set.
        p.switchShape(to: .vertical, crop: false)
        #expect(p.reframe(for: wide) == vertical)

        // Saved and opened: the shape and both framings.
        let doc = p.document
        #expect(doc.shape == .vertical && doc.otherReframes?[ReelDocument.key(wide.url)] == landscape)
        let decoded = try JSONDecoder().decode(ReelDocument.self, from: JSONEncoder().encode(doc))
        #expect(decoded == doc)
        // An edit saved before landscape existed opens vertical.
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as! [String: Any]
        old["shape"] = nil; old["otherReframes"] = nil
        let older = try JSONDecoder().decode(ReelDocument.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(older.shape == nil && older.otherReframes == nil)

        // Undo takes the switches back too (quick changes are one step: here all of them).
        p.undo()
        #expect(p.shape == .vertical && p.reframes.isEmpty && p.shelvedReframes.isEmpty)
        p.redo()
        #expect(p.reframe(for: wide) == vertical && p.framing(of: wide, in: .landscape) == landscape)
    }

    @Test func bothFormatsAreWrittenSideBySide() {
        let p = ReelProject()
        let t = p.targets(URL(fileURLWithPath: "/tmp/x/Main Street 1 landscape.mp4"), both: true)
        #expect(t.map(\.0.lastPathComponent) == ["Main Street 1 vertical.mp4", "Main Street 1 landscape.mp4"])
        #expect(t.map(\.1) == [.vertical, .landscape])
        #expect(p.targets(URL(fileURLWithPath: "/tmp/x/A.fcpxml"), both: false).map(\.0.lastPathComponent) == ["A.fcpxml"])
    }
}

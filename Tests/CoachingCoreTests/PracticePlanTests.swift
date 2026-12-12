import Foundation
import Testing
@testable import NexusCoachingCore

@MainActor
private struct PracticeFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NexusPlanTest-" + UUID().uuidString)
    var url: URL { folder.appendingPathComponent("plans.json") }
    func library(_ role: String = "coach") -> CoachPracticeLibrary {
        CoachPracticeLibrary(personaID: role, fileURL: url)
    }
    func finish() { try? FileManager.default.removeItem(at: folder) }
}

@Suite @MainActor
struct PracticePlanTests {
    @Test func sampleCanBeAdaptedWithoutChangingEitherOriginalDrill() throws {
        let f = PracticeFixture(); defer { f.finish() }
        let library = f.library()
        library.refresh()
        let sample = try #require(PracticePlan.samples.first)
        #expect(PracticePlan.samples.map(\.title) == ["Retake timing", "Back-post rotation"])
        #expect(library.loaded && library.plans.isEmpty)
        var copy = PracticePlan.new(from: sample)
        copy.objective = "  Reset after the first trade.  "
        copy.steps = ["Switch positions.", "", "Call the swing."]
        try library.save(copy, replacing: nil)
        let next = f.library()
        next.refresh()
        let stored = try #require(next.plans.first)
        #expect(stored.id != sample.id && stored.title == sample.title)
        #expect(stored.objective == "Reset after the first trade." && stored.steps == ["Switch positions.", "Call the swing."])
        #expect(PracticePlan.samples[0] == sample)
        var revised = stored
        revised.title = "Delayed retake"
        revised.debrief = "Which cue arrived earlier?"
        try next.save(revised, replacing: stored)
        library.refresh()
        #expect(library.plans == [revised])
        try library.remove(revised)
        next.refresh()
        #expect(next.plans.isEmpty && PracticePlan.samples.count == 2)
    }

    @Test func playerAdminAndUnknownRoleCannotReadSaveOrDelete() throws {
        let f = PracticeFixture(); defer { f.finish() }
        let privileged = f.library()
        let copy = PracticePlan.new(from: PracticePlan.samples[0])
        try privileged.save(copy, replacing: nil)
        let bytes = try Data(contentsOf: f.url)
        for role in ["player", "admin", "guest"] {
            let viewer = f.library(role)
            viewer.refresh()
            #expect(viewer.loadError != nil && viewer.plans.isEmpty)
            #expect(throws: PracticeIssue.access) { try viewer.save(copy, replacing: nil) }
            #expect(throws: PracticeIssue.access) { try viewer.save(copy, replacing: copy) }
            #expect(throws: PracticeIssue.access) { try viewer.remove(copy) }
        }
        #expect(try Data(contentsOf: f.url) == bytes)
    }

    @Test func staleEditorCannotOverwriteOrResurrectAnotherWindowsWork() throws {
        let f = PracticeFixture(); defer { f.finish() }
        let a = f.library(), b = f.library()
        let shared = PracticePlan.new(from: PracticePlan.samples[0])
        try a.save(shared, replacing: nil)
        b.refresh()
        let observed = try #require(b.plans.first)
        var newest = shared
        newest.debrief = "Was there a trade?"
        try a.save(newest, replacing: shared)
        var stale = observed
        stale.objective = "A different objective"
        let before = try Data(contentsOf: f.url)
        #expect(throws: PracticeIssue.changed) { try b.save(stale, replacing: observed) }
        #expect(throws: PracticeIssue.changed) { try b.remove(observed) }
        #expect(try Data(contentsOf: f.url) == before)
        #expect(b.plans == [newest])
        let unrelated = PracticePlan.new(from: PracticePlan.samples[1])
        try b.save(unrelated, replacing: nil)
        try a.remove(newest)
        #expect(throws: PracticeIssue.changed) { try b.save(stale, replacing: newest) }
        #expect(b.plans == [unrelated])
    }

    @Test func formRejectsEmptyLongAndReservedFieldsWithoutWriting() throws {
        let f = PracticeFixture(); defer { f.finish() }
        let library = f.library()
        let initial = PracticePlan.new(from: PracticePlan.samples[0])
        for (key, bad, issue) in [
            (\PracticePlan.title, "\n", PracticeIssue.title), (\.game, "a\nb", .game),
            (\.objective, String(repeating: "a", count: 301), .objective), (\.debrief, "", .debrief)
        ] {
            var draft = initial
            draft[keyPath: key] = bad
            #expect(throws: issue) { try library.save(draft, replacing: nil) }
        }
        for steps in [[" \n"], ["first\nsecond"], [String(repeating: "a", count: 241)], Array(repeating: "One", count: 13)] {
            var draft = initial
            draft.steps = steps
            #expect(throws: PracticeIssue.steps) { try library.save(draft, replacing: nil) }
        }
        #expect(throws: PracticeIssue.changed) { try library.save(PracticePlan.samples[0], replacing: nil) }
        #expect(!FileManager.default.fileExists(atPath: f.url.path))
    }

    @Test func uniquePlanIdentityAndGameTitleAreEnforcedOnSaveAndDecode() throws {
        let f = PracticeFixture(); defer { f.finish() }
        let library = f.library()
        let plan = PracticePlan.new(from: PracticePlan.samples[0])
        try library.save(plan, replacing: nil)
        #expect(throws: PracticeIssue.changed) { try library.save(plan, replacing: nil) }
        var sameName = PracticePlan.new(from: plan)
        sameName.title = " " + plan.title.uppercased() + " "
        #expect(throws: PracticeIssue.duplicate) { try library.save(sameName, replacing: nil) }
        sameName = try sameName.normalized()
        #expect(throws: PracticeIssue.invalidArchive) { try PracticeArchive.validate(PracticeArchive(plans: [plan, sameName])) }
        #expect(throws: PracticeIssue.invalidArchive) { try PracticeArchive.validate(PracticeArchive(plans: [plan, plan])) }
        sameName.game = "Apex Legends"
        try library.save(sameName, replacing: nil)
        #expect(library.plans.count == 2)
    }

    @Test func damagedArchiveBlocksChangesAndCanBeReloadedAfterRepair() throws {
        let f = PracticeFixture(); defer { f.finish() }
        let library = f.library()
        let plan = PracticePlan.new(from: PracticePlan.samples[0])
        try library.save(plan, replacing: nil)
        let healthy = try Data(contentsOf: f.url)
        for damaged in [Data("broken json".utf8), try JSONEncoder().encode(PracticeArchive(version: 2, plans: [])),
                        try JSONEncoder().encode(PracticeArchive(plans: [PracticePlan.samples[0]]))] {
            try damaged.write(to: f.url)
            library.refresh()
            #expect(library.loadError != nil)
            #expect(throws: (any Error).self) { try library.save(plan, replacing: plan) }
            #expect(throws: (any Error).self) { try library.remove(plan) }
            #expect(try Data(contentsOf: f.url) == damaged)
        }
        try healthy.write(to: f.url)
        library.refresh()
        #expect(library.loadError == nil && library.plans == [plan])
    }
}

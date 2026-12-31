#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Testing
@testable import NexusPlatformCore

@Suite @MainActor
struct PlatformTests {
    @Test func transientLayoutDimensionsStayFiniteWithoutChangingNormalSizes() {
        let natural = CGSize(width: 142.5, height: 51)
        #expect(LayoutDimensions.measured(natural) == natural)
        #expect(LayoutDimensions.measured(.zero, fallback: natural) == .zero)
        #expect(LayoutDimensions.proposedWidth(nil) == nil)
        #expect(LayoutDimensions.proposedWidth(-3) == 0)
        #expect(LayoutDimensions.proposedWidth(212.5) == 212.5)
        for bad in [CGFloat.infinity, -CGFloat.infinity, CGFloat.nan, -1] {
            if !bad.isFinite { #expect(LayoutDimensions.proposedWidth(bad) == nil) }
            let raw = CGSize(width: bad, height: bad)
            #expect(LayoutDimensions.measured(raw) == .zero)
            #expect(LayoutDimensions.measured(raw, fallback: natural) == natural)
            #expect(LayoutDimensions.measured(raw, fallback: raw) == .zero)
            #expect(LayoutDimensions.measured(CGSize(width: 16, height: bad)).width == 16)
        }
    }

    @Test func copiedStoreHandlesReadTheSameValidatedBytesAndPreserveFailures() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("choice.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        struct Invalid: Error {}
        let store = NexusJSONStore(fileURL: url, seed: { 2 }, validate: { value in
            guard (1...4).contains(value) else { throw Invalid() }
        })
        let independent = store
        #expect(try store.load() == 2)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try independent.save(3)
        #expect(try store.load() == 3)
        let before = try Data(contentsOf: url)
        #expect(throws: Invalid.self) { try store.save(5) }
        #expect(try Data(contentsOf: url) == before)
        try Data("9".utf8).write(to: url)
        #expect(throws: Invalid.self) { _ = try independent.load() }
        let corrupt = Data("{".utf8)
        try corrupt.write(to: url)
        #expect(throws: DecodingError.self) { _ = try store.load() }
        #expect(try Data(contentsOf: url) == corrupt)
    }

    @Test func eachDemoRunKeepsItsOwnDefaultsAndFilesAcrossRelaunch() throws {
        let run = UUID(), other = UUID()
        let restored = try #require(UUID(uuidString: run.uuidString))
        let root = FileManager.default.temporaryDirectory
        #expect(NexusFiles.demoRoot(root, run: nil) == root)
        #expect(NexusFiles.demoRoot(root, run: run) != NexusFiles.demoRoot(root, run: other))
        #expect(NexusFiles.demoRoot(root, run: run) == NexusFiles.demoRoot(root, run: restored))
        for key in ["session", "reactions"] {
            #expect(NexusFiles.demoKey(key, run: nil) == key)
            #expect(NexusFiles.demoKey(key, run: run) != NexusFiles.demoKey(key, run: other))
            #expect(NexusFiles.demoKey(key, run: run) == NexusFiles.demoKey(key, run: restored))
        }
    }

    @Test func rankingRespectsConsentAndExplainsEveryPoint() {
        let scores = NexusPreferences(games: [" VALORANT "], rank: "Gold", language: "Arabic", style: "Casual", affinityGames: ["Valorant", "Valorant"])
        let match = scores.match(game: "valorant", language: "Arabic", rank: "Gold", style: "Casual")
        #expect(match.score == 9)
        #expect(match.reasons == ["Favourite game", "Arabic language", "Gold rank", "Casual play", "Liked or bookmarked game"])
        #expect(NexusPreferences(enabled: false, games: ["A"]).match(game: "A").reasons.isEmpty)
        #expect(NexusPreferences().match(game: "", language: "", rank: nil, style: nil).score == 0)
    }

    @Test func settingsIsolateRolesAndMergeUnrelatedEdits() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = DeviceSettingsRepository(directory: folder)
        let first = DeviceSettingsModel(persona: .player, repository: repo)
        let second = DeviceSettingsModel(persona: .player, repository: repo)
        first.set(\.acceptsMessages, false)
        second.set(\.appearance, .dark)
        let reloaded = try repo.read(.player)
        #expect(!reloaded.acceptsMessages && reloaded.appearance == .dark)
        #expect(try !first.canReceive("player"))
        #expect(try first.canReceive("coach"))
        #expect(try !first.canReceive("../admin"))
        #expect(try repo.read(.coach) == .standard)
    }

    @Test func damagedPrivacyFileFailsClosedAndRequiresExplicitReset() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = DeviceSettingsRepository(directory: folder)
        try repo.reset(.player)
        let path = folder.appendingPathComponent("settings-player-v1.json")
        let existingWindow = DeviceSettingsModel(persona: .player, repository: repo)
        let bad = Data("broken".utf8)
        try bad.write(to: path)
        existingWindow.set(\.appearance, .dark)
        #expect(existingWindow.unavailable)
        let model = DeviceSettingsModel(persona: .player, repository: repo)
        #expect(model.unavailable)
        #expect(!model.showsTeammate("player"))
        #expect(throws: (any Error).self) { try model.canReceive("player") }
        model.set(\.personalized, false)
        #expect(try Data(contentsOf: path) == bad)
        model.reset()
        #expect(!model.unavailable)
        #expect(try repo.read(.player) == .standard)
    }
}

@Suite @MainActor
struct StudioAppearanceTests {
    @Test func cleanInstallAndExistingSystemChoiceAreDistinct() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let repo = DeviceSettingsRepository(directory: directory)
        #expect(StudioAppearance.migrate(defaults: defaults, directory: directory) == .dark)
        defaults.removeObject(forKey: StudioAppearance.key)
        _ = try repo.update(.player, key: \.appearance, to: .system)
        _ = try repo.update(.admin, key: \.appearance, to: .light)
        #expect(StudioAppearance.migrate(defaults: defaults, active: .player, directory: directory) == .system)
        #expect(StudioAppearance.migrate(defaults: defaults, active: .admin, directory: directory) == .system)
        defaults.set(InterfaceAppearance.light.rawValue, forKey: StudioAppearance.key)
        #expect(StudioAppearance.migrate(defaults: defaults, active: .coach, directory: directory) == .light)
        #expect(try repo.read(.player).appearance == .system)
    }
}

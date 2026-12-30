import Foundation
import Testing
@testable import NexusPlatformCore

@Suite @MainActor
struct PlatformTests {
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

    @Test func settingsTrackDefaultStateAndSaveStatus() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = DeviceSettingsRepository(directory: folder)
        let model = DeviceSettingsModel(persona: .player, repository: repo)
        #expect(model.values.isDefault)
        #expect(model.statusMessage == nil)
        model.set(\.appearance, .dark)
        #expect(!model.values.isDefault)
        #expect(model.statusMessage == "Preference saved.")
        model.reset()
        #expect(model.values.isDefault)
        #expect(model.statusMessage == "Default preferences restored.")
    }
}

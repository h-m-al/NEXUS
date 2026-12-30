import Foundation
import Testing
@testable import NexusDiscoveryCore

@MainActor
private func withDemoDefaults(_ test: (UserDefaults, String) throws -> Void) throws {
    let suite = "NexusDiscoveryTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try test(defaults, suite)
}

@MainActor
struct DemoSessionTests {
    @Test func corruptPersistedRoleIsClearedForNextLaunch() throws {
        try withDemoDefaults { defaults, _ in
            let key = "nexus.demo.session.role.v1"
            defaults.set("root", forKey: key)
            let service = LocalDemoSessionService(defaults: defaults)
            let firstLaunch = DemoSessionViewModel(service: service)
            #expect(firstLaunch.role == nil)
            #expect(firstLaunch.message != nil)
            #expect(defaults.object(forKey: key) == nil)
            let nextLaunch = DemoSessionViewModel(service: service)
            #expect(nextLaunch.role == nil)
            #expect(nextLaunch.message == nil)
        }
    }

    @Test func inSessionRoleSwitchPersistsEachPersonaAndRequiresAnActiveDemo() throws {
        try withDemoDefaults { defaults, _ in
            let service = LocalDemoSessionService(defaults: defaults)
            let session = DemoSessionViewModel(service: service)
            session.switchRole(to: .admin)
            #expect(session.role == nil)
            #expect(try service.restoredRole() == nil)

            try #require(session.enter(mode: .login, email: "player@example.com", password: "sample123",
                                       confirmation: "", selectedRole: .player))
            for role in [DemoRole.coach, .admin, .admin, .player] {
                session.switchRole(to: role)
                #expect(session.role == role)
                #expect(DemoSessionViewModel(service: service).role == role)
            }

            session.signOut()
            session.switchRole(to: .coach)
            #expect(try service.restoredRole() == nil)
        }
    }

    @Test func malformedEmailAndPasswordBoundaries() {
        for email in ["", "@example.com", "a@b", "a@b..com", "a@@b.com", "a @b.com", ".a@b.com", "a,b@b.com", "a<b>@b.com"] {
            #expect(DemoAccessValidation.message(
                mode: .login, email: email, password: "sample123", confirmation: ""
            ) != nil)
        }
        for password in ["", "1234567", "allletters", String(repeating: "1", count: 129)] {
            #expect(DemoAccessValidation.message(
                mode: .login, email: "a@b.com", password: password, confirmation: ""
            ) != nil)
        }
        for password in ["12345678", String(repeating: "1", count: 128)] {
            #expect(DemoAccessValidation.message(
                mode: .login, email: "  a@b.com\n", password: password, confirmation: ""
            ) == nil)
        }
    }

    @Test func registrationMismatchLeavesSessionSignedOut() throws {
        try withDemoDefaults { defaults, suite in
            let model = DemoSessionViewModel(service: LocalDemoSessionService(defaults: defaults))
            #expect(!model.enter(
                mode: .register, email: "sample@example.com", password: "example9",
                confirmation: "different9", selectedRole: .admin
            ))
            #expect(model.role == nil)
            #expect(model.message != nil)
            #expect(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
            #expect(model.enter(
                mode: .register, email: "sample@example.com", password: "example9",
                confirmation: "example9", selectedRole: .admin
            ))
            #expect(model.role == .admin)
        }
    }

    @Test func onlyRoleIsStoredAndSignOutSurvivesReopening() throws {
        try withDemoDefaults { defaults, suite in
            let service = LocalDemoSessionService(defaults: defaults)
            for role in DemoRole.allCases {
                let model = DemoSessionViewModel(service: service)
                #expect(model.role == nil)
                #expect(model.enter(
                    mode: .login, email: "fiction@example.com", password: "fiction123",
                    confirmation: "", selectedRole: role
                ))
                let persisted = try #require(defaults.persistentDomain(forName: suite))
                #expect(persisted.count == 1)
                #expect(persisted.values.first as? String == role.rawValue)
                let reopened = DemoSessionViewModel(service: service)
                #expect(reopened.role == role)
                reopened.signOut()
                #expect(DemoSessionViewModel(service: service).role == nil)
            }
        }
    }

    @Test func unknownPersistedRoleCannotOpenAdminJourney() throws {
        try withDemoDefaults { defaults, _ in
            defaults.set("root", forKey: "nexus.demo.session.role.v1")
            let model = DemoSessionViewModel(service: LocalDemoSessionService(defaults: defaults))
            #expect(model.role == nil)
            #expect(model.message != nil)
        }
    }
}

@MainActor
private final class FailingInteractionStore: HighlightInteractionStore {
    func load(personaID: String) throws -> HighlightInteractions { HighlightInteractions() }
    func save(_ value: HighlightInteractions, personaID: String) throws {
        throw CocoaError(.fileWriteUnknown)
    }
}

@MainActor
struct HighlightFeedTests {
    @Test func removingBookmarkPreservesLikeAcrossReload() throws {
        try withDemoDefaults { defaults, _ in
            let store = LocalHighlightInteractionStore(defaults: defaults)
            let model = HighlightFeedViewModel(personaID: "player", store: store)
            model.load()
            let id = try #require(model.highlights.first?.id)

            model.toggle(.like, id: id)
            model.toggle(.save, id: id)
            #expect(model.interactions.liked == [id])
            #expect(model.interactions.saved == [id])

            model.toggle(.save, id: id)
            #expect(model.interactions.liked == [id])
            #expect(model.interactions.saved.isEmpty)
            #expect(model.visible(favouriteGames: [], savedOnly: true).isEmpty)

            let reopened = HighlightFeedViewModel(personaID: "player", store: store)
            reopened.load()
            #expect(reopened.interactions.liked == [id])
            #expect(reopened.interactions.saved.isEmpty)
        }
    }

    @Test func favouriteGamesMoveFirstWithStableEditorialTies() throws {
        try withDemoDefaults { defaults, _ in
            let model = HighlightFeedViewModel(
                personaID: "player", store: LocalHighlightInteractionStore(defaults: defaults)
            )
            model.load()
            let games = model.visible(favouriteGames: [" apex legends ", "valorant"], savedOnly: false)
                .map(\.game)
            #expect(games == ["VALORANT", "Apex Legends", "Rocket League", "Overwatch 2"])
            #expect(model.visible(favouriteGames: ["Unlisted"], savedOnly: false) == model.highlights)
            #expect(Set(model.highlights.map(\.id)).count == model.highlights.count)
        }
    }

    @Test func reactionsAndSavedFilterSurviveReloadAndAreRoleScoped() throws {
        try withDemoDefaults { defaults, _ in
            let store = LocalHighlightInteractionStore(defaults: defaults)
            let player = HighlightFeedViewModel(personaID: "player", store: store)
            player.load()
            let id = try #require(player.highlights.first?.id)
            #expect(player.visible(favouriteGames: [], savedOnly: true).isEmpty)
            player.toggle(.like, id: id)
            player.toggle(.save, id: id)
            let reopened = HighlightFeedViewModel(personaID: "player", store: store)
            reopened.load()
            #expect(reopened.interactions.liked == [id])
            #expect(reopened.visible(favouriteGames: [], savedOnly: true).map(\.id) == [id])
            let coach = HighlightFeedViewModel(personaID: "coach", store: store)
            coach.load()
            #expect(coach.interactions == HighlightInteractions())
            reopened.toggle(.like, id: id)
            reopened.toggle(.save, id: id)
            #expect(try store.load(personaID: "player") == HighlightInteractions())
        }
    }

    @Test func staleFeedUpdatesPreserveAnotherWindowsEdits() throws {
        try withDemoDefaults { defaults, _ in
            let store = LocalHighlightInteractionStore(defaults: defaults)
            let first = HighlightFeedViewModel(personaID: "player", store: store)
            let second = HighlightFeedViewModel(personaID: "player", store: store)
            first.load()
            second.load()
            let id = try #require(first.highlights.first?.id)
            first.toggle(.like, id: id)
            second.toggle(.save, id: id)
            #expect(second.interactions.liked == [id])
            #expect(second.interactions.saved == [id])
        }
    }

    @Test func missingIDAndSaveFailureDoNotChangeVisibleState() throws {
        let model = HighlightFeedViewModel(personaID: "player", store: FailingInteractionStore())
        model.load()
        model.toggle(.save, id: "removed-entry")
        #expect(model.message == nil)
        model.toggle(.save, id: try #require(model.highlights.first?.id))
        #expect(model.message != nil)
        #expect(model.interactions == HighlightInteractions())
    }

    @Test func resetPreservesAnotherWindowsRecoveredReactions() throws {
        try withDemoDefaults { defaults, _ in
            defaults.set("wrong type", forKey: "nexus.demo.highlights.v1.player")
            let store = LocalHighlightInteractionStore(defaults: defaults)
            let model = HighlightFeedViewModel(personaID: "player", store: store)
            model.load()
            #expect(model.needsReactionReset)
            let recovered = HighlightInteractions(liked: [], saved: ["rl-backboard"])
            try store.save(recovered, personaID: "player")
            model.resetUnreadableReactions()
            #expect(model.interactions == recovered)
        }
    }

    @Test func corruptPreferencesSurviveFailedLoadAndCanBeReset() throws {
        try withDemoDefaults { defaults, _ in
            let key = "nexus.demo.highlights.v1.player"
            let invalid = Data("invalid".utf8)
            defaults.set(invalid, forKey: key)
            let model = HighlightFeedViewModel(
                personaID: "player", store: LocalHighlightInteractionStore(defaults: defaults)
            )
            model.load()
            #expect(!model.loaded)
            #expect(model.message != nil)
            model.toggle(.like, id: "rl-backboard")
            #expect(defaults.data(forKey: key) == invalid)
            #expect(model.needsReactionReset)
            let other = LocalHighlightInteractionStore(defaults: defaults)
            let coachReactions = HighlightInteractions(liked: ["ow-peel"], saved: ["apex-ring"])
            try other.save(coachReactions, personaID: "coach")
            model.resetUnreadableReactions()
            #expect(try other.load(personaID: "player") == HighlightInteractions())
            #expect(try other.load(personaID: "coach") == coachReactions)
            #expect(!model.needsReactionReset)
            #expect(model.loaded)
            #expect(model.message == nil)
        }
    }
}

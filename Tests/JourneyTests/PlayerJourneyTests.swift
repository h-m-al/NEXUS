import Foundation
import Testing
@testable import NexusCommunityCore
@testable import NexusDiscoveryCore

@MainActor
struct PlayerJourneyTests {
    @Test func savedProfileDrivesBothDestinationsAfterSessionRestore() throws {
        let key = "NEXUS-Journey-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer {
            defaults.removePersistentDomain(forName: key)
            try? FileManager.default.removeItem(at: directory)
        }

        let service = LocalDemoSessionService(defaults: defaults)
        let session = DemoSessionViewModel(service: service)
        #expect(session.enter(mode: .login, email: "pilot@example.com", password: "sample123",
                              confirmation: "", selectedRole: .player))
        let persona = try #require(session.role?.rawValue)
        let repo = LocalCommunityRepository(personaID: persona, directory: directory)
        let community = CommunityViewModel(personaID: persona, repository: repo)
        let reactions = LocalHighlightInteractionStore(defaults: defaults)
        let feed = HighlightFeedViewModel(personaID: persona, store: reactions)
        feed.load()
        #expect(feed.visible(favouriteGames: community.favouriteGameNames, savedOnly: false).first?.game == "Rocket League")

        var edit = community.profile
        edit.favouriteGames = [.apex]
        edit.rank = .bronze
        edit.preferredLanguage = .french
        edit.playStyle = .casual
        try community.saveProfile(edit)
        let match = try #require(community.visibleLobbies.first)
        #expect(match.lobby.game == .apex)
        #expect(match.score == 8)
        try community.setJoined(true, lobbyID: match.id)
        let story = try #require(feed.visible(favouriteGames: community.favouriteGameNames, savedOnly: false).first)
        #expect(story.game == "Apex Legends")
        feed.toggle(.save, id: story.id)

        let restored = DemoSessionViewModel(service: service)
        let restoredID = try #require(restored.role?.rawValue)
        let restoredCommunity = CommunityViewModel(personaID: restoredID,
            repository: LocalCommunityRepository(personaID: restoredID, directory: directory))
        let restoredFeed = HighlightFeedViewModel(personaID: restoredID, store: reactions)
        restoredFeed.load()
        #expect(restoredCommunity.profile == edit)
        #expect(restoredCommunity.snapshot.joinedIDs == [match.id])
        #expect(restoredFeed.visible(favouriteGames: restoredCommunity.favouriteGameNames, savedOnly: true) == [story])
        restored.signOut()
        #expect(DemoSessionViewModel(service: service).role == nil)
    }
}

@MainActor
struct ReelSeatJourneyTests {
    @Test func everyUploadTagMapsToAnExactSquadFilter() throws {
        let tags = Set(FirebaseCommunityHighlights.games)
        #expect(tags == Set(CommunityGame.allCases.map(\.rawValue)))
        let mw4 = try #require(CommunityGame(rawValue: "MW4"))
        let filters = LobbyFilters(game: mw4)
        for game in CommunityGame.allCases {
            let draft = SquadDraft(title: "Night crew", goal: "Practice rotations", game: game)
            let squad = try draft.lobby(host: "owner")
            #expect(filters.matches(squad, joinedIDs: []) == (game == mw4))
        }
    }

    @Test func freshAndReturningBahrainPlayer() throws {
        let key = "NEXUS-seat-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer {
            defaults.removePersistentDomain(forName: key)
            try? FileManager.default.removeItem(at: directory)
        }
        let service = LocalDemoSessionService(defaults: defaults)
        let session = DemoSessionViewModel(service: service)
        #expect(session.role == nil)
        try #require(session.enter(mode: .login, email: "pilot@example.com",
                                   password: "sample123", confirmation: "", selectedRole: .player))
        for returning in [false, true] {
            let persona = try #require(DemoSessionViewModel(service: service).role?.rawValue)
            let model = CommunityViewModel(personaID: persona, repository:
                LocalCommunityRepository(personaID: persona, directory: directory))
            let feed = HighlightFeedViewModel(personaID: persona, store: LocalHighlightInteractionStore(defaults: defaults))
            feed.load()
            let clip = try #require(feed.ranked(preferences: model.preferences, savedOnly: false).first?.entry)
            #expect(clip.id == "rl-backboard")
            #expect(clip.title == "The second touch")
            #expect(feed.interactions.saved.contains(clip.id) == returning)
            if !returning { feed.toggle(.save, id: clip.id) }
            #expect(feed.ranked(preferences: model.preferences, savedOnly: true).map(\.id) == [clip.id])
            model.filters.search = "  Bahrain   Arabic Rocket League  "
            let results = model.visibleLobbies
            try #require(results.count == 1)
            let squad = results[0].lobby
            #expect(squad.id == "rl-doubles")
            #expect(squad.language == .arabic)
            #expect(squad.game.rawValue == clip.game)
            let room = LoungeRoom.squad(squad)
            #expect(room.id == "voice-rl-doubles")
            let lounge = LoungeSession(persona: persona, roomID: room.id,
                                        service: LocalLoungeService(), state: model.readDirectory)
            #expect(model.snapshot.joinedIDs.contains(squad.id) == returning)
            if !returning {
                #expect(throws: LoungeError.membershipRequired) { try lounge.join(muted: true) }
                try model.setJoined(true, lobbyID: squad.id)
            }
            #expect(throws: CommunityError.alreadyJoined) { try model.setJoined(true, lobbyID: squad.id) }
            #expect(model.occupiedSeats(in: squad) == 2)
            try lounge.join(muted: true)
            try lounge.join(muted: true)
            #expect(lounge.phase == .joined)
            #expect(lounge.seat?.roomID == room.id)
            #expect(lounge.seat?.muted == true)
            #expect(lounge.participants.count == 1)
            lounge.leave()
            #expect(lounge.seat == nil)
            #expect(model.snapshot.joinedIDs == [squad.id])
            model.filters.search = "Bahrain French"
            #expect(model.visibleLobbies.isEmpty)
        }
    }

    @Test func thirdClipStaysThirdAndRemovalWinsOverRanking() throws {
        let catalog = LocalHighlightRepository.catalog
        let preferences = SquadPreferences(personalized: true, favouriteGame: nil).matching
        func ranked(_ items: [GamingHighlight], _ flags: HighlightInteractions) -> [RankedHighlight] {
            RankedHighlight.feed(items, interactions: flags, preferences: preferences, savedOnly: false)
        }
        var order = HighlightOrder()
        let first = ranked(catalog, .init())
        order.reconcile(first)
        let third = first[2].id
        let flags = HighlightInteractions(liked: [third], saved: [third])
        let updated = ranked(catalog, flags)
        #expect(updated[0].id == third)
        order.reconcile(updated)
        #expect(order.items(updated).map(\.id) == first.map(\.id))
        #expect(order.items(updated)[2].match == updated[0].match)
        let duplicates = updated + [updated[0]]
        #expect(order.items(duplicates).filter { flags.saved.contains($0.id) }.map(\.id) == [third])
        order.reconcile(updated.filter { $0.id != third })
        #expect(!order.ids.contains(third))
        #expect(order.items(updated.filter { $0.id != third }).count == 3)
    }

    @Test func lateReadDuplicateWriteAndAmbiguousSaveRetry() throws {
        var updates = HighlightUpdates()
        let oldRead = updates.beginRead()
        let old = try #require(oldRead)
        let recentRead = updates.beginRead()
        let recent = try #require(recentRead)
        let received = updates.accept(.init(liked: ["val-retake"]), revision: recent)
        let stale = updates.accept(.init(), revision: old)
        #expect(received && !stale)
        let change = HighlightChange(id: "ow-peel", action: .save, selected: true)
        let first = updates.begin(change)
        let request = try #require(first)
        let duplicate = updates.begin(change)
        let blocked = updates.beginRead()
        #expect(duplicate == nil && blocked == nil)
        let failed = updates.complete(request, success: false)
        #expect(failed && updates.reactions.saved.isEmpty)
        #expect(updates.failed == change)
        let second = updates.begin(change)
        let retry = try #require(second)
        let late = updates.complete(request, success: true)
        #expect(!late && updates.pending == retry)
        let success = updates.complete(retry, success: true)
        let repeated = updates.complete(retry, success: true)
        let lateRead = updates.accept(.init(), revision: recent)
        #expect(success && !repeated && !lateRead)
        #expect(updates.failed == nil)
        #expect(updates.reactions == .init(liked: ["val-retake"], saved: ["ow-peel"]))
        let redundant = updates.begin(change)
        #expect(redundant == nil)
        let removal = updates.begin(.init(id: change.id, action: .save, selected: false))
        let unsave = try #require(removal)
        let ambiguous = updates.complete(unsave, success: false)
        #expect(ambiguous && updates.reactions.saved.contains(change.id))
        let reconciliation = updates.beginRead()
        let reconciled = try #require(reconciliation)
        let reconciledOK = updates.accept(.init(), revision: reconciled)
        #expect(reconciledOK && updates.failed == nil && updates.reactions.saved.isEmpty)
    }

    @Test func oneSeatRequestWaitlistPromotionAndDeniedRetry() throws {
        var seat = SquadSeatState()
        func start(_ operation: SquadSeatState.Operation) throws -> UUID {
            let token = seat.begin(operation)
            return try #require(token)
        }
        func finish(_ token: UUID, _ roster: FirebaseSquadMembership.Roster?) {
            let applied = seat.finish(token, roster: roster)
            #expect(applied)
        }
        let first = try start(.refresh)
        finish(first, .init(count: 1, joined: false))
        let joining = try start(.join)
        let duplicate = seat.begin(.join)
        let stale = seat.finish(first, roster: .init(count: 1, joined: true))
        #expect(duplicate == nil && !stale)
        finish(joining, .init(count: 2, joined: false))
        #expect(!seat.permits(squad: "rl-doubles", room: "voice-rl-doubles"))
        let wait = try start(.wait)
        finish(wait, .init(count: 2, joined: false, waitingCount: 2, position: 1))
        let queued = seat.begin(.join)
        let early = seat.begin(.open)
        #expect(queued == nil && early == nil)
        let poll = try start(.refresh)
        finish(poll, .init(count: 2, joined: true))
        #expect(seat.promoted)
        #expect(seat.permits(squad: "rl-doubles", room: "voice-rl-doubles"))
        #expect(!seat.permits(squad: "rl-doubles", room: "voice-rl-rotations"))
        let rejoin = seat.begin(.join)
        #expect(rejoin == nil)
        let check = try start(.open)
        finish(check, nil)
        #expect(!seat.permits(squad: "rl-doubles", room: "voice-rl-doubles"))
        let reload = try start(.refresh)
        finish(reload, .init(count: 1, joined: false))
        _ = try start(.join)
    }

    @Test func failedLocalSaveRetriesTheRequestedValue() throws {
        @MainActor final class Store: HighlightInteractionStore {
            var records = HighlightInteractions()
            var refuse = true
            func load(personaID: String) throws -> HighlightInteractions { records }
            func save(_ value: HighlightInteractions, personaID: String) throws {
                if refuse { throw CocoaError(.fileWriteNoPermission) }
                records = value
            }
        }
        let store = Store()
        let feed = HighlightFeedViewModel(personaID: "player", store: store)
        feed.load()
        let third = feed.highlights[2].id
        feed.toggle(.save, id: third)
        #expect(feed.interactions.saved.isEmpty && feed.message != nil)
        #expect(feed.retryChange?.id == third)
        // A second window reaches the same target while this one is retrying.
        store.records.saved.insert(third)
        store.records.liked.insert("rl-backboard")
        store.refuse = false
        feed.retry()
        feed.retry()
        #expect(feed.retryChange == nil && feed.message == nil)
        #expect(feed.interactions.saved == [third])
        #expect(feed.interactions.liked == ["rl-backboard"])
    }

    @Test func playbackNeverRearmsOnReturnOrStaleVisibility() {
        var playback = ClipPlayback()
        playback.play("rl-backboard")
        playback.play("ow-peel")
        playback.stop("rl-backboard")
        #expect(playback.selection == "ow-peel")
        playback.retain(available: ["rl-backboard"])
        #expect(playback.selection == nil)
        playback.play("ow-peel")
        playback.stop()
        playback.retain(available: ["ow-peel"])
        #expect(playback.selection == nil)
    }
}

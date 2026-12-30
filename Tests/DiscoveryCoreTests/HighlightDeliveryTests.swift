import Foundation
import Testing
@testable import NexusDiscoveryCore

@Suite("Team clip delivery")
struct HighlightDeliveryTests {
    @Test func reportingPlaybackRequiresForwardProgressInTheSameInterval() {
        var clock = PlaybackProgress()
        let samples: [(Double, Bool)] = [
            (.nan, false), (0, false), (0, false), (0.08, true), (5, false), (1, false),
            (1.09, true), (.infinity, false), (1.12, false), (-1, false), (2.5, false), (2.51, true)
        ]
        for (time, expected) in samples {
            let moved = clock.advanced(to: time)
            #expect(moved == expected)
        }
    }

    @Test func publishedClipUsesOnlyThePublicVideoCDN() {
        #expect(HighlightDelivery.cloudURL(assetID: "val-retake", cloud: "team-demo")?.absoluteString
                == "https://res.cloudinary.com/team-demo/video/upload/nexus/sprint2/val-retake.mp4")
    }

    @Test func invalidOrMissingConfigurationLeavesBundledPlaybackAvailable() {
        for cloud in [nil, "", "../elsewhere", "remote.example", "me@site", "team/asset", String(repeating: "a", count: 64)] as [String?] {
            #expect(HighlightDelivery.cloudURL(assetID: "val-retake", cloud: cloud) == nil)
        }
        #expect(HighlightDelivery.cloudURL(assetID: "../private", cloud: "team") == nil)
    }

    @Test @MainActor func lateTeardownCannotRestoreWithdrawnOrSignedOutPositions() {
        let positions = ReelPositions()
        positions.retain(["kept", "removed"])
        positions.remember("kept", time: 1.25, duration: 6)
        positions.remember("removed", time: 2.25, duration: 6)
        positions.retain(["kept"])
        positions.remember("removed", time: 2.75, duration: 6)
        #expect(positions.resume("removed") == 0)
        #expect(positions.resume("kept") == 1.25)
        positions.retain([])
        positions.remember("kept", time: 2, duration: 6)
        #expect(positions.resume("kept") == 0)
        positions.retain(["kept", "removed"])
        #expect(positions.resume("removed") == 0)
        positions.remember("removed", time: 1, duration: 6)
        #expect(positions.resume("removed") == 1)
    }

    @Test @MainActor func savedReopensKeepOneBookmarkAndOnlyTheOwnersUnfinishedPlayhead() throws {
        let key = "nexus-reopen-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let store = LocalHighlightInteractionStore(defaults: defaults)
        let first = HighlightFeedViewModel(personaID: "player", store: store)
        let second = HighlightFeedViewModel(personaID: "player", store: store)
        first.load()
        second.load()
        let clip = try #require(first.highlights.first { $0.title == "The second touch" })
        // Both views started with Save, so this repeats the same intent.
        first.toggle(.save, id: clip.id)
        first.toggle(.like, id: clip.id)
        second.toggle(.save, id: clip.id)
        let history = ReelPositions()
        history.retain(Set(first.highlights.map(\.id)))
        history.remember(clip.id, time: 2.5, duration: 6)
        let returning = HighlightFeedViewModel(personaID: "player", store: store)
        returning.load()
        history.retain(Set(returning.highlights.map(\.id)))
        let saved = returning.visible(favouriteGames: [], savedOnly: true)
        #expect(saved.map(\.id) == [clip.id])
        #expect(returning.interactions.liked.contains(clip.id))
        #expect(saved.first?.game == "Rocket League")
        #expect(history.resume(clip.id) == 2.5)
        let coach = HighlightFeedViewModel(personaID: "coach", store: store)
        coach.load()
        let separate = ReelPositions()
        separate.retain(Set(coach.highlights.map(\.id)))
        #expect(coach.loaded && coach.visible(favouriteGames: [], savedOnly: true).isEmpty)
        #expect(separate.resume(clip.id) == 0)
        history.remember(clip.id, time: 5.95, duration: 6)
        #expect(history.resume(clip.id) == 0)
    }

    @Test @MainActor func keepPlayheadOnlyForActiveAccountAndAvailableUnfinishedClips() {
        let player = ReelPositions()
        let other = ReelPositions()
        player.remember("a", time: 2.5, duration: 6)
        player.remember("b", time: 1.2, duration: 5)
        #expect(player.resume("a") == 2.5 && other.resume("a") == 0)
        player.retain(["a"])
        #expect(player.resume("b") == 0 && player.resume("a") == 2.5)
        for invalid in [Double.infinity, Double.nan, 0, -1, 5.9, 7] {
            player.remember("a", time: invalid, duration: 6)
            #expect(player.resume("a") == 0)
        }
        player.remember("b", time: 3, duration: .nan)
        #expect(player.resume("b") == 0)
    }
}

@Suite("Reel playback arbitration")
struct ReelPlaybackTests {
    @Test func onlyTheLastPreparationMayStart() throws {
        var focus = PlaybackArbiter()
        let first = focus.reserve(), second = focus.reserve()
        let slow = try #require(first), fresh = try #require(second)
        #expect(!focus.permits(slow))
        focus.release(slow)
        #expect(focus.permits(fresh))
        focus.release(fresh)
        #expect(!focus.permits(fresh))
    }

    @Test func voiceStopsInFlightMediaAndNeverRestartsIt() throws {
        var focus = PlaybackArbiter()
        let reservation = focus.reserve()
        let download = try #require(reservation)
        let first = UUID(), second = UUID()
        focus.enterVoice(first)
        focus.enterVoice(second)
        focus.leaveVoice(first)
        focus.leaveVoice(first)
        let denied = focus.reserve()
        #expect(denied == nil && focus.voiceActive)
        focus.leaveVoice(second)
        #expect(!focus.voiceActive && !focus.permits(download))
        let resumed = focus.reserve()
        #expect(resumed != nil && resumed != download)
    }

    @Test func clockNeverShowsAnInvalidDurationOrProgress() {
        for bad in [Double.nan, .infinity, -.infinity, 0, -2, Double.greatestFiniteMagnitude] {
            #expect(PlaybackClock(time: 0, duration: bad) == nil)
        }
        #expect(PlaybackClock(time: -.infinity, duration: 6) == nil)
        #expect(PlaybackClock(time: -1, duration: 6) == nil)
        #expect(PlaybackClock(time: 2.3, duration: 6)?.text == "0:02 / 0:06")
        #expect(PlaybackClock(time: 65.3, duration: 128.2)?.text == "1:05 / 2:09")
        #expect(PlaybackClock(time: 12, duration: 6)?.text == "0:06 / 0:06")
        #expect(PlaybackClock(time: 3, duration: 6)?.fraction == 0.5)
        #expect(PlaybackClock(time: 9, duration: 6)?.fraction == 1)
    }
}

@Suite("Responsive Reel layouts")
struct ReelLayoutTests {
    @Test func shortReelsDoNotStretchOrDisablePagingPrematurely() throws {
        for width: Double in [375, 390, 430, 768, 1024, 1366] {
            let deck = ReelLayout(width: width, height: 1120, largeType: false, naturalScrolling: false)
            let card = try #require(deck.cardHeight)
            let page = try #require(deck.pageHeight)
            #expect(card == min(width - 32, 680) * 9 / 16 + 382)
            #expect(card < page)
            #expect(!ReelLayout.overflows(card + 12, page: page))
            #expect(ReelLayout.overflows(page + 1, page: page))
        }
        let compact = ReelLayout(width: 390, height: 608, largeType: false, naturalScrolling: false)
        #expect(compact.pageHeight == 592)
        #expect(compact.cardHeight == 583.375) // 358 pt wide, 16:9 media plus the controls.
        let short = ReelLayout(width: 390, height: 607, largeType: false, naturalScrolling: false)
        #expect(short.pageHeight == nil && short.cardHeight == nil)
        #expect(ReelLayout(width: 390, height: 720, largeType: true, naturalScrolling: false).cardHeight == nil)
        #expect(ReelLayout(width: 390, height: 720, largeType: false, naturalScrolling: true).cardHeight == nil)
    }

    @Test func targetWidthsFitFiveActionsEvenInSplitView() {
        for width in 230...1500 {
            let layout = ReelLayout(width: Double(width), height: 930, largeType: false, naturalScrolling: false)
            let available = min(width - 64, 648)
            switch layout.actions {
            case .compact: #expect((252..<308).contains(available))
            case .regular: #expect((308..<460).contains(available))
            case .roomy: #expect(available >= 460)
            case .stacked: #expect(available < 252)
            }
        }
        let large = ReelLayout(width: 1024, height: 1200, largeType: true, naturalScrolling: false)
        #expect(large.actions == .stacked && large.pageHeight == nil)
    }

    @Test func pagingYieldsToShortWindowsUserPreferencesAndExpandedCards() throws {
        let phone = ReelLayout(width: 390, height: 720, largeType: false, naturalScrolling: false)
        let page = try #require(phone.pageHeight)
        #expect(page == 704)
        #expect(!ReelLayout.overflows(704.25, page: page))
        #expect(ReelLayout.overflows(706, page: page))
        #expect(ReelLayout.overflows(Double.nan, page: page))
        #expect(ReelLayout(width: 390, height: 720, largeType: false, naturalScrolling: true).pageHeight == nil)
        #expect(ReelLayout(width: 860, height: 350, largeType: false, naturalScrolling: false).pageHeight == nil)
        #expect(ReelLayout(width: 1024, height: 1120, largeType: false, naturalScrolling: false).pageHeight == 1104)
        #expect(ReelLayout(width: 0, height: 0, largeType: false, naturalScrolling: false).pageHeight == nil)
    }
}

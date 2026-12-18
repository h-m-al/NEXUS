import Testing
@testable import NexusDiscoveryCore

struct ConnectedWorkspaceNavigationTests {
    @Test func normalAccountsKeepTheirFiveTabsAndDistinctStartingScreens() {
        let player = FirebaseWorkspaceNavigation(account: .init(userID: "player"))
        let coach = FirebaseWorkspaceNavigation(account: .init(userID: "coach", isCoach: true))
        #expect(player.tabs == [.reels, .play, .coaching, .inbox, .profile])
        #expect(coach.tabs == player.tabs)
        #expect(player.page == .highlights)
        #expect(coach.page == .sessions)
        #expect(!coach.pages(in: .profile).contains(.coach))
        #expect(player.pages(in: .profile).contains(.coach))
        var routes = player
        routes.open(.review)
        routes.select(.verify)
        routes.switchWorkspace()
        #expect(routes.selected == .reels && !routes.moderating)
    }

    @Test func clipRoomPeerAndReceiptHandoffsSelectTheirTabs() {
        var routes = FirebaseWorkspaceNavigation(account: .init(userID: "player"))
        for (page, tab) in [(FirebaseWorkspacePage.report, FirebaseWorkspaceTab.profile),
                            (.receipt, .profile), (.lounge, .play), (.messages, .inbox)] {
            routes.open(page)
            #expect(routes.selected == tab && routes.page == page)
        }
        routes.select(.play)
        #expect(routes.page == .lounge)
        let next = FirebaseWorkspaceNavigation(account: .init(userID: "another"))
        #expect(next.page == .highlights)
        #expect(next.account.userID != routes.account.userID)
    }

    @Test func moderatorCanReviewBothQueuesAndUseOrdinaryAccountTools() {
        var routes = FirebaseWorkspaceNavigation(account: .init(userID: "moderator", isReviewer: true))
        #expect(routes.tabs == [.reports, .verify, .profile])
        #expect(routes.page == .review)
        routes.select(.verify)
        #expect(routes.page == .verify)
        routes.open(.gamer)
        routes.open(.messages)
        #expect(routes.selected == .inbox && !routes.moderating)
        routes.switchWorkspace()
        #expect(routes.page == .review && routes.moderating)
    }
}

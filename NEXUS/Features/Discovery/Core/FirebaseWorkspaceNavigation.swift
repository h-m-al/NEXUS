import Foundation

nonisolated enum FirebaseWorkspaceTab: Hashable {
    case reels, play, coaching, inbox, profile, reports, verify
}

nonisolated enum FirebaseWorkspacePage: String, Equatable {
    case highlights = "Highlights", squads = "Squad finder", lounge = "Lounges"
    case sessions = "Coaching sessions", messages = "Messages"
    case gamer = "Gamer profile", profile = "Squad preferences", coach = "Coach application"
    case report = "Report content", receipt = "My reports"
    case warnings = "Account warnings"
    case review = "Reports", verify = "Coach verification"
}

nonisolated struct FirebaseWorkspaceNavigation {
    let account: ExternalIdentity
    private(set) var moderating: Bool
    private(set) var selected: FirebaseWorkspaceTab
    private var lastPage: [FirebaseWorkspaceTab: FirebaseWorkspacePage] = [:]

    init(account: ExternalIdentity) {
        self.account = account
        moderating = account.isReviewer
        selected = account.isReviewer ? .reports : (account.isCoach ? .coaching : .reels)
    }

    var tabs: [FirebaseWorkspaceTab] {
        moderating ? [.reports, .verify, .profile] : [.reels, .play, .coaching, .inbox, .profile]
    }

    func pages(in tab: FirebaseWorkspaceTab) -> [FirebaseWorkspacePage] {
        switch tab {
        case .reels: [.highlights]
        case .play: [.squads, .lounge]
        case .coaching: [.sessions]
        case .inbox: [.messages]
        case .profile: account.isCoach
            ? [.gamer, .profile, .report, .receipt, .warnings]
            : [.gamer, .profile, .coach, .report, .receipt, .warnings]
        case .reports: account.isReviewer ? [.review] : []
        case .verify: account.isReviewer ? [.verify] : []
        }
    }

    var page: FirebaseWorkspacePage { lastPage[selected] ?? pages(in: selected)[0] }

    mutating func select(_ tab: FirebaseWorkspaceTab) {
        if tabs.contains(tab) { selected = tab }
    }

    mutating func switchWorkspace() {
        guard account.isReviewer else { return }
        moderating.toggle()
        selected = moderating ? .reports : (account.isCoach ? .coaching : .reels)
    }

    mutating func open(_ page: FirebaseWorkspacePage) {
        let ordinary: [FirebaseWorkspaceTab] = [.reels, .play, .coaching, .inbox, .profile]
        guard let tab = (tabs + ordinary).first(where: { pages(in: $0).contains(page) }) else { return }
        if !tabs.contains(tab) { moderating = false }
        selected = tab
        lastPage[tab] = page
    }
}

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

/// The private simulator must never pick up a hosted account or media setting
/// inherited from a shell. An unconfigured device release has no local persona.
nonisolated enum WorkspaceLaunch: Equatable, Sendable {
    case coursework
    case hosted(FirebaseConfiguration)
    case unavailable

    // A matching bundle ID alone does not establish which Firebase project
    // should receive events. Never configure analytics for the local classroom.
    static func permitsAnalytics(projectID: String?, settings: [String: Any],
                                 environment: [String: String]) -> Bool {
        guard let projectID, !projectID.isEmpty,
              case .hosted(let verified) = select(simulator: false, debug: false, rehearsal: false,
                                                  settings: settings, environment: environment)
        else { return false }
        return verified.projectID == projectID
    }

    static func current() -> Self {
        #if targetEnvironment(simulator)
        let simulator = true
        #else
        let simulator = false
        #endif
        #if NEXUS_LOCAL_QA
        let rehearsal = true
        #else
        let rehearsal = false
        #endif
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        return select(simulator: simulator, debug: debug, rehearsal: rehearsal,
                      settings: Bundle.main.infoDictionary ?? [:], environment: ProcessInfo.processInfo.environment)
    }

    static func select(simulator: Bool, debug: Bool, rehearsal: Bool,
                       settings: [String: Any], environment: [String: String]) -> Self {
        // A bundled Firebase build must reach authenticated entry even on a
        // simulator that previously saved an offline role. A partial bundle
        // must not fall through to that role or be repaired by shell values.
        let hasClient = ["NexusFirebaseProjectID", "NexusFirebaseWebAPIKey", "NexusFirebaseDatabaseURL"].contains { key in
            guard let value = settings[key] else { return false }
            return (value as? String) != ""
        }
        if !rehearsal && (debug || simulator) && !hasClient { return .coursework }
        let fields = [
            "NEXUS_FIREBASE_PROJECT_ID": "NexusFirebaseProjectID",
            "NEXUS_FIREBASE_WEB_API_KEY": "NexusFirebaseWebAPIKey",
            "NEXUS_FIREBASE_DATABASE_URL": "NexusFirebaseDatabaseURL",
            "NEXUS_HIGHLIGHT_MEDIA_URL": "NexusHighlightMediaURL",
            "NEXUS_CLOUDINARY_CLOUD": "NexusCloudinaryCloud"
        ]
        guard let policy = settings["NexusAllowLocalEmulators"] as? String,
              fields.keys.allSatisfy({ (environment[$0] ?? "").isEmpty }) else { return .unavailable }
        var bundled: [String: String] = [:]
        for (key, field) in fields {
            guard let raw = settings[field] else { continue }
            guard let text = raw as? String else { return .unavailable }
            if !text.isEmpty { bundled[key] = text }
        }
        if rehearsal {
            guard simulator, bundled.isEmpty else { return .unavailable }
            if policy == "NO" { return .coursework }
            // Empty process keys can suppress the emulator in the standard
            // entry view. Refuse that ambiguity instead of showing the demo.
            guard policy == "YES", debug,
                  FirebaseConfiguration.selected(environment: environment, allowsEmulator: true) == .emulator
            else { return .unavailable }
            return .coursework
        }
        guard policy == "NO",
              let verified = FirebaseConfiguration.selected(environment: bundled, allowsEmulator: false),
              !verified.isEmulator, !verified.projectID.hasPrefix("demo-") else { return .unavailable }
        return .hosted(verified)
    }
}

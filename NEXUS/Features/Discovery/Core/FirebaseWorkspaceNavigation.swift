import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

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

/// Keep a single, immutable selection while the calendar refreshes. A booking
/// has different editors, so its document ID alone is not the sheet identity.
nonisolated enum CoachingPanel: Identifiable {
    case details(ConnectedBooking)
    case move(ConnectedBooking)
    case decline(ConnectedBooking)
    case offer(FirebaseBookingService.Coach)

    var id: String {
        switch self {
        case .details(let item): "details/" + item.id
        case .move(let item): "move/" + item.id
        case .decline(let item): "decline/" + item.id
        case .offer(let item): "offer/" + item.id
        }
    }
}

nonisolated struct FirebaseWorkspaceNavigation {
    let account: ExternalIdentity
    private(set) var moderating: Bool
    private(set) var selected: FirebaseWorkspaceTab
    private(set) var detailReturnRequest = 0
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
        guard tabs.contains(tab) else { return }
        if selected == tab {
            // Only inline details can handle this request. Never replace a page,
            // pop a system navigation stack or leave a lounge here.
            if page == .squads || page == .sessions { detailReturnRequest &+= 1 }
            return
        }
        selected = tab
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
        guard verified.projectID == projectID else { return false }
        if settings["NexusApprovedMediaURL"] != nil {
            return approved(verified, settings: settings)
        }
        return true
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
        let settings = Bundle.main.infoDictionary ?? [:]
        let selection = select(simulator: simulator, debug: debug, rehearsal: rehearsal,
                               settings: settings, environment: ProcessInfo.processInfo.environment)
        #if NEXUS_LOCAL_QA
        return selection
        #else
        // Only the isolated classroom target may ever open a local persona or localhost.
        guard case .hosted(let app) = selection, approved(app, settings: settings) else { return .unavailable }
        return selection
        #endif
    }

    private static func approved(_ app: FirebaseConfiguration, settings: [String: Any]) -> Bool {
        #if canImport(CryptoKit)
        // Same project fingerprint as the private Mac helper. No client credential in source.
        let project = SHA256.hash(data: Data(app.projectID.utf8)).map { String(format: "%02x", $0) }.joined()
        guard project == "c30240eb44ae490e6ae844a6c2d6cccf9915638cc8d440645b36c8a665a89de3" else { return false }
        return matchesHostedEndpoints(app, settings: settings)
        #else
        return false
        #endif
    }

    static func matchesHostedEndpoints(_ app: FirebaseConfiguration, settings: [String: Any]) -> Bool {
        let database = "https://\(app.projectID)-default-rtdb.europe-west1.firebasedatabase.app"
        guard !app.isEmulator, app.webAPIKey.hasPrefix("AIza"), app.webAPIKey.utf8.count == 39,
              settings["NexusAllowLocalEmulators"] as? String == "NO",
              let address = settings["NexusFirebaseDatabaseURL"] as? String,
              address == database || address == database + "/",
              app.databaseOrigin.absoluteString == database,
              let approved = settings["NexusApprovedMediaURL"] as? String,
              approved.hasPrefix("https://"), approved == app.highlightMediaBaseURL.absoluteString,
              settings["NexusHighlightMediaURL"] as? String == approved,
              (settings["NexusCloudinaryCloud"] as? String ?? "").isEmpty else { return false }
        return true
    }

    static func select(simulator: Bool, debug: Bool, rehearsal: Bool,
                       settings: [String: Any], environment: [String: String]) -> Self {
        // A bundled Firebase build must reach authenticated entry even on a
        // simulator that previously saved an offline role. A partial bundle
        // must not fall through to that role or be repaired by shell values.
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
        // NEXUS-Class shares its binary between the offline and emulator schemes.
        // Only an explicit Debug simulator launch may connect to the local stack.
        if policy == "EXPLICIT" {
            guard rehearsal, simulator, bundled.isEmpty else { return .unavailable }
            if let optIn = environment["NEXUS_CLASSROOM_EMULATOR"] {
                guard debug, optIn == "YES",
                      FirebaseConfiguration.selected(environment: environment, allowsEmulator: true) == .emulator
                else { return .unavailable }
            }
            return .coursework
        }
        if let optIn = environment["NEXUS_CLASSROOM_EMULATOR"] {
            guard !rehearsal, optIn == "YES", debug, simulator, policy == "YES", bundled.isEmpty,
                  FirebaseConfiguration.selected(environment: environment, allowsEmulator: true) == .emulator
            else { return .unavailable }
            return .coursework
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

import Foundation
import Observation
import SwiftUI
import UserNotifications
// The disposable local rehearsal target has no analytics SDK or analytics
// configuration. The regular project still uses its pinned Firebase products.
#if !NEXUS_LOCAL_QA
import FirebaseCore
import FirebaseAnalytics
#endif

@MainActor
@Observable
final class UsageAnalytics {
    static let shared = UsageAnalytics()
    #if !NEXUS_LOCAL_QA
    private let consentKey = "nexus.analytics.opt-in.v1"
    private let options: FirebaseOptions?
    var isAvailable: Bool { options != nil }
    #else
    var isAvailable: Bool { false }
    #endif
    private(set) var enabled = false

    private init() {
        #if !NEXUS_LOCAL_QA
        guard NexusFiles.demoRun == nil else { options = nil; return }
        if let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
           let value = FirebaseOptions(contentsOfFile: path), value.bundleID == Bundle.main.bundleIdentifier,
           WorkspaceLaunch.permitsAnalytics(projectID: value.projectID,
                                            settings: Bundle.main.infoDictionary ?? [:],
                                            environment: ProcessInfo.processInfo.environment) {
            options = value
        } else {
            options = nil
        }
        if UserDefaults.standard.bool(forKey: consentKey) { setEnabled(true) }
        #endif
    }

    func setEnabled(_ consent: Bool) {
        #if !NEXUS_LOCAL_QA
        guard let options else { return }
        if consent, FirebaseApp.app() == nil { FirebaseApp.configure(options: options) }
        if FirebaseApp.app() != nil { Analytics.setAnalyticsCollectionEnabled(consent) }
        UserDefaults.standard.set(consent, forKey: consentKey)
        enabled = consent
        #endif
    }

    func clipPlaybackRequested() {
        #if !NEXUS_LOCAL_QA
        guard enabled else { return }
        Analytics.logEvent("clip_play_requested", parameters: nil)
        #endif
    }
}

@MainActor
struct AnalyticsPrivacyView: View {
    private let analytics = UsageAnalytics.shared

    var body: some View {
        Form {
            Section {
                StudioHeading(symbol: "hand.raised", eyebrow: "Optional sharing",
                              title: analytics.enabled ? "Sharing on" : "Sharing off",
                              detail: "This choice applies to everyone who uses this installation.")
                Toggle("Share usage analytics", isOn: Binding(get: { analytics.enabled }, set: analytics.setEnabled))
                    .disabled(!analytics.isAvailable)
                    .accessibilityIdentifier("privacy.analytics")
            } footer: {
                Text(analytics.isAvailable
                     ? "Optional for this installation. Firebase records app usage and clip play requests. NEXUS does not attach account names, messages or report contents. You can turn this off here."
                     : "Optional Google Analytics is off. On connected accounts, moderators can count service timestamps for submissions and decisions without reading message or voice content in the analytics view.")
            }
        }
        .nexusReadingColumn(maximum: 600)
        .navigationTitle("Usage data")
    }
}

/// Explain the actual mode. Never prompt for system permissions from this screen.
struct StudioPrivacyGuide: View {
    let connected: Bool
    @Environment(\.scenePhase) private var scene
    @State private var alerts: String?

    var body: some View {
        List {
            Section {
                StudioHeading(symbol: "lock.shield", eyebrow: connected ? "Signed in" : "On this device",
                              title: "Your information",
                              detail: connected
                              ? "Your account and shared content use the service shown in your profile."
                              : "Local roles share this demo. Anyone choosing your role can see its activity.")
            }
            Section("Who can see what") {
                if connected {
                    Label("A shared gamer card can show your handle, game, rank and selected image. Your private matching choices stay separate.", systemImage: "person.crop.circle")
                    Label("Messages belong to the participants. Blocking stops new contact. Clearing your copy leaves the other person’s copy in place.", systemImage: "bubble.left.and.bubble.right")
                    Label("Only share clips you have permission to post. A reviewer can inspect submitted clips before other players see them.", systemImage: "play.rectangle")
                } else {
                    Label("Profiles, messages and bookings are demonstrations. Signing out keeps this role’s local history.", systemImage: "iphone")
                    Label("Use fictional information. Do not add a real password, private image or sensitive message.", systemImage: "hand.raised")
                }
            }
            Section("Playing safely") {
                Label(connected
                      ? "Join muted. Unmute only when you want other participants to hear you. Deafen stops the microphone and incoming sound."
                      : "The microphone meter measures input on this device. No other player receives your voice.",
                      systemImage: "mic.slash")
                Label(connected
                      ? "Use Report on an item or player. Reviewers can see the details you provide. Keep passwords and contact details out of reports. Follow the outcome in My reports."
                      : "After submitting a report, open Profile → My Reports in the same Player or Coach demo. Only the Admin demo reviews it on this device.",
                      systemImage: "flag")
                if connected {
                    Label("Use Friends and privacy to manage contact. Open Account security for sign-in and available account actions.", systemImage: "person.badge.shield.checkmark")
                }
            }
            Section {
                LabeledContent("iOS notifications", value: alerts ?? "Checking…")
                    .accessibilityIdentifier("privacy.alerts")
            } header: {
                Text("Notifications")
            } footer: {
                Text("This version shows updates inside NEXUS. It does not send push notifications or request notification permission.")
            }
            Section { NavigationLink("Usage data") { AnalyticsPrivacyView() } }
        }
        .nexusReadingColumn(maximum: 600)
        .navigationTitle("Privacy and safety")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scene) {
            guard scene == .active else { return }
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard !Task.isCancelled else { return }
            switch status {
            case .notDetermined: alerts = "Not requested"
            case .denied: alerts = "Off"
            case .authorized: alerts = "Allowed"
            case .provisional: alerts = "Quiet"
            case .ephemeral: alerts = "Temporary"
            @unknown default: alerts = "Unavailable"
            }
        }
    }
}

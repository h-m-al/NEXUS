import Foundation
import Observation
import SwiftUI
import FirebaseCore
import FirebaseAnalytics

@MainActor
@Observable
final class UsageAnalytics {
    static let shared = UsageAnalytics()
    private let consentKey = "nexus.analytics.opt-in.v1"
    private let options: FirebaseOptions?
    private(set) var enabled = false
    var isAvailable: Bool { options != nil }

    private init() {
        if let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
           let value = FirebaseOptions(contentsOfFile: path), value.bundleID == Bundle.main.bundleIdentifier {
            options = value
        } else {
            options = nil
        }
        if UserDefaults.standard.bool(forKey: consentKey) { setEnabled(true) }
    }

    func setEnabled(_ consent: Bool) {
        guard let options else { return }
        if consent, FirebaseApp.app() == nil { FirebaseApp.configure(options: options) }
        if FirebaseApp.app() != nil { Analytics.setAnalyticsCollectionEnabled(consent) }
        UserDefaults.standard.set(consent, forKey: consentKey)
        enabled = consent
    }

    func clipPlaybackRequested() {
        guard enabled else { return }
        Analytics.logEvent("clip_play_requested", parameters: nil)
    }
}

@MainActor
struct AnalyticsPrivacyView: View {
    private let analytics = UsageAnalytics.shared

    var body: some View {
        Form {
            Section {
                Toggle("Share usage analytics", isOn: Binding(get: { analytics.enabled }, set: analytics.setEnabled))
                    .disabled(!analytics.isAvailable)
            } footer: {
                Text(analytics.isAvailable
                     ? "Optional for this installation. Firebase records app usage and clip play requests. NEXUS does not attach account names, messages or report contents. You can turn this off here."
                     : "Analytics is off. This build has no matching Firebase Analytics configuration.")
            }
        }.navigationTitle("Usage data")
    }
}

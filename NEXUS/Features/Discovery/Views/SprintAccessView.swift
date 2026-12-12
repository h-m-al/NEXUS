import Foundation
import SwiftUI

@MainActor
struct SprintAccessView: View {
    let model: DemoSessionViewModel

    private var configuration: FirebaseConfiguration? {
        var settings = ProcessInfo.processInfo.environment
        for (key, field) in [("NEXUS_FIREBASE_PROJECT_ID", "NexusFirebaseProjectID"),
                             ("NEXUS_FIREBASE_WEB_API_KEY", "NexusFirebaseWebAPIKey"),
                             ("NEXUS_FIREBASE_DATABASE_URL", "NexusFirebaseDatabaseURL")] {
            if settings[key] == nil, let value = Bundle.main.object(forInfoDictionaryKey: field) as? String,
               !value.isEmpty, !value.hasPrefix("$(") {
                settings[key] = value
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        let policy = Bundle.main.object(forInfoDictionaryKey: "NexusAllowLocalEmulators") as? String
        return FirebaseConfiguration.selected(environment: settings, allowsEmulator: policy == "YES")
        #else
        return FirebaseConfiguration.selected(environment: settings, allowsEmulator: false)
        #endif
    }

    var body: some View {
        NavigationStack {
            if let configuration {
                FirebaseWorkspaceView(configuration: configuration, demoSession: model)
            } else {
                offlineLanding
            }
        }
    }

    private var offlineLanding: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Welcome back").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text("Find your people. Make the next game count.").foregroundStyle(NexusTheme.secondary)
                }
                NexusBrandHeader()
                VStack(alignment: .leading, spacing: 12) {
                    Text("Online accounts are unavailable in this configuration.")
                        .font(.callout).foregroundStyle(NexusTheme.secondary)
                    NavigationLink {
                        DemoAccessView(model: model)
                    } label: {
                        Text("Explore the local demo").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.bordered)
                    Text("Player, Coach and Admin demo roles use sample data on this device.")
                        .font(.footnote).foregroundStyle(NexusTheme.secondary)
                }
                if UsageAnalytics.shared.isAvailable {
                    NavigationLink("Usage data settings") { AnalyticsPrivacyView() }
                }
            }
            .padding(20).frame(maxWidth: 540).frame(maxWidth: .infinity)
        }
        .background(NexusTheme.background).foregroundStyle(NexusTheme.text)
    }
}

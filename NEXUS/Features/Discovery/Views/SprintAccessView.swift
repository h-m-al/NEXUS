import Foundation
import SwiftUI

@MainActor
struct SprintAccessView: View {
    private enum Route: Hashable { case demo, usage }
    @State private var path: [Route] = []
    let model: DemoSessionViewModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize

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
        // The gateway receives Firebase ID tokens. Only the built app may select its destination.
        settings["NEXUS_HIGHLIGHT_MEDIA_URL"] = Bundle.main.object(forInfoDictionaryKey: "NexusHighlightMediaURL") as? String
        #if DEBUG && targetEnvironment(simulator)
        let policy = Bundle.main.object(forInfoDictionaryKey: "NexusAllowLocalEmulators") as? String
        let classroom = policy == "EXPLICIT" && settings["NEXUS_CLASSROOM_EMULATOR"] == "YES"
        return FirebaseConfiguration.selected(environment: settings, allowsEmulator: policy == "YES" || classroom)
        #else
        return FirebaseConfiguration.selected(environment: settings, allowsEmulator: false)
        #endif
    }

    var body: some View {
        if let configuration {
            FirebaseWorkspaceView(configuration: configuration, demoSession: model)
        } else {
            // Keep the pushed form independent of changes to the landing page's layout.
            NavigationStack(path: $path) {
                offlineLanding
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .demo: DemoAccessView(model: model)
                        case .usage: AnalyticsPrivacyView()
                        }
                    }
            }
        }
    }

    private var offlineLanding: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                NexusBrandHeader()
                if !typeSize.isAccessibilitySize && verticalSize != .compact {
                    NexusPlaybook()
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Welcome back")
                        .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text("Find a squad, talk through a play or book your next coaching session.")
                        .font(.body).foregroundStyle(NexusTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 12) {
                    NavigationLink(value: Route.demo) {
                        HStack(spacing: 12) {
                            Text("Explore the local demo").fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.forward").accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(StudioAction())
                    .accessibilityLabel("Explore the local demo")
                    .accessibilityIdentifier("demo.explore")
                    Label("Offline only. Try Player, Coach or Admin with sample data on this device.",
                          systemImage: "iphone")
                        .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if UsageAnalytics.shared.isAvailable {
                    NavigationLink("Usage data settings", value: Route.usage)
                        .frame(minHeight: 44)
                }
            }
            .padding(22).frame(maxWidth: 540).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background(NexusTheme.background).foregroundStyle(NexusTheme.text)
    }
}

/// A passing route echoes the diagrams in Reels. Always decorative, never catches a tap.
private struct NexusPlaybook: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nexusQuietMotion) private var quiet
    @State private var revealed = false

    var body: some View {
        GeometryReader { box in
            let size = LayoutDimensions.measured(box.size)
            let w = size.width
            let h = size.height
            let origin = CGPoint(x: w * 0.13, y: h * 0.75)
            let pivot = CGPoint(x: w * 0.48, y: h * 0.49)
            let target = CGPoint(x: w * 0.84, y: h * 0.27)
            let field = RoundedRectangle(cornerRadius: 22, style: .continuous)
            ZStack(alignment: .topLeading) {
                field.fill(LinearGradient(colors: [NexusTheme.raised, NexusTheme.surface],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                Path { path in
                    for column in 1..<10 {
                        let x = w * CGFloat(column) / 10
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: h))
                    }
                    for row in 1..<6 {
                        let y = h * CGFloat(row) / 6
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(NexusTheme.secondary.opacity(0.13), lineWidth: 0.8)
                Circle().stroke(NexusTheme.secondary.opacity(0.26), lineWidth: 1)
                    .frame(width: h * 0.54, height: h * 0.54).position(pivot)
                Path { path in
                    path.move(to: origin)
                    path.addQuadCurve(to: pivot, control: CGPoint(x: w * 0.28, y: h * 0.24))
                    path.addQuadCurve(to: target, control: CGPoint(x: w * 0.68, y: h * 0.80))
                }
                .trim(from: 0, to: (reduceMotion || quiet || revealed) ? 1 : 0)
                .stroke(NexusTheme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                marker(NexusTheme.accent).position(origin)
                marker(NexusTheme.accent).position(pivot)
                marker(NexusTheme.gold).position(target)
                Image(systemName: "waveform")
                    .font(.title2.weight(.semibold)).foregroundStyle(NexusTheme.accent)
                    .position(x: w * 0.14, y: h * 0.24)
            }
            .clipShape(field)
            .overlay { field.strokeBorder(NexusTheme.accent.opacity(0.3), lineWidth: 1) }
        }
        .aspectRatio(2.05, contentMode: .fit)
        .accessibilityHidden(true).allowsHitTesting(false)
        .onAppear {
            guard !revealed else { return }
            withAnimation((reduceMotion || quiet) ? nil : .easeOut(duration: 0.55)) { revealed = true }
        }
    }

    private func marker(_ color: Color) -> some View {
        Circle().fill(color.opacity(0.15)).frame(width: 34, height: 34)
            .overlay { Circle().fill(color).frame(width: 13, height: 13) }
    }
}

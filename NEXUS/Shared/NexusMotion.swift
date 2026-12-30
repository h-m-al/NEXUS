import Foundation
import SwiftUI

/// Respect the OS accessibility setting and the quieter in-app preference.
struct NexusMotion {
    static func response(reduced: Bool) -> Animation? {
        reduced ? nil : .spring(duration: 0.26, bounce: 0.14)
    }
}

extension EnvironmentValues {
    @Entry var nexusQuietMotion = false
    @Entry var nexusAccountAppearance: InterfaceAppearance? = nil
}

// The signed-in desk sets this preference only while it is mounted. Sheets
// inherit its environment, while the window returns to the device theme on exit.
nonisolated struct AccountAppearanceKey: PreferenceKey {
    static let defaultValue: InterfaceAppearance? = nil
    static func reduce(value: inout InterfaceAppearance?, nextValue: () -> InterfaceAppearance?) {
        value = nextValue() ?? value
    }
}

struct NexusBrandHeader: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.nexusQuietMotion) private var quiet
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var appeared = false
    private var reduced: Bool { systemReduced || quiet }

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                                 : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        layout {
            StudioMark(size: 54)
                .scaleEffect(reduced || appeared ? 1 : 0.93)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("NEXUS").font(.title.weight(.heavy)).tracking(1.2)
                    .foregroundStyle(NexusTheme.text).accessibilityAddTraits(.isHeader)
                Text("Good company. Better games.").font(.subheadline).foregroundStyle(NexusTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { withAnimation(NexusMotion.response(reduced: reduced)) { appeared = true } }
    }
}

struct StudioMark: View {
    let size: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        Image("NexusMark").renderingMode(.original).resizable().scaledToFit()
            .frame(width: size, height: size)
            .background(.black, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

private struct StudioAppearanceModifier: ViewModifier {
    @AppStorage(StudioAppearance.key) private var mode = InterfaceAppearance.dark
    @Environment(\.nexusAccountAppearance) private var inherited
    @State private var accountMode: InterfaceAppearance?
    @Environment(\.scenePhase) private var phase

    private var scheme: ColorScheme? {
        switch inherited ?? accountMode ?? mode { case .dark: .dark; case .light: .light; case .system: nil }
    }

    func body(content: Content) -> some View {
        content.preferredColorScheme(scheme)
            .onPreferenceChange(AccountAppearanceKey.self) { [mode = $accountMode] value in
                mode.wrappedValue = value
            }
            .tint(NexusTheme.accent)
            .background(NexusTheme.background.ignoresSafeArea())
            .accessibilityHidden(phase == .background)
            .overlay {
                // Cover sensitive content in the app switcher without adding a
                // launch screen or delaying the first usable interaction.
                if phase == .background {
                    ZStack {
                        NexusTheme.background.ignoresSafeArea()
                        StudioMark(size: 64)
                    }
                    .transition(.identity)
                    .accessibilityHidden(true)
                }
            }
    }
}

extension View {
    func studioAppearance() -> some View { modifier(StudioAppearanceModifier()) }
}

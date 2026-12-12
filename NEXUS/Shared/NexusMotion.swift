import SwiftUI

/// Respect both the OS accessibility setting and the role's quieter presentation preference.
struct NexusMotion {
    static func response(reduced: Bool) -> Animation? {
        reduced ? nil : .spring(duration: 0.26, bounce: 0.14)
    }
}

struct NexusBrandHeader: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var appeared = false

    var body: some View {
        HStack(spacing: 11) {
            Image("NexusMark").renderingMode(.template).resizable().scaledToFit()
                .foregroundStyle(NexusTheme.accent)
                .frame(width: 42, height: 42)
                .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 11))
                .scaleEffect(reduced || appeared ? 1 : 0.87)
                .accessibilityHidden(true)
            Text("NEXUS").font(.title3.weight(.heavy)).tracking(2)
        }
        .onAppear { withAnimation(NexusMotion.response(reduced: reduced)) { appeared = true } }
    }
}

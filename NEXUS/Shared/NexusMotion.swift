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
            Image("NexusMark").renderingMode(.original).resizable().scaledToFit()
                .frame(width: 30, height: 30)
                .frame(width: 48, height: 48)
                .background(Color(red: 0.11, green: 0.11, blue: 0.12), in: RoundedRectangle(cornerRadius: 12))
                .scaleEffect(reduced || appeared ? 1 : 0.87)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("NEXUS").font(.title.bold())
                Text("Good company. Better games.").font(.subheadline).foregroundStyle(NexusTheme.secondary)
            }
        }
        .onAppear { withAnimation(NexusMotion.response(reduced: reduced)) { appeared = true } }
    }
}

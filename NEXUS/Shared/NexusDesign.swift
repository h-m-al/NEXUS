import SwiftUI

enum NexusTheme {
    static let background = Color("NexusBackground")
    static let surface = Color("NexusSurface")
    static let raised = Color("NexusRaised")
    static let accent = Color.accentColor
    static let onAccent = Color("NexusOnAccent")
    static let text = Color("NexusText")
    static let secondary = Color("NexusSecondary")
    static let gold = Color("NexusGold")
    static let danger = Color("NexusDanger")
}

struct NexusCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NexusTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct NexusBadge: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(NexusTheme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(NexusTheme.raised, in: Capsule())
    }
}

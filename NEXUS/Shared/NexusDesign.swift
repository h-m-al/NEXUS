import Foundation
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

/// Keep the reading measure comfortable in landscape and in a full iPad window.
/// The outer surface continues to the window edges in compact split view.
extension View {
    func nexusReadingColumn(maximum: CGFloat = 720) -> some View {
        modifier(NexusReadingColumn(maximum: maximum))
    }

    func nexusSelection() -> some View { modifier(AdaptiveSelection()) }

    func nexusSurface(cornerRadius: CGFloat = 18) -> some View {
        modifier(NexusSurface(radius: cornerRadius))
    }
}

private struct AdaptiveSelection: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder func body(content: Content) -> some View {
        if typeSize >= .xLarge {
            content.pickerStyle(.menu)
                .frame(minHeight: 44, alignment: .leading)
        } else {
            content.pickerStyle(.segmented)
        }
    }
}

private struct NexusSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(NexusTheme.surface, in: shape)
            .overlay {
                shape.strokeBorder(NexusTheme.text.opacity(contrast == .increased ? 0.58 : 0.12),
                                   lineWidth: contrast == .increased ? 1.5 : 1 / max(1, scale))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

struct NexusCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        content()
            .padding(sizeClass == .regular ? 20 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nexusSurface()
    }
}

struct NexusBadge: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(NexusTheme.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct NexusFeedback: View {
    let message: String
    var problem = false
    var symbol: String? = nil

    var body: some View {
        Label {
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(problem ? NexusTheme.danger : NexusTheme.text)
        } icon: {
            Image(systemName: symbol ?? (problem ? "exclamationmark.circle.fill" : "checkmark.circle.fill"))
                .foregroundStyle(problem ? NexusTheme.danger : NexusTheme.accent)
        }
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}


private struct NexusReadingColumn: ViewModifier {
    let maximum: CGFloat
    @Environment(\.horizontalSizeClass) private var widthClass

    func body(content: Content) -> some View {
        let regular = widthClass == .regular
        return content
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, regular ? 54 : 50)
            .listSectionSpacing(16)
            .frame(maxWidth: regular ? min(maximum + 84, 840) : maximum, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity, alignment: .top)
            .background(NexusTheme.background)
    }
}

import Foundation
import SwiftUI

/// First choice always lives at the semantic leading edge. Returning from detail
/// preserves position. Selecting All or clearing a query restores the leading edge.
struct StudioFilters<Value: Hashable>: View {
    let choices: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    let identifier: (Value) -> String
    var reset: Int = 0
    var scope: String = ""
    @State private var selections = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.nexusQuietMotion) private var quiet
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !scope.isEmpty {
                Text(scope).font(.caption.weight(.semibold)).foregroundStyle(NexusTheme.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
            filterRow
        }
        .sensoryFeedback(.selection, trigger: selections)
    }

    @ViewBuilder private var filterRow: some View {
        if size.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) { chips }
        } else {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { chips }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: selection) { _, value in
                    withAnimation(NexusMotion.response(reduced: reduced || quiet)) {
                        reader.scrollTo(identifier(value), anchor: value == choices.first ? .leading : nil)
                    }
                }
                .onChange(of: reset) { _, _ in
                    if let first = choices.first { reader.scrollTo(identifier(first), anchor: .leading) }
                }
            }
        }
    }

    private var chips: some View {
        ForEach(choices, id: \.self) { value in
            let chosen = value == selection
            Button {
                guard !chosen else { return }
                selection = value
                if !quiet { selections += 1 }
            } label: {
                HStack(spacing: 5) {
                    if chosen {
                        Image(systemName: "checkmark").font(.caption.bold()).accessibilityHidden(true)
                    }
                    Text(title(value)).font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(chosen ? NexusTheme.onAccent : NexusTheme.text)
                .padding(.horizontal, 13).padding(.vertical, 8)
                .background(chosen ? NexusTheme.accent : NexusTheme.raised, in: .capsule)
                .overlay {
                    if contrast == .increased {
                        Capsule().strokeBorder(NexusTheme.text, lineWidth: 1).allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier(value))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .id(identifier(value))
        }
    }
}

/// Use one responsive line until the available width or type size requires two.
struct StudioPair<First: View, Second: View>: View {
    @ViewBuilder var first: () -> First
    @ViewBuilder var second: () -> Second

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                first().fixedSize()
                Spacer(minLength: 0)
                second().fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) { first(); second() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StudioHeading: View {
    let symbol: String
    let eyebrow: String
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(eyebrow).font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: symbol).font(.subheadline.bold())
                    .frame(minWidth: 30, minHeight: 30)
                    .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(NexusTheme.accent)
            Text(title).font(.title2.bold()).foregroundStyle(NexusTheme.text)
                .accessibilityAddTraits(.isHeader)
            if !detail.isEmpty {
                Text(detail).font(.subheadline).foregroundStyle(NexusTheme.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StudioQueueTools: View {
    let count: Int
    let unit: String
    @Binding var oldest: Bool
    var active: Bool
    let clear: () -> Void
    var loadedOnly = false

    var body: some View {
        StudioPair {
            Text("\(count) \(unit)\(loadedOnly ? " loaded" : "")")
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(NexusTheme.text).accessibilityAddTraits(.isHeader)
        } second: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { actions }.fixedSize()
                VStack(alignment: .leading, spacing: 4) { actions }
            }
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var actions: some View {
        Button { oldest.toggle() } label: {
            Label(oldest ? "Oldest" : "Newest", systemImage: oldest ? "arrow.up" : "arrow.down")
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("review.order")
        .accessibilityHint("Change the date order")
        if active {
            Button(action: clear) { Text("Clear").frame(minHeight: 44) }
                .accessibilityLabel("Clear filters and search")
                .accessibilityIdentifier("review.clear")
        }
    }
}

struct StudioCaseRow: View {
    let symbol: String
    let title: String
    let context: String
    let status: String
    var date: Date?
    var priority = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StudioPair {
                Label(status, systemImage: priority ? "exclamationmark.triangle.fill" : symbol)
                    .foregroundStyle(priority ? NexusTheme.gold : NexusTheme.accent)
                    .font(.caption.weight(.semibold))
            } second: {
                if let date {
                    Text(date, style: .relative).font(.caption).foregroundStyle(NexusTheme.secondary)
                        .accessibilityLabel(Text(date, style: .date))
                }
            }
            Text(title).font(.headline).foregroundStyle(NexusTheme.text)
            Text(context).font(.subheadline).foregroundStyle(NexusTheme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6).accessibilityElement(children: .combine)
    }
}

struct StudioAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.nexusQuietMotion) private var quiet

    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        configuration.label.font(.headline)
            .multilineTextAlignment(.center)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12).padding(.vertical, 2)
            .foregroundStyle(!enabled ? NexusTheme.secondary : destructive ? NexusTheme.danger : NexusTheme.onAccent)
            .background(!enabled ? NexusTheme.raised : destructive ? NexusTheme.surface : NexusTheme.accent, in: shape)
            .overlay {
                if enabled && destructive {
                    shape.strokeBorder(NexusTheme.danger, lineWidth: 1).allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .scaleEffect(!reduce && !quiet && configuration.isPressed ? 0.985 : 1)
            .animation(NexusMotion.response(reduced: reduce || quiet), value: configuration.isPressed)
    }
}

/// Keep keyboard dismissal and the exit decision in the presenter. Closing
/// never performs the action and a live write cannot be dismissed mid-flight.
struct StudioEditorExit: ViewModifier {
    let id: String
    var label = "Close"
    let dirty: Bool
    let busy: Bool
    let keyboard: Bool
    let clearFocus: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var discard = false

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(dirty || busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(label) {
                        clearFocus()
                        if dirty { discard = true } else { dismiss() }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier(id + ".close")
                }
                if keyboard {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done", action: clearFocus)
                            .accessibilityIdentifier(id + ".keyboardDone")
                    }
                }
            }
            .alert("Discard your changes?", isPresented: $discard) {
                Button("Discard changes", role: .destructive) { if !busy { dismiss() } }
                Button("Keep editing", role: .cancel) {}
            } message: { Text("Your unsaved edits will be lost.") }
    }
}

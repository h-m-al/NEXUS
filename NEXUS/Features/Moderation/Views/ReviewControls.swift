import CoreGraphics
import SwiftUI

/// Keep every filter visible. Measure each chip at its natural width and wrap
/// the whole chip unless a single choice needs the full line at large sizes.
private struct ReviewFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(bounds.width, subviews).frames
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ width: CGFloat?, _ subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let limit = LayoutDimensions.proposedWidth(width)
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, longest: CGFloat = 0
        var frames: [CGRect] = []
        for view in subviews {
            let ideal = LayoutDimensions.measured(view.sizeThatFits(.unspecified))
            let size: CGSize
            if let limit, ideal.width > limit {
                let constrained = view.sizeThatFits(.init(width: limit, height: nil))
                size = LayoutDimensions.measured(constrained, fallback: ideal)
            } else {
                size = ideal
            }
            if let limit, x > 0 && x + size.width > limit {
                x = 0
                y += height + 2
                height = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            height = max(height, size.height)
            longest = max(longest, x + size.width)
            x += size.width + 6
        }
        return (LayoutDimensions.measured(CGSize(width: limit ?? longest, height: y + height)), frames)
    }
}

struct ReviewFilters<Value: Hashable>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let choices: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    let identifier: (Value) -> String
    let scope: String
    @Environment(\.nexusQuietMotion) private var quiet
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(scope).font(.subheadline.weight(.medium)).foregroundStyle(NexusTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            ReviewFlow {
                ForEach(choices, id: \.self) { value in
                    let selected = selection == value
                    Button { selection = value } label: {
                        HStack(spacing: 4) {
                            Text(title(value)).font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .overlay(alignment: .bottom) {
                            if selected {
                                Capsule().fill(NexusTheme.onAccent)
                                    .frame(width: 14, height: 2).padding(.bottom, 3)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .foregroundStyle(selected ? NexusTheme.onAccent : NexusTheme.text)
                        .background(selected ? NexusTheme.accent : NexusTheme.raised, in: Capsule())
                        .animation(quiet || reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
                        .overlay {
                            if contrast == .increased {
                                Capsule().strokeBorder(NexusTheme.text).allowsHitTesting(false)
                            }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("\(scope), \(title(value))"))
                    .accessibilityIdentifier(identifier(value))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .sensoryFeedback(.selection, trigger: selection) { _, _ in !quiet }
    }
}

/// Only used by the two reviewer queues. Explicit text keeps sidebar label
/// styling from hiding the direction or status.
struct ReviewQueueBar: View {
    let count: String
    @Binding var oldest: Bool
    let active: Bool
    let clear: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                             : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Text(count).font(.subheadline.weight(.semibold)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(NexusTheme.text).accessibilityAddTraits(.isHeader)
            Button { oldest.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: oldest ? "arrow.up" : "arrow.down").accessibilityHidden(true)
                    Text(oldest ? "Oldest" : "Newest")
                }
                .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
            .accessibilityLabel("Sort by submission date")
            .accessibilityValue(oldest ? "Oldest first" : "Newest first")
            .accessibilityHint(oldest ? "Show newest first" : "Show oldest first")
            .accessibilityIdentifier("review.order")
            if active {
                Button(action: clear) {
                    Text("Clear").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .accessibilityLabel("Clear filters and search")
                .accessibilityIdentifier("review.clear")
            }
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.borderless)
        .tint(NexusTheme.accent)
    }
}

struct ReviewSummary: View {
    let waiting: Int

    var body: some View {
        HStack(spacing: 12) {
            Text("\(waiting) waiting").font(.title3.bold()).monospacedDigit()
                .foregroundStyle(NexusTheme.text)
                .accessibilityLabel(Text("\(waiting) waiting for review"))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text("Local demo").font(.caption.weight(.semibold))
                .foregroundStyle(NexusTheme.accent)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(NexusTheme.raised, in: Capsule())
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ReviewRecordRow: View {
    let title: String
    let context: String
    let reference: String
    let status: String
    let date: Date?
    var priority = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline).foregroundStyle(NexusTheme.text)
            Text(context).font(.subheadline).foregroundStyle(NexusTheme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if priority { Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true) }
                Text(status).fontWeight(.semibold)
                Spacer(minLength: 0)
                if let date {
                    Text(date, style: .relative).foregroundStyle(NexusTheme.secondary)
                        .accessibilityLabel(Text(date.formatted(date: .abbreviated, time: .shortened)))
                }
            }
            .font(.footnote)
            .foregroundStyle(priority ? NexusTheme.gold : NexusTheme.accent)
            Text(reference).font(.footnote.monospacedDigit()).foregroundStyle(NexusTheme.secondary)
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct ReviewReasonHelp: View {
    let reason: ReviewReason
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                             : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            Image(systemName: reason.accepted == nil ? "info.circle" : "checkmark.circle.fill")
                .accessibilityHidden(true)
            Text(reason.guidance).frame(maxWidth: .infinity, alignment: .leading)
            Text(reason.counter).monospacedDigit().fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("\(reason.used) of 500 Unicode characters")
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(reason.accepted != nil ? NexusTheme.accent :
                         reason.trimmed.isEmpty ? NexusTheme.secondary : NexusTheme.gold)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review.reasonHelp")
    }
}

/// A sheet keeps Cancel visible on iPad too. The complete note can scroll
/// independently of the two actions, even at accessibility text sizes.
struct CoachDecisionSheet: View {
    let applicant: String
    let reference: String
    let approving: Bool
    let reason: String
    let detail: String
    let cancel: () -> Void
    let submit: () -> Void
    @State private var submitting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(applicant).font(.title2.bold())
                        Text(reference).font(.subheadline.monospacedDigit()).foregroundStyle(NexusTheme.secondary)
                    }
                    Text(detail).font(.subheadline).foregroundStyle(NexusTheme.secondary)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Decision reason").font(.headline)
                        Text(reason).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(NexusTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                }
                .foregroundStyle(NexusTheme.text)
                .frame(maxWidth: 620, alignment: .leading).padding(20)
            }
            .safeAreaInset(edge: .bottom) {
                Button(role: approving ? nil : .destructive) {
                    guard !submitting else { return }
                    submitting = true
                    submit()
                } label: {
                    Text(approving ? "Approve coach" : "Reject application").fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(StudioAction())
                .accessibilityIdentifier("coach.confirmDecision")
                .disabled(submitting)
                .frame(maxWidth: 620).padding(.horizontal, 20).padding(.vertical, 10)
                .background(NexusTheme.background)
            }
            .background(NexusTheme.background)
            .navigationTitle(approving ? "Confirm approval" : "Confirm rejection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: cancel) { Text("Cancel") }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("coach.cancelDecision")
                }
            }
        }
        .tint(NexusTheme.accent)
        .presentationDetents([.large])
    }
}

/// Keep the stored instant intact. Name the simulator's local UTC offset so
/// a reviewer can compare receipts captured in different time zones.
struct ReviewTimestamp: View {
    let date: Date

    var body: some View {
        Text(date, format: .dateTime.day().month().year().hour().minute().timeZone(.localizedGMT(.short)))
            .fixedSize(horizontal: false, vertical: true)
    }
}

import Foundation
import SwiftUI

/// Request only a shared handle for the visible player. A fresh foreground
/// visit, new participant or manual refresh invalidates the old response.
@MainActor
struct BookingParticipantLine: View {
    let service: FirebaseBookingService
    let booking: ConnectedBooking
    var listing: FirebaseBookingService.Coach? = nil
    var revision: UUID? = nil

    private struct Lookup: Equatable {
        let viewer: String
        let player: String
        let revision: UUID?
    }
    @Environment(\.scenePhase) private var phase
    @State private var resolved: (key: Lookup, value: String)? = nil

    private var lookup: Lookup? {
        guard phase == .active, let viewer = service.account.identity?.userID,
              viewer == booking.coachUID, let peer = booking.counterpart(for: viewer) else { return nil }
        return Lookup(viewer: viewer, player: peer, revision: revision)
    }

    var body: some View {
        let key = lookup
        let viewer = service.account.identity?.userID ?? ""
        let shared = resolved.flatMap { item -> (id: String, handle: String)? in
            guard key == item.key else { return nil }
            return (item.key.player, item.value)
        }
        if let title = booking.participantTitle(for: viewer, listing: listing, player: shared) {
            Text(title)
                .font(.subheadline.weight(.medium)).foregroundStyle(NexusTheme.secondary)
                .fixedSize(horizontal: false, vertical: true).privacySensitive()
                .accessibilityIdentifier("sessions.person." + booking.id)
                .task(id: key) {
                    resolved = nil
                    guard let key else { return }
                    let cards = FirebaseGamerCards(account: service.account)
                    let handle = try? await cards.displayHandle(key.player)
                    guard !Task.isCancelled, key == lookup, let handle else { return }
                    resolved = (key, handle)
                }
                .onDisappear { resolved = nil }
        }
    }
}

@MainActor
struct BookingDeclineForm: View {
    let service: FirebaseBookingService
    let booking: ConnectedBooking
    let saved: (ConnectedBooking) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var busy = false
    @State private var confirm = false
    @FocusState private var editing: Bool
    @State private var issue: String?
    private var clean: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Request") {
                    Text(booking.focus).font(.headline)
                    BookingParticipantLine(service: service, booking: booking)
                    Text(booking.start, format: .dateTime.weekday().month().day())
                    Text(CoachingDates.windowLabel(start: booking.start, end: booking.end, calendar: .current))
                        .font(.subheadline)
                    Text(TimeZone.current.identifier).font(.footnote).foregroundStyle(NexusTheme.secondary)
                }
                Section {
                    TextField("Why can’t you take this session?", text: $reason, axis: .vertical).lineLimit(3...8)
                        .focused($editing).accessibilityIdentifier("booking.decline.reason")
                    Text("\(clean.unicodeScalars.count) / 300").font(.caption.monospacedDigit()).foregroundStyle(NexusTheme.secondary)
                    if let issue { Text(issue).foregroundStyle(NexusTheme.danger) }
                    if busy { ProgressView("Updating both calendars") }
                    Button("Decline request", role: .destructive) { editing = false; confirm = true }
                        .buttonStyle(StudioAction())
                        .accessibilityIdentifier("booking.decline.review")
                        .disabled(SharingSafety.decisionReason(clean, limit: 300) == nil)
                } header: { Text("Message to the player") } footer: {
                    Text("Use at least 8 characters. The player will see this reason on their booking. The time will become available again.")
                }
            }
            .disabled(busy)
            .scrollDismissesKeyboard(.interactively)
            .nexusReadingColumn()
            .navigationTitle("Decline request").navigationBarTitleDisplayMode(.inline)
            .modifier(StudioEditorExit(id: "booking.decline", label: "Cancel", dirty: !clean.isEmpty,
                                       busy: busy, keyboard: editing) { editing = false })
            .alert("Decline and release this time?", isPresented: $confirm) {
                Button("Send decision", role: .destructive) { Task { await send() } }
                Button("Keep editing", role: .cancel) {}
            } message: { Text(clean) }
        }
    }

    private func send() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try await service.change(booking, to: .decline, reason: clean)
            saved(result)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

@MainActor
struct ProposedSessionPanel: View {
    let booking: ConnectedBooking
    let coach: Bool
    let now: Date
    let act: (Bool) -> Void
    @State private var decision: ConnectedBooking?
    @Environment(\.calendar) private var calendar

    var body: some View {
        if let suggested = booking.proposal, booking.start > now {
            let end = suggested.start.addingTimeInterval(TimeInterval(suggested.minutes * 60))
            let window = suggested.start.formatted(date: .abbreviated, time: .omitted) + " · "
                + CoachingDates.windowLabel(start: suggested.start, end: end, calendar: calendar)
            VStack(alignment: .leading, spacing: 8) {
                Label(coach ? "Waiting for the player" : "Your coach suggested a time", systemImage: "calendar.badge.clock")
                    .font(.headline)
                Text(window).font(.body.weight(.medium)).monospacedDigit()
                Text(calendar.timeZone.identifier).font(.footnote).foregroundStyle(NexusTheme.secondary)
                if let reason = booking.proposalReason { Text(reason).font(.callout) }
                if let rate = booking.hourlyFils, let price = FirebaseBookingService.quote(hourlyFils: rate, minutes: suggested.minutes) {
                    StudioPrice(hourly: rate, minutes: suggested.minutes, total: price)
                }
                Text(suggested.start <= now ? "The proposed time has passed. Your original time is unchanged." :
                     "The original time stays reserved until the player accepts. This opening may be taken in the meantime.")
                    .font(.callout).foregroundStyle(NexusTheme.secondary)
                if !coach && suggested.start > now {
                    Button("Accept new time") { decision = booking }.buttonStyle(StudioAction())
                        .accessibilityIdentifier("booking.proposal.accept")
                }
                Button(coach ? "Withdraw proposal" : "Decline new time") { act(false) }.buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(NexusTheme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
            .alert("Confirm this new time?", isPresented: Binding(get: { decision != nil },
                    set: { if !$0 { decision = nil } }), presenting: decision) { shown in
                Button("Confirm move") { if shown.version == booking.version { act(true) } }
                    .disabled(shown.version != booking.version || suggested.start <= now)
                Button("Cancel", role: .cancel) {}
            } message: { shown in
                Text(shown.version == booking.version ? window + "\nAccepting replaces your original time on both calendars." :
                    "The proposal has changed. Review the latest time first.")
            }
        }
    }
}

struct CoachAchievementRow: View {
    let badge: CoachingMilestone
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text(badge.detail)
                ProgressView(value: Double(min(badge.current, badge.goal)), total: Double(badge.goal))
                    .accessibilityLabel(badge.title)
                    .accessibilityValue("\(badge.current) of \(badge.goal)")
                Text("\(badge.current) of \(badge.goal)").font(.caption.monospacedDigit()).foregroundStyle(NexusTheme.secondary)
            }.padding(.vertical, 8)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label(badge.title, systemImage: badge.earned ? "checkmark.seal.fill" : badge.symbol)
                    .font(.headline).foregroundStyle(badge.earned ? NexusTheme.gold : NexusTheme.text)
                Text(badge.earned ? "Earned" : "Locked · \(badge.current) / \(badge.goal)")
                    .font(.caption.weight(.medium)).foregroundStyle(NexusTheme.secondary)
            }.padding(.vertical, 4)
        }
    }
}

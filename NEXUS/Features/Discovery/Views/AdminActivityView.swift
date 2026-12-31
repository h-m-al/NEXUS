import SwiftUI
import Charts
import Foundation

/// A single immutable read of operational events, never an advertising profile.
@MainActor
struct AdminActivityView: View {
    let model: FirebaseWorkspaceModel
    @Environment(\.scenePhase) private var scene
    @State private var days = 7
    @State private var revision = UUID()
    @State private var snapshot: ActivitySnapshot?
    @State private var failure: String?

    private struct Query: Equatable {
        let viewer: String?
        let days: Int
        let revision: UUID
        let active: Bool
    }

    private var query: Query {
        Query(viewer: model.identity?.isReviewer == true ? model.identity?.userID : nil,
              days: days, revision: revision, active: scene == .active && model.access == .available)
    }

    var body: some View {
        List {
            Section {
                Picker("Time period", selection: $days) {
                    Text("Last 24 hours").tag(1)
                    Text("Last 7 days").tag(7)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("analytics.period")
            }
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.circle")
                    Button("Try again") { revision = UUID() }
                }
            } else if let snapshot, query.active, query.viewer != nil {
                Section {
                    if snapshot.entries.isEmpty {
                        ContentUnavailableView("No activity yet", systemImage: "chart.bar",
                                               description: Text("No matching events in this period."))
                    } else {
                        Chart(CommunityEvent.allCases) { event in
                            BarMark(x: .value("Events", snapshot.count(event)),
                                    y: .value("Activity", event.rawValue))
                                .foregroundStyle(Color.accentColor)
                                .cornerRadius(4)
                        }
                        .frame(height: 170)
                        .accessibilityHidden(true)
                    }
                    ForEach(CommunityEvent.allCases) { event in
                        LabeledContent(event.rawValue, value: snapshot.count(event).formatted())
                            .monospacedDigit()
                            .accessibilityIdentifier("analytics." + event.field + "." + event.collection)
                    }
                } header: {
                    Text("Activity by event")
                } footer: {
                    Text("From \(snapshot.start.formatted()) until \(snapshot.end.formatted()). A report and its decision count separately. Decisions can concern older reports.")
                }
                if !snapshot.entries.isEmpty {
                    Section("Latest events") {
                        ForEach(Array(snapshot.entries.prefix(6).enumerated()), id: \.offset) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.element.kind.rawValue)
                                Text(item.element.at.formatted(date: .abbreviated, time: .standard))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            } else {
                ProgressView("Loading activity")
            }
            Section {
                Text("Counts use Firestore timestamps. A clip counts when its draft starts, even if the upload fails. This view does not collect message text, voice, identities or staff notes.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Community analytics")
        .navigationBarTitleDisplayMode(.inline)
        .nexusReadingColumn(maximum: 720)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision = UUID() }
                    .disabled(snapshot == nil && failure == nil)
            }
        }
        .task(id: query) { await load(query) }
    }

    private func load(_ requested: Query) async {
        snapshot = nil
        failure = nil
        guard requested.active, let uid = requested.viewer, model.account.identity?.userID == uid else { return }
        do {
            let next = try await FirestoreActivity(account: model.account).load(days: requested.days)
            guard !Task.isCancelled, query == requested else { return }
            snapshot = next
        } catch {
            guard !Task.isCancelled, query == requested else { return }
            switch error as? ActivitySnapshot.Issue {
            case .tooMany: failure = "Too many events for this period. Try the shorter view. No partial counts shown."
            case .denied: failure = "Reviewer access required. Sign in again."
            default: failure = "Activity could not be verified. Check your connection and retry."
            }
        }
    }
}

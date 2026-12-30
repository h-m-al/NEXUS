import Foundation
import SwiftUI

@MainActor
struct PlayerActivityView: View {
    let model: FirebaseWorkspaceModel
    let viewer: String
    @State private var result: PlayerActivity?
    @State private var busy = false
    @State private var problem: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
                    Button("Try again") { Task { await refresh() } }
                }
            }
            if busy { ProgressView("Loading your activity") }
            if let result {
                Section {
                    StudioHeading(symbol: "lock.fill", eyebrow: "Visible only to you",
                        title: result.completedMinutes == 0 ? "Your activity" : "\(result.completedMinutes) minutes of coaching",
                        detail: "Training time includes completed player sessions only.")
                    metric(result.joinedSquads, "Current squad seats", "person.3")
                    metric(result.publishedClips, "Published clips", "play.rectangle")
                    metric(result.completedSessions, "Sessions completed", "checkmark.circle")
                }.listRowBackground(NexusTheme.surface)
                Section("Recent uploads") {
                    if result.recentUploads.isEmpty { Text("No uploaded highlights yet.").foregroundStyle(NexusTheme.secondary) }
                    ForEach(result.recentUploads) { clip in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(clip.title).font(.headline)
                            Text(clip.game + " · " + clip.statusLabel).font(.callout).foregroundStyle(NexusTheme.secondary)
                        }
                    }
                }
                Section("Completed training") {
                    if result.recentSessions.isEmpty { Text("Completed sessions will appear here.").foregroundStyle(NexusTheme.secondary) }
                    ForEach(result.recentSessions) { session in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(session.focus).font(.headline)
                            Text(session.start.formatted(date: .abbreviated, time: .shortened) + " · \(session.minutes) min")
                                .font(.callout).foregroundStyle(NexusTheme.secondary)
                        }
                    }
                }
            }
        }
        .nexusReadingColumn()
        .navigationTitle("My activity").navigationBarTitleDisplayMode(.inline)
        .refreshable { await refresh() }
        .task(id: phase == .active) {
            if phase == .active { await refresh() } else { result = nil }
        }
    }

    private func metric(_ value: Int, _ title: String, _ icon: String) -> some View {
        LabeledContent {
            Text(value, format: .number).font(.headline.monospacedDigit())
        } label: { Label(title, systemImage: icon) }
        .accessibilityElement(children: .combine)
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let current = try await PlayerActivity.load(account: model.account, viewer: viewer)
            try Task.checkCancellation()
            guard phase == .active, model.account.identity?.userID == viewer else { return }
            result = current
            problem = nil
        } catch is CancellationError { }
        catch { result = nil; problem = error.localizedDescription }
    }
}

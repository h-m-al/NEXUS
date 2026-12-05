import SwiftUI

struct CoachPracticeView: View {
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    NexusBadge("Coach demo")
                    Text("Session prep").font(.title2.bold())
                    Text("Use these fictional practice plans to rehearse a coaching session.")
                        .foregroundStyle(NexusTheme.secondary)
                }
                .padding(.vertical, 5)
            }
            .listRowBackground(NexusTheme.surface)

            Section("Practice plans") {
                ForEach(PracticePlan.samples) { plan in
                    NavigationLink {
                        List {
                            Section("Learning objective") {
                                Text(plan.objective)
                            }
                            Section("Run the drill") {
                                ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                                    Label {
                                        Text(step)
                                    } icon: {
                                        Text(String(index + 1)).monospacedDigit()
                                            .foregroundStyle(NexusTheme.accent)
                                    }
                                }
                            }
                            Section("Ask the player") { Text(plan.debrief) }
                        }
                        .navigationTitle(plan.title)
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(plan.title).font(.headline)
                            Text(plan.game).font(.subheadline).foregroundStyle(NexusTheme.secondary)
                        }
                    }
                }
            }
            .listRowBackground(NexusTheme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(NexusTheme.background)
        .navigationTitle("Coach dashboard")
    }
}

nonisolated private struct PracticePlan: Identifiable {
    let title: String
    let game: String
    let objective: String
    let steps: [String]
    let debrief: String
    var id: String { title }

    static let samples = [
        PracticePlan(title: "Retake timing", game: "VALORANT", objective: "Coordinate a two-player site retake around one shared cue.", steps: [
            "Ask the player to identify the exposed angle before moving.",
            "Rehearse the call, utility timing and first trade in a custom round.",
            "Repeat with the entry and support players swapping roles."
        ], debrief: "Which call gave your teammate enough time to trade?"),
        PracticePlan(title: "Back-post rotation", game: "Rocket League", objective: "Keep a defender available when a teammate challenges the ball.", steps: [
            "Pause a sample replay at the first defensive challenge.",
            "Trace a route to the back post and name the uncovered lane.",
            "Replay the possession and compare the second defender’s position."
        ], debrief: "When could you challenge without leaving the goal exposed?")
    ]
}

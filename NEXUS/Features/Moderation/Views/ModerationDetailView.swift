import SwiftUI

struct ModerationDetailView: View {
    let viewModel: ModerationViewModel
    let reportID: String
    @State private var showsDismissConfirmation = false

    var body: some View {
        Group {
            // Look up by ID each time, rather than keeping a stale copy of the report.
            if let report = viewModel.report(withID: reportID) {
                List {
                    Section("Report") {
                        LabeledContent("Reference", value: report.id)
                        LabeledContent("Status", value: report.status.title)
                        LabeledContent("Type", value: report.kind.title)
                        LabeledContent("Reported player", value: report.reportedPlayer)
                        LabeledContent("Reason", value: report.reason)
                        LabeledContent("Priority", value: report.priority == .high ? "High" : "Normal")
                        LabeledContent("Reported") {
                            Text(report.reportedAt, format: .dateTime.day().month().hour().minute())
                        }
                    }
                    Section("Reported content · sample") {
                        Text(report.contentPreview).textSelection(.enabled)
                    }
                    Section("Reporter’s note") {
                        Text(report.reporterNote)
                    }
                    Section {
                        if report.status == .pending {
                            Button("Dismiss report", role: .destructive) {
                                // Opening the dialog does not change the report.
                                showsDismissConfirmation = true
                            }
                            .accessibilityIdentifier("moderation.dismissButton")
                            .confirmationDialog(
                                "Dismiss \(report.id)?", isPresented: $showsDismissConfirmation,
                                titleVisibility: .visible
                            ) {
                                Button("Dismiss report", role: .destructive) {
                                    viewModel.dismissReport(withID: reportID)
                                }
                                .accessibilityIdentifier("moderation.confirmDismissal")
                                Button("Cancel", role: .cancel) { }
                            } message: {
                                Text("Close this report without penalising the player. This decision is saved only on this device.")
                            }
                        } else {
                            Label("Report dismissed", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.teal)
                            if let reviewedAt = report.reviewedAt {
                                LabeledContent("Reviewed") {
                                    Text(reviewedAt, format: .dateTime.day().month().hour().minute())
                                }
                            }
                        }
                    } header: {
                        Text("Decision")
                    } footer: {
                        Text("Sprint 1 demo: dismissal only. Warnings, suspensions, bans and coach verification are not implemented here. This is not a secured admin session.")
                    }
                }
                .listStyle(.insetGrouped)
            } else {
                ContentUnavailableView(
                    "Report not found", systemImage: "doc.questionmark",
                    description: Text("Return to the queue and select another report.")
                )
            }
        }
        .navigationTitle("Review report")
        .navigationBarTitleDisplayMode(.inline)
    }
}

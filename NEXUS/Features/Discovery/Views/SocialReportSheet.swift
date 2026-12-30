import Foundation
import SwiftUI

struct SocialReportSheet: View {
    let subject: String
    let evidence: String
    let submit: @MainActor (String) throws -> SubmittedReport
    @Environment(\.dismiss) private var dismiss
    @State private var reason = "Harassment"
    @State private var errorText: String?
    @State private var submitted: SubmittedReport?
    private let reasons = ["Harassment", "Spam", "Unsafe content", "Privacy concern"]

    var body: some View {
        NavigationStack {
            if let submitted {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        StudioHeading(symbol: "checkmark.shield.fill", eyebrow: "Local demo",
                                      title: "Report recorded",
                                      detail: "Pending review by the Admin demo. You can follow it in Profile → My Reports.")
                        NexusCard {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(subject).font(.headline)
                                Text(submitted.id).font(.footnote.monospacedDigit())
                                    .foregroundStyle(NexusTheme.secondary)
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                    .accessibilityIdentifier("local.report.reference")
                            }
                        }
                        NavigationLink {
                            PersonalReportView(history: submitted.history, reportID: submitted.id)
                        } label: {
                            Label("View my report", systemImage: "doc.text")
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(StudioAction())
                        .accessibilityIdentifier("local.report.view")
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                    .padding(20)
                }
                .background(NexusTheme.background)
                .navigationTitle("Report submitted")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }.accessibilityIdentifier("local.report.done")
                    }
                }
            } else {
                Form {
                    Section { StudioHeading(symbol: "flag", eyebrow: "Local report", title: subject, detail: "Choose a reason. Only the Admin demo can review it here.") }
                    Section("Evidence shared with the local Admin") { Text(evidence) }
                    Picker("Reason", selection: $reason) { ForEach(reasons, id: \.self) { Text($0) } }
                    if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
                    Button("Submit local report") {
                        guard submitted == nil else { return }
                        do { submitted = try submit(reason) }
                        catch { errorText = error.localizedDescription }
                    }.buttonStyle(StudioAction()).disabled(submitted != nil).accessibilityIdentifier("local.report.send")
                }
                .nexusReadingColumn(maximum: 600)
                .navigationTitle("Report content")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
        }
    }
}

import SwiftUI

struct SocialReportSheet: View {
    let subject: String
    let evidence: String
    let submit: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason = "Harassment"
    @State private var errorText: String?
    @State private var submitted = false
    private let reasons = ["Harassment", "Spam", "Unsafe content", "Privacy concern"]

    var body: some View {
        NavigationStack {
            if submitted {
                ContentUnavailableView {
                    Label("Report recorded", systemImage: "checkmark.shield")
                } description: {
                    Text("The Admin persona can review this evidence on this device.")
                } actions: {
                    Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
                }
            } else {
                Form {
                    Section("Subject") { Text(subject) }
                    Section("Evidence shared with the local Admin") { Text(evidence) }
                    Picker("Reason", selection: $reason) { ForEach(reasons, id: \.self) { Text($0) } }
                    if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
                    Button("Submit local report") {
                        do { try submit(reason); submitted = true }
                        catch { errorText = error.localizedDescription }
                    }
                }
                .navigationTitle("Report content")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
        }
    }
}

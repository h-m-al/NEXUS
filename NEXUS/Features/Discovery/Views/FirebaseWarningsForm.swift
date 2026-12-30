import Foundation
import SwiftUI

@MainActor
struct FirebaseWarningsForm: View {
    let model: FirebaseWorkspaceModel
    @State private var notices: [FirebasePlayerWarnings.Notice] = []
    @State private var next: String?
    @State private var loaded = false
    @State private var selected: FirebasePlayerWarnings.Notice?
    @State private var results: [String: WarningAppeal] = [:]
    private var service: FirebasePlayerWarnings { FirebasePlayerWarnings(account: model.account) }

    var body: some View {
        Section("Account warnings") {
            if loaded && notices.isEmpty {
                StudioHeading(symbol: "checkmark.shield", eyebrow: "Private notices", title: "No warnings",
                              detail: "Account notices will appear here.")
            }
            ForEach(notices) { notice in
                VStack(alignment: .leading, spacing: 8) {
                    StudioCaseRow(symbol: "envelope.open", title: notice.message,
                        context: notice.issuedAt.formatted(date: .abbreviated, time: .shortened),
                        status: label(notice),
                        priority: notice.acknowledgedAt == nil)
                    .accessibilityIdentifier("warning.notice." + notice.id)
                    if let date = notice.acknowledgedAt {
                        Label("Acknowledged " + date.formatted(), systemImage: "checkmark.circle").font(.footnote)
                        if notice.appealable && model.account.configuration.isEmulator {
                            Button(notice.appealedAt == nil && results[notice.id] == nil ? "Appeal warning" : "View appeal",
                                   systemImage: "doc.text") { selected = notice }
                                .buttonStyle(.borderless).frame(minHeight: 44)
                                .accessibilityIdentifier("warning.appeal." + notice.id)
                        }
                    } else {
                        if notice.appealable && model.account.configuration.isEmulator {
                            Text("Acknowledging means you’ve read this warning. You can appeal it afterwards.")
                                .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        }
                        Button("Acknowledge warning") {
                            model.perform {
                                try await service.acknowledge(notice)
                                try await load()
                                return "Warning acknowledged."
                            }
                        }.buttonStyle(StudioAction()).accessibilityIdentifier("warning.acknowledge." + notice.id)
                    }
                }
            }
            if let next { Button("Older warnings") { model.perform { try await load(after: next); return nil } } }
            Button("Refresh warnings") { model.perform { try await load(); return nil } }
        }.task { if !loaded { model.perform { try await load(); return nil } } }
        .privacySensitive()
        .studioSheet(item: $selected) { notice in
            WarningAppealPanel(account: model.account, access: .player(notice)) { receipt in
                results[receipt.id] = receipt
            }
        }
    }

    private func label(_ notice: FirebasePlayerWarnings.Notice) -> String {
        if notice.withdrawnAt != nil { return WarningAppeal.Status.withdrawn.label }
        if let appeal = results[notice.id] { return appeal.status.label }
        if notice.appealedAt != nil { return "Appeal submitted" }
        return notice.acknowledgedAt == nil ? "Needs acknowledgement" : "Read"
    }

    private func load(after token: String? = nil) async throws {
        let result = try await service.page(after: token)
        try Task.checkCancellation()
        var seen = Set<String>()
        notices = ((token == nil ? [] : notices) + result.notices).filter { seen.insert($0.id).inserted }
        next = result.next
        loaded = true
    }
}

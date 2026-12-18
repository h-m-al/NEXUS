import SwiftUI

@MainActor
struct FirebaseWarningBanner: View {
    let model: FirebaseWorkspaceModel
    let open: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var unread = false

    var body: some View {
        Group {
            if unread {
                Section { Button("Review your account warning", systemImage: "exclamationmark.bubble", action: open) }
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            unread = (try? await FirebasePlayerWarnings(account: model.account).hasUnread()) == true
        }
    }
}

@MainActor
struct FirebaseWarningsForm: View {
    let model: FirebaseWorkspaceModel
    @State private var notices: [FirebasePlayerWarnings.Notice] = []
    @State private var next: String?
    @State private var loaded = false
    private var service: FirebasePlayerWarnings { FirebasePlayerWarnings(account: model.account) }

    var body: some View {
        Section("Account warnings") {
            if loaded && notices.isEmpty { Text("You have no warnings.").foregroundStyle(.secondary) }
            ForEach(notices) { notice in
                VStack(alignment: .leading, spacing: 8) {
                    Text(notice.message)
                    Text(notice.issuedAt.formatted()).font(.footnote).foregroundStyle(.secondary)
                    if let date = notice.acknowledgedAt {
                        Label("Acknowledged " + date.formatted(), systemImage: "checkmark.circle").font(.footnote)
                    } else {
                        Button("Acknowledge warning") {
                            model.perform {
                                try await service.acknowledge(notice)
                                try await load()
                                return "Warning acknowledged."
                            }
                        }
                    }
                }
            }
            if let next { Button("Older warnings") { model.perform { try await load(after: next); return nil } } }
            Button("Refresh warnings") { model.perform { try await load(); return nil } }
        }.task { if !loaded { model.perform { try await load(); return nil } } }
    }

    private func load(after token: String? = nil) async throws {
        let result = try await service.page(after: token)
        notices = token == nil ? result.notices : notices + result.notices
        next = result.next
        loaded = true
    }
}

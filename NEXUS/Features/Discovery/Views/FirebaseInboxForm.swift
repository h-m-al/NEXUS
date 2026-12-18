import SwiftUI

@MainActor
struct FirebaseInboxForm: View {
    let model: FirebaseWorkspaceModel
    let viewer: String
    @State private var recipient = ""
    @State private var acceptsMessages = true
    @State private var conversation: Contact?
    @State private var requestedPeer: String?
    @State private var history = ConnectedMessageHistory()
    private var messages: [ConnectedMessage] { history.messages }
    @State private var loaded = false
    @State private var busy = false
    @State private var errorText: String?
    @Environment(\.scenePhase) private var phase

    init(model: FirebaseWorkspaceModel, viewer: String, initialPeer: String = "") {
        self.model = model
        self.viewer = viewer
        _recipient = State(initialValue: initialPeer)
        _requestedPeer = State(initialValue: FirebaseIdentityService.validUID(initialPeer) && initialPeer != viewer ? initialPeer : nil)
    }

    private struct Contact: Identifiable, Equatable { let id: String }
    private var service: FirebaseDirectMessages { .init(account: model.account, viewer: viewer) }
    private var recent: [ConnectedMessage] {
        var seen = Set<String>()
        return messages.filter { seen.insert($0.peer(for: viewer)).inserted }
    }

    var body: some View {
        Section {
            TextField("Player account ID", text: $recipient).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Open conversation") { conversation = Contact(id: recipient.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .disabled(!FirebaseIdentityService.validUID(recipient.trimmingCharacters(in: .whitespacesAndNewlines)) ||
                          recipient.trimmingCharacters(in: .whitespacesAndNewlines) == viewer || !loaded)
        } header: {
            Text("New conversation")
        } footer: {
            Text("Use the player’s account ID or open a conversation from their shared profile.")
        }
        Section("Message privacy") {
            Toggle("Allow incoming messages", isOn: Binding(get: { acceptsMessages }, set: { value in
                Task { await setPreference(value) }
            })).disabled(busy || !loaded)
        }
        Section("Conversations") {
            if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
            if busy { ProgressView() }
            if loaded && recent.isEmpty { Text("No conversations yet.").foregroundStyle(.secondary) }
            ForEach(recent) { message in
                let peer = message.peer(for: viewer)
                Button { conversation = Contact(id: peer) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(peer).font(.headline)
                        Text(message.body).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            if history.older != nil { Button("Load earlier conversations") { Task { await load(more: true) } }.disabled(busy) }
            Button("Refresh messages") { Task { await load() } }.disabled(busy)
        }
        .task(id: phase == .active && conversation == nil) {
            guard phase == .active, conversation == nil else { return }
            await load()
        }
        .sheet(item: $conversation) { contact in
            NavigationStack { FirebaseConversationView(service: service, peer: contact.id, model: model) }
        }
    }

    private func setPreference(_ value: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { try await service.setAcceptsMessages(value); acceptsMessages = value; errorText = nil }
        catch IdentityIssue.signInAgain { model.endSession() }
        catch { errorText = error.localizedDescription }
    }

    private func load(more: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if !loaded { try await service.openInbox() }
            let preference = try await service.acceptsMessages()
            let refreshed = try await history.loading(more: more) { try await service.page(after: $0) }
            try Task.checkCancellation()
            acceptsMessages = preference
            history = refreshed
            loaded = true
            errorText = nil
            if let requestedPeer {
                self.requestedPeer = nil
                conversation = Contact(id: requestedPeer)
            }
        } catch is CancellationError { }
        catch IdentityIssue.signInAgain { model.endSession() }
        catch { errorText = error.localizedDescription }
    }
}

@MainActor
private struct FirebaseConversationView: View {
    let service: FirebaseDirectMessages
    let peer: String
    let model: FirebaseWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var history = ConnectedMessageHistory()
    private var messages: [ConnectedMessage] { history.messages }
    @State private var loaded = false
    @State private var blocked = false
    @State private var draft = ""
    @State private var outgoingID = UUID()
    @State private var busy = false
    @State private var errorText: String?
    @State private var reporting: ConnectedMessage?

    var body: some View {
        List {
            if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
            if !loaded { ProgressView("Loading conversation") }
            if history.older != nil { Button("Load older messages") { Task { await load(more: true) } }.disabled(busy) }
            if loaded && messages.isEmpty { Text("Start the conversation").foregroundStyle(.secondary) }
            ForEach(messages.reversed()) { message in
                let own = message.sender == service.viewer
                VStack(alignment: own ? .trailing : .leading, spacing: 4) {
                    Text(message.body).textSelection(.enabled).padding(12)
                        .foregroundStyle(own ? NexusTheme.onAccent : NexusTheme.text)
                        .background(own ? NexusTheme.accent : NexusTheme.surface, in: RoundedRectangle(cornerRadius: 15))
                    if let clipID = SharedHighlight.id(in: message.body) {
                        NavigationLink("Open highlight") { SharedHighlightView(model: model, id: clipID) }
                    }
                    HStack(spacing: 8) {
                        Text(message.sentAt, format: .dateTime.month().day().hour().minute())
                        if own {
                            Text(message.readAt == nil ? "Sent" : "Read")
                        } else {
                            Button("Report") { reporting = message }.buttonStyle(.borderless)
                        }
                    }.font(.caption).foregroundStyle(NexusTheme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: own ? .trailing : .leading)
                .task(id: phase == .active && reporting == nil && !blocked && message.readAt == nil) {
                    guard !own, reporting == nil, !blocked, phase == .active, message.readAt == nil else { return }
                    do { try await service.markRead(message) }
                    catch is CancellationError { }
                    catch CaseServiceIssue.denied { } // A block keeps the receipt private.
                    catch IdentityIssue.signInAgain { model.endSession() }
                    catch { errorText = error.localizedDescription }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if blocked {
                Label("You blocked this contact", systemImage: "hand.raised").padding()
            } else {
                HStack {
                    TextField("Message", text: $draft, axis: .vertical)
                        .lineLimit(1...5).padding(9).background(NexusTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .disabled(busy).onChange(of: draft) { _, _ in outgoingID = UUID() }
                    Button("Send", systemImage: "arrow.up.circle.fill") { Task { await send() } }
                        .labelStyle(.iconOnly).font(.title).frame(minWidth: 44, minHeight: 44)
                        .disabled(!loaded || busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding().background(.bar)
            }
        }
        .navigationTitle(peer).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Contact options", systemImage: "ellipsis.circle") {
                    Button(blocked ? "Unblock contact" : "Block contact") { Task { await block() } }
                }.disabled(!loaded || busy)
            }
        }
        .sheet(item: $reporting) { message in
            ConnectedMessageReport(model: model, message: message)
        }
        .task(id: phase == .active && reporting == nil) {
            guard phase == .active, reporting == nil else { return }
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(6)) } catch { break }
            }
        }
        .refreshable { await load() }
    }

    private func load(more: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let isBlocked = try await service.isBlocked(peer)
            let refreshed = try await history.loading(more: more) { try await service.page(peer: peer, after: $0) }
            try Task.checkCancellation()
            history = refreshed
            blocked = isBlocked
            loaded = true
            errorText = nil
        } catch is CancellationError { }
        catch IdentityIssue.signInAgain { model.endSession() }
        catch { errorText = error.localizedDescription }
    }

    private func send() async {
        guard !busy else { return }
        busy = true
        do {
            try await service.send(id: outgoingID, to: peer, body: draft)
            draft = ""
            outgoingID = UUID()
            busy = false
            await load()
        } catch {
            busy = false
            errorText = (error as? CaseServiceIssue) == .denied
                ? "Messaging is unavailable for this contact." : error.localizedDescription
        }
    }

    private func block() async {
        guard !busy else { return }
        busy = true
        do { try await service.setBlocked(!blocked, peer: peer); blocked.toggle(); errorText = nil }
        catch { errorText = error.localizedDescription }
        busy = false
    }
}

@MainActor
private struct ConnectedMessageReport: View {
    let model: FirebaseWorkspaceModel
    let message: ConnectedMessage
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var reportID = UUID()
    @State private var sending = false
    @State private var submitted = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                if submitted {
                    Section("Report submitted") {
                        Text("Check the moderator’s decision under Profile → My reports.")
                        Text(reportID.uuidString).textSelection(.enabled)
                        ShareLink(item: reportID.uuidString) { Label("Share receipt", systemImage: "square.and.arrow.up") }
                    }
                } else {
                    Section("Evidence shared with the reviewer") { Text(String(message.body.prefix(400))) }
                    TextField("Reason", text: $reason, axis: .vertical)
                    if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
                    Button("Submit report") {
                        sending = true
                        Task {
                            do {
                                try await model.cases.submitReport(id: reportID, subject: "dm-" + message.id,
                                    reason: reason, evidence: String(message.body.prefix(400)), reportedUID: message.sender)
                                submitted = true
                                sending = false
                            } catch { sending = false; errorText = error.localizedDescription }
                        }
                    }.disabled(sending || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .interactiveDismissDisabled(sending)
            .navigationTitle("Report message").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(submitted ? "Done" : "Cancel") { dismiss() }.disabled(sending) } }
        }
    }
}

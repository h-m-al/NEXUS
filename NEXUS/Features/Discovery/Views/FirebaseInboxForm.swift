import SwiftUI

@MainActor
struct FirebaseInboxForm: View {
    let model: FirebaseWorkspaceModel
    let viewer: String
    @State private var recipient = ""
    @State private var acceptsMessages = true
    @State private var conversation: Contact?
    @Binding var requestedPeer: String?
    @State private var history = ConnectedMessageHistory()
    @State private var handles: [String: String] = [:]
    @State private var loaded = false
    @State private var busy = false
    @State private var errorText: String?
    @Environment(\.scenePhase) private var phase

    private struct Contact: Identifiable, Equatable { let id: String }
    private var service: FirebaseDirectMessages { .init(account: model.account, viewer: viewer) }
    private var recent: [ConnectedMessageHistory.Thread] { history.threads(for: viewer) }

    init(model: FirebaseWorkspaceModel, viewer: String, requestedPeer: Binding<String?>) {
        self.model = model
        self.viewer = viewer
        _requestedPeer = requestedPeer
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
            if busy && !loaded { ProgressView() }
            if loaded && recent.isEmpty { Text("No conversations yet.").foregroundStyle(.secondary) }
            ForEach(recent) { thread in
                let peer = thread.id
                let message = thread.latest
                Button { conversation = Contact(id: peer) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(handles[peer] ?? peer).font(.headline).lineLimit(2)
                            Spacer()
                            if thread.unread {
                                Label("Unread", systemImage: "circle.fill").font(.caption.bold()).foregroundStyle(NexusTheme.accent)
                            }
                        }
                        Text(SharedHighlight.preview(message.body)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .task(id: peer) {
                    let profile = try? await FirebaseGamerCards(account: model.account).read(peer)
                    if !Task.isCancelled { handles[peer] = profile.map { "@" + $0.card.handle } }
                }
            }
            if history.older != nil { Button("Load earlier conversations") { Task { await load(more: true) } }.disabled(busy) }
            Button("Refresh messages") { Task { await load() } }.disabled(busy)
        }
        .task(id: phase == .active && conversation == nil) {
            guard phase == .active, conversation == nil else { return }
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
        .sheet(item: $conversation) { contact in
            NavigationStack { FirebaseConversationView(service: service, peer: contact.id, model: model, handle: handles[contact.id]) }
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
            if let peer = requestedPeer {
                requestedPeer = nil
                if FirebaseIdentityService.validUID(peer), peer != viewer {
                    recipient = peer
                    conversation = Contact(id: peer)
                }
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
    let handle: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var history = ConnectedMessageHistory()
    private var messages: [ConnectedMessage] { history.messages }
    @State private var loaded = false
    @State private var blocked = false
    @State private var draft = ""
    @State private var outgoingID = UUID()
    @State private var sending = false
    @State private var sendIssue: String?
    @State private var busy = false
    @State private var errorText: String?
    @State private var reporting: ConnectedMessage?
    @State private var visibleTail: String?
    @State private var hasNewMessages = false

    var body: some View {
        ScrollViewReader { proxy in
            messageList
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: messages.first?.id) { old, new in
                    guard let new else { return }
                    if old == nil || visibleTail == old || messages.first?.sender == service.viewer {
                        proxy.scrollTo(new, anchor: .bottom)
                        hasNewMessages = false
                    } else { hasNewMessages = true }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 6) {
                        if let issue = sendIssue ?? errorText {
                            Text(issue).foregroundStyle(NexusTheme.danger).padding(.horizontal)
                        }
                        if hasNewMessages, let latest = messages.first {
                            Button("New messages", systemImage: "arrow.down") {
                                proxy.scrollTo(latest.id, anchor: .bottom)
                                hasNewMessages = false
                            }.buttonStyle(.bordered)
                        }
                        composer
                    }.background(.bar)
                }
        }
        .navigationTitle(handle ?? peer).navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(sending)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(sending) }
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

    private var messageList: some View {
        List {
            if !loaded && errorText == nil { ProgressView("Loading conversation") }
            if history.older != nil { Button("Load older messages") { Task { await load(more: true) } }.disabled(busy) }
            if loaded && messages.isEmpty { Text("Start the conversation").foregroundStyle(.secondary) }
            ForEach(messages.reversed()) { message in
                let own = message.sender == service.viewer
                VStack(alignment: own ? .trailing : .leading, spacing: 4) {
                    Text(SharedHighlight.preview(message.body)).textSelection(.enabled).padding(12)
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
                .id(message.id)
                .onAppear {
                    if message.id == messages.first?.id { visibleTail = message.id; hasNewMessages = false }
                }
                .onDisappear { if visibleTail == message.id { visibleTail = nil } }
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
    }

    @ViewBuilder private var composer: some View {
        if blocked {
            Label("You blocked this contact", systemImage: "hand.raised").padding()
        } else {
            HStack {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...5).padding(9).background(NexusTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .disabled(sending).onChange(of: draft) { _, _ in outgoingID = UUID(); sendIssue = nil }
                Button("Send", systemImage: "arrow.up.circle.fill") { Task { await send() } }
                    .labelStyle(.iconOnly).font(.title).frame(minWidth: 44, minHeight: 44)
                    .disabled(!loaded || busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding()
        }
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
        sending = true
        defer { sending = false }
        sendIssue = nil
        do {
            try await service.send(id: outgoingID, to: peer, body: draft)
            draft = ""
            outgoingID = UUID()
            busy = false
            await load()
        } catch {
            busy = false
            sendIssue = (error as? CaseServiceIssue) == .denied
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
                        Text("Open My reports in Profile to check the moderator’s decision.")
                        Text(reportID.uuidString).textSelection(.enabled)
                        ShareLink(item: reportID.uuidString) { Label("Share receipt", systemImage: "square.and.arrow.up") }
                    }
                } else {
                    Section {
                        Text(message.body).textSelection(.enabled)
                    } header: { Text("Reported message") } footer: {
                        Text("The moderator will receive this message, the sender’s account ID and your reason. The rest of your conversation stays private.")
                    }
                    TextField("Reason", text: $reason, axis: .vertical)
                    if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
                    Button("Submit report") {
                        guard !sending else { return }
                        sending = true
                        Task {
                            do {
                                try await model.cases.submitReport(id: reportID, subject: "dm-" + message.id,
                                    reason: reason, evidence: message.body, reportedUID: message.sender)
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

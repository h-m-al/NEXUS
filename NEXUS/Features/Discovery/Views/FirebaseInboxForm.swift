import Foundation
import SwiftUI

@MainActor
struct FirebaseInboxForm: View {
    let model: FirebaseWorkspaceModel
    let viewer: String
    let header: WorkspaceFormHeader
    @State private var recipient = ""
    @State private var acceptsMessages = true
    @State private var restricted = Set<String>()
    @State private var unreadOnly = false
    @State private var newMessage = false
    @State private var handleRevision = UUID()
    @State private var pendingInvites = 0
    @State private var conversation: Contact?
    @Binding var requestedPeer: String?
    @State private var history = ConnectedMessageHistory()
    @State private var cleared: [String: Date] = [:]
    @State private var handles: [String: String] = [:]
    @State private var loaded = false
    @State private var busy = false
    @State private var errorText: String?
    @Environment(\.scenePhase) private var phase

    private struct Contact: Identifiable, Equatable { let id: String }
    private var service: FirebaseDirectMessages { .init(account: model.account, viewer: viewer) }
    @State private var loadedRevision: UUID?
    @State private var pendingReadRefresh = false
    private var recent: [ConnectedMessageHistory.Thread] {
        guard loadedRevision == model.inboxRevision else { return [] }
        return history.threads(for: viewer, cleared: cleared)
    }

    init(model: FirebaseWorkspaceModel, viewer: String, header: WorkspaceFormHeader, requestedPeer: Binding<String?>) {
        self.header = header
        self.model = model
        self.viewer = viewer
        _requestedPeer = requestedPeer
    }

    private func loadHandle(_ peer: String, revision: UUID) async {
        guard phase == .active, conversation == nil, !restricted.contains(peer),
              !ConnectedMessageHistory.Thread.isClosed(peer) else { handles[peer] = nil; return }
        let text = try? await FirebaseGamerCards(account: model.account).displayHandle(peer)
        guard !Task.isCancelled, model.account.identity?.userID == viewer,
              revision == handleRevision, !restricted.contains(peer) else { return }
        handles[peer] = text.map { "@" + $0 }
    }

    var body: some View {
        Form {
            header
            sections
        }
        .onChange(of: conversation) { _, value in
            if value == nil {
                handles = [:]
                handleRevision = UUID()
                pendingReadRefresh = true
                loadedRevision = nil
            }
        }
        .task(id: phase == .active && conversation == nil) {
            guard phase == .active, conversation == nil else { return }
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
        .studioSheet(item: $conversation) { contact in
            NavigationStack { FirebaseConversationView(service: service, peer: contact.id, model: model, handle: handles[contact.id]).id(contact.id) }
        }
    }

    @ViewBuilder private var sections: some View {
        let threads = recent
        let visibleThreads = threads.filter { !unreadOnly || ($0.unread && !restricted.contains($0.id)) }
        let drafts = model.drafts.unsentPeers(for: viewer, excluding: restricted.union(threads.map(\.id)))
        let showDrafts = !unreadOnly && loaded && loadedRevision == model.inboxRevision && !drafts.isEmpty
        let revision = handleRevision
        Section {
            StudioPair {
                Text("Conversations").font(.headline).accessibilityAddTraits(.isHeader)
            } second: {
                Button { unreadOnly.toggle() } label: {
                    Label(unreadOnly ? "Show all" : "Unread", systemImage: unreadOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .frame(minHeight: 44)
                }.buttonStyle(.borderless).accessibilityIdentifier("inbox.unread")
                    .accessibilityAddTraits(unreadOnly ? .isSelected : [])
            }
            if let errorText { Label(errorText, systemImage: "wifi.exclamationmark").foregroundStyle(NexusTheme.danger) }
            if busy && !loaded { ProgressView("Opening inbox") }
            if showDrafts {
                ForEach(drafts, id: \.self) { peer in
                    Button { conversation = Contact(id: peer) } label: {
                        MessageSummaryRow(name: handles[peer] ?? "Player · " + String(peer.suffix(6)),
                            detail: "Unsent · Kept until sign-out", time: nil,
                            unread: false, blocked: false, hasDraft: true)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("inbox.draft." + peer)
                    .task(id: revision) { await loadHandle(peer, revision: revision) }
                }
            }
            if loaded && !showDrafts && visibleThreads.isEmpty && loadedRevision == model.inboxRevision {
                if unreadOnly {
                    Text(history.older == nil ? "No unread conversations." : "No unread messages on the loaded pages.")
                    Button("Show all conversations") { unreadOnly = false }
                } else {
                    Text(history.older == nil ? "Your inbox is empty. Open a shared profile or start a conversation below." :
                            "No visible conversations on this page. Load earlier conversations to see more.")
                }
            }
            ForEach(visibleThreads) { thread in
                let peer = thread.id
                let message = thread.latest
                let blocked = restricted.contains(peer)
                let title = thread.closed ? "Account removed" : (handles[peer] ?? "Player · " + String(peer.suffix(6)))
                Button { conversation = Contact(id: peer) } label: {
                    MessageSummaryRow(name: blocked ? "Blocked player" : title,
                        detail: (message.sender == viewer ? "You · " : "") + SharedHighlight.preview(message.body),
                        time: message.sentAt, unread: thread.unread, blocked: blocked,
                        hasDraft: model.drafts.value(for: viewer, peer: peer) != nil)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("inbox.thread." + peer)
                .task(id: revision) { await loadHandle(peer, revision: revision) }
            }
            if history.older != nil && !pendingReadRefresh { Button("Load earlier conversations") { Task { await load(more: true) } }.disabled(busy) }
            Button("Refresh messages", systemImage: "arrow.clockwise") { Task { await load() } }
                .disabled(busy).accessibilityIdentifier("inbox.refresh")
        }
        .listRowBackground(NexusTheme.surface)
        Section {
            DisclosureGroup("New conversation", isExpanded: $newMessage) {
                TextField("Player account ID", text: $recipient).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Open conversation") { conversation = Contact(id: recipient.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .accessibilityIdentifier("inbox.open")
                    .disabled(!FirebaseDirectMessages.canAddress(recipient.trimmingCharacters(in: .whitespacesAndNewlines),
                                                                 from: viewer) || !loaded)
            }
        } footer: {
            Text("Ask for the account ID shown under Profile, or open a conversation from their shared profile.")
        }
        Section("Message privacy") {
            NavigationLink {
                FriendsAndPrivacyView(model: model, viewer: viewer)
            } label: {
                Label(pendingInvites > 0 ? "Friends and privacy · \(pendingInvites) pending" : "Friends and privacy",
                      systemImage: "person.2")
            }.accessibilityIdentifier("inbox.contacts")
            Toggle("Allow incoming messages", isOn: Binding(get: { acceptsMessages }, set: { value in
                Task { await setPreference(value) }
            })).disabled(busy || !loaded)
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
            if !loaded { try await model.ensureInbox(for: viewer) }
            let handleToken = handleRevision
            let revision = model.inboxRevision
            let preference = try await service.acceptsMessages()
            let refreshed = try await history.loading(more: more, recheckReceipts: pendingReadRefresh) {
                try await service.page(after: $0)
            }
            let cutoff = try await service.clearDates()
            let restrictions = Set(try await service.blockedPlayers())
            let contacts = try await service.invitations()
            try Task.checkCancellation()
            guard model.inboxRevision == revision, model.account.identity?.userID == viewer,
                  handleRevision == handleToken, conversation == nil else { return }
            if !more { pendingReadRefresh = false }
            loadedRevision = revision
            restricted = restrictions
            for peer in restrictions { handles.removeValue(forKey: peer) }
            pendingInvites = contacts.filter { !$0.accepted && $0.recipient == viewer && !restrictions.contains($0.sender) }.count
            handleRevision = UUID()
            acceptsMessages = preference
            cleared = cutoff
            history = refreshed
            loaded = true
            errorText = nil
            if let peer = requestedPeer {
                requestedPeer = nil
                if FirebaseDirectMessages.canAddress(peer, from: viewer) {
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
struct FirebaseConversationView: View {
    let service: FirebaseDirectMessages
    let peer: String
    let model: FirebaseWorkspaceModel
    let handle: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var history = ConnectedMessageHistory()
    @State private var cleared: [String: Date] = [:]
    @State private var confirmingClear = false
    @State private var confirmingBlock = false
    private var closed: Bool { ConnectedMessageHistory.Thread.isClosed(peer) }
    private var messages: [ConnectedMessage] { history.visible(to: service.viewer, cleared: cleared) }
    private var canLoadEarlier: Bool {
        guard let older = history.older else { return false }
        guard let cutoff = cleared[peer] else { return true }
        return older.sentAt > cutoff
    }
    @State private var loaded = false
    @State private var blocked = false
    private var draft: String { model.drafts.value(for: service.viewer, peer: peer)?.text ?? "" }
    private var messageText: Binding<String> {
        Binding(get: { draft }, set: { value in
            model.editMessage(value, viewer: service.viewer, peer: peer)
            sendIssue = nil
        })
    }
    @State private var sending = false
    @State private var sendIssue: String?
    @State private var busy = false
    @State private var errorText: String?
    @State private var reporting: ConnectedMessage?
    @State private var visibleTail: String?
    @State private var visibleRows: Set<String> = []
    @State private var presented = false
    @State private var clearing = false
    private var foreground: Bool {
        presented && phase == .active && reporting == nil && !confirmingClear && !confirmingBlock && !clearing && !closed
    }
    private var length: Int { draft.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count }
    @State private var hasNewMessages = false
    @FocusState private var writing: Bool
    @State private var readRevision = UUID()
    @State private var acknowledged = Set<String>()
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let visible = messages
        ScrollViewReader { proxy in
            messageList(visible)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: visible.first?.id) { old, new in
                    guard let new else { return }
                    if old == nil || visibleTail == old || visible.first?.sender == service.viewer {
                        proxy.scrollTo(new, anchor: .bottom)
                        hasNewMessages = false
                    } else { hasNewMessages = true }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 6) {
                        if let issue = sendIssue ?? errorText {
                            Text(issue).foregroundStyle(NexusTheme.danger).padding(.horizontal)
                        }
                        if hasNewMessages, let latest = visible.first {
                            Button("New messages", systemImage: "arrow.down") {
                                proxy.scrollTo(latest.id, anchor: .bottom)
                                hasNewMessages = false
                            }.buttonStyle(.bordered)
                        }
                        composer
                    }.background(.bar)
                }
        }
        .navigationTitle(closed ? "Account removed" : blocked ? "Blocked player" : handle ?? "Player · " + String(peer.suffix(6)))
        .navigationBarTitleDisplayMode(.inline)
        .nexusReadingColumn()
        .onAppear { presented = true }
        .onDisappear { presented = false }
        .interactiveDismissDisabled(sending || clearing)
        .toolbar {
            if writing {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { writing = false }.accessibilityIdentifier("conversation.keyboardDone")
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { writing = false; dismiss() }.disabled(sending || clearing)
                    .accessibilityIdentifier("conversation.close")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Contact options", systemImage: "ellipsis.circle") {
                    if !closed { Button(blocked ? "Unblock contact" : "Block contact") { confirmingBlock = true } }
                    Button("Clear for me", systemImage: "trash", role: .destructive) {
                        confirmingClear = true
                    }.disabled(visible.isEmpty)
                }.disabled(!loaded || busy)
                    .accessibilityIdentifier("conversation.options." + peer)
            }
        }
        .alert(blocked ? "Unblock this contact?" : "Block this contact?", isPresented: $confirmingBlock) {
            Button(blocked ? "Unblock" : "Block", role: .destructive) { Task { await block() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(blocked ? "Your usual privacy settings will apply." :
                "Stops messages, read receipts and shared profile access in both directions. Existing messages stay in your inbox.")
        }
        .alert("Clear this conversation for you?", isPresented: $confirmingClear) {
            Button("Clear for me", role: .destructive) { Task { await clearConversation() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This hides messages through the time you confirm on all your devices. It cannot be undone. The other person’s history and submitted reports stay intact.")
        }
        .studioSheet(item: $reporting) { message in
            ConnectedMessageReport(model: model, message: message)
        }
        .task(id: presented && phase == .active && reporting == nil && !confirmingClear && !confirmingBlock) {
            guard presented, phase == .active, reporting == nil, !confirmingClear, !confirmingBlock else { return }
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(6)) } catch { break }
            }
        }
        .refreshable { await load() }
    }

    private func messageList(_ messages: [ConnectedMessage]) -> some View {
        let latest = messages.first?.id
        let revision = readRevision
        return List {
            if !loaded && errorText == nil { ProgressView("Loading conversation") }
            if canLoadEarlier { Button("Load older messages") { Task { await load(more: true) } }.disabled(busy) }
            if let _ = errorText { Button("Refresh conversation") { Task { await load() } }.disabled(busy) }
            if loaded && messages.isEmpty {
                Text(cleared[peer] == nil ? "Start the conversation" : "You cleared this conversation. New messages will appear here.")
                    .foregroundStyle(NexusTheme.secondary)
            }
            ForEach(messages.reversed()) { message in
                let own = message.sender == service.viewer
                let acknowledge = !acknowledged.contains(message.id) && message.canAcknowledge(by: service.viewer, visible: visibleRows.contains(message.id),
                                                         foreground: foreground, blocked: blocked)
                VStack(alignment: own ? .trailing : .leading, spacing: 4) {
                    Text(SharedHighlight.preview(message.body)).textSelection(.enabled).padding(12)
                        .foregroundStyle(own ? NexusTheme.onAccent : NexusTheme.text)
                        .background(own ? NexusTheme.accent : NexusTheme.surface, in: RoundedRectangle(cornerRadius: 15))
                    if let clipID = SharedHighlight.id(in: message.body) {
                        NavigationLink("Open highlight") { SharedHighlightView(model: model, id: clipID) }
                    }
                    HStack(spacing: 8) {
                        if own {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("Sent \(message.sentAt.formatted(date: .abbreviated, time: .shortened))")
                                if let readAt = message.readReceiptTime(for: service.viewer) {
                                    Text("Read \(readAt.formatted(date: .abbreviated, time: .shortened))")
                                }
                            }
                            .accessibilityElement(children: .combine)
                        } else {
                            Text(message.sentAt, format: .dateTime.month().day().hour().minute())
                            Button("Report") { reporting = message }
                                .buttonStyle(.borderless).frame(minWidth: 44, minHeight: 44)
                                .accessibilityLabel("Report this message")
                        }
                    }.font(.caption).foregroundStyle(NexusTheme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: own ? .trailing : .leading)
                .id(message.id)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                .onScrollVisibilityChange(threshold: 0.2) { visible in
                    if visible {
                        visibleRows.insert(message.id)
                        if message.id == latest { visibleTail = message.id; hasNewMessages = false }
                    } else {
                        visibleRows.remove(message.id)
                        if visibleTail == message.id { visibleTail = nil }
                    }
                }
                .onDisappear {
                    visibleRows.remove(message.id)
                    if visibleTail == message.id { visibleTail = nil }
                }
                .task(id: acknowledge ? revision : nil) {
                    guard acknowledge, !Task.isCancelled else { return }
                    do {
                        try await Task.sleep(for: .milliseconds(280))
                        guard !Task.isCancelled, visibleRows.contains(message.id), foreground, !blocked,
                              revision == readRevision, message.peer(for: service.viewer) == peer else { return }
                        try await service.markRead(message)
                        if !Task.isCancelled && revision == readRevision { acknowledged.insert(message.id) }
                    }
                    catch is CancellationError { }
                    catch CaseServiceIssue.denied { } // A block keeps the receipt private.
                    catch IdentityIssue.signInAgain { model.endSession() }
                    catch { errorText = error.localizedDescription }
                }
            }
        }
    }

    @ViewBuilder private var composer: some View {
        if closed {
            Label("This account was removed", systemImage: "person.crop.circle.badge.minus").padding()
        } else if blocked {
            Label("You blocked this contact", systemImage: "hand.raised").padding()
        } else {
            if length > 1800 {
                Text("\(length) / 2,000").font(.caption.monospacedDigit())
                    .foregroundStyle(length > 2000 ? NexusTheme.danger : NexusTheme.secondary)
            }
            HStack(alignment: .bottom) {
                TextField("Message", text: messageText, axis: .vertical)
                    .lineLimit(1...(typeSize.isAccessibilitySize ? 2 : 5)).focused($writing)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(minHeight: 44).background(NexusTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                    .disabled(sending || clearing).privacySensitive().accessibilityIdentifier("conversation.draft")
                Button { Task { await send() } } label: {
                    Group {
                        if sending { ProgressView() }
                        else { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("conversation.send")
                .accessibilityLabel(sending ? "Sending" : sendIssue == nil ? "Send message" : "Retry message")
                .disabled(!loaded || busy || !(1...2000).contains(length))
            }.padding()
        }
    }

    private func load(more: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let isBlocked = try await service.isBlocked(peer)
            var refreshed = try await history.loading(more: more) { try await service.page(peer: peer, after: $0) }
            let cutoff = try await service.clearDate(for: peer)
            var receiptIssue: String?
            if !more && !isBlocked && foreground && cutoff == cleared[peer] {
                do {
                    refreshed = try await refreshed.checkingReceipts(viewer: service.viewer, peer: peer, visible: visibleRows) {
                        try await service.message(id: $0)
                    }
                } catch is CancellationError { return }
                catch IdentityIssue.signInAgain { throw IdentityIssue.signInAgain }
                catch {
                    // A deleted or unavailable older row must not prevent new messages arriving.
                    receiptIssue = "Couldn’t update earlier read receipts. Pull to refresh."
                }
            }
            try Task.checkCancellation()
            guard service.viewer == model.account.identity?.userID else { return }
            history = refreshed
            // An interrupted read retries only after a successful refresh and
            // another visibility check. Do not retry confirmed older receipts.
            acknowledged.formIntersection(refreshed.messages.lazy.filter { $0.readAt == nil }.map(\.id))
            readRevision = UUID()
            cleared[peer] = cutoff
            blocked = isBlocked
            loaded = true
            errorText = receiptIssue
        } catch is CancellationError { }
        catch IdentityIssue.signInAgain { model.endSession() }
        catch { errorText = error.localizedDescription }
    }

    private func send() async {
        guard !busy, loaded, !blocked, !closed,
              let message = model.drafts.value(for: service.viewer, peer: peer) else { return }
        busy = true
        sending = true
        defer { sending = false }
        sendIssue = nil
        do {
            try await service.send(id: message.id, to: peer, body: message.text)
            model.deliveredMessage(id: message.id, viewer: service.viewer, peer: peer)
            busy = false
            await load()
        } catch IdentityIssue.signInAgain { busy = false; model.endSession() }
        catch {
            busy = false
            sendIssue = (error as? CaseServiceIssue) == .denied
                ? "Messaging is unavailable for this contact." : error.localizedDescription
        }
    }

    private func clearConversation() async {
        guard !busy else { return }
        busy = true
        clearing = true
        defer { clearing = false }
        do {
            try await service.clearConversation(with: peer)
            model.conversationCleared(by: service.viewer)
            model.editMessage("", viewer: service.viewer, peer: peer)
            visibleRows.removeAll()
            acknowledged.removeAll()
            readRevision = UUID()
            // Do not show stale messages if the following read is interrupted.
            history = ConnectedMessageHistory()
            hasNewMessages = false
            visibleTail = nil
            loaded = false
            busy = false
            await load()
        } catch IdentityIssue.signInAgain { busy = false; model.endSession() }
        catch { busy = false; errorText = error.localizedDescription }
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
    @FocusState private var editing: Bool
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
                        .lineLimit(2...6).focused($editing).accessibilityIdentifier("message.report.reason")
                        .disabled(sending)
                    Text("\(reason.unicodeScalars.count) / 300").font(.caption.monospacedDigit())
                        .foregroundStyle(reason.unicodeScalars.count > 300 ? NexusTheme.danger : NexusTheme.secondary)
                    if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
                    Button("Submit report") {
                        guard !sending else { return }
                        editing = false
                        sending = true
                        Task {
                            do {
                                try await model.cases.submitReport(id: reportID, subject: "dm-" + message.id,
                                    reason: reason, evidence: message.body, reportedUID: message.sender)
                                submitted = true
                                sending = false
                            } catch { sending = false; errorText = error.localizedDescription }
                        }
                    }.buttonStyle(StudioAction()).accessibilityIdentifier("message.report.send")
                    .disabled(sending || !(1...300).contains(reason.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count))
                }
            }
            .nexusReadingColumn(maximum: 620).scrollDismissesKeyboard(.interactively)
            .navigationTitle("Report message").navigationBarTitleDisplayMode(.inline)
            .modifier(StudioEditorExit(id: "message.report", label: submitted ? "Done" : "Cancel",
                                       dirty: !submitted && !reason.isEmpty, busy: sending, keyboard: editing) { editing = false })
        }
    }
}

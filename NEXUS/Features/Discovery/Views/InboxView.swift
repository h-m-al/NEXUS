import Combine
import Foundation
import SwiftUI

@MainActor
struct InboxView: View {
    let personaID: String
    var initialPeer: String? = nil
    var acceptsMessages: (String) throws -> Bool = { _ in true }
    var onReport: ((NexusReportRequest) throws -> Void)? = nil
    var mailbox: (any MailboxService)? = nil
    @State private var query = ""
    @State private var thread: MailThread?
    @State private var failure: String?
    @State private var openThread = false
    @State private var handledInitialPeer = false

    private var service: any MailboxService {
        mailbox ?? LocalMailboxService(personaID: personaID, acceptsMessages: acceptsMessages)
    }

    var body: some View {
        List {
            if let failure {
                ContentUnavailableView {
                    Label("Inbox unavailable", systemImage: "tray")
                } description: { Text(failure) } actions: {
                    Button("Try again", action: refresh)
                }
            } else if let thread {
                if thread.matchesSearch(query) {
                    Section {
                        Button {
                            openThread = true
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: thread.peer == .coach ? "whistle" : "gamecontroller")
                                    .foregroundStyle(NexusTheme.accent)
                                    .padding(12).background(NexusTheme.raised, in: Circle())
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(thread.peer.title).font(.headline)
                                    Text(thread.messages.last?.text ?? "Start a conversation")
                                        .font(.subheadline).foregroundStyle(NexusTheme.secondary).lineLimit(2)
                                }
                                Spacer()
                                if thread.unreadCount > 0 { NexusBadge("\(thread.unreadCount) new") }
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(NexusTheme.surface)
                    } footer: {
                        Text("This device shares messages between its Player and Coach demo roles. Switch roles to read and reply.")
                    }
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                ProgressView("Loading inbox")
            }
        }
        .navigationTitle("Messages")
        .scrollContentBackground(.hidden)
        .background(NexusTheme.background)
        .searchable(text: $query, prompt: "Search people or messages")
        .navigationDestination(isPresented: $openThread) {
            MailConversationView(service: service, onReport: onReport)
        }
        .onAppear {
            refresh()
            if !handledInitialPeer {
                handledInitialPeer = true
                if let initialPeer, initialPeer == thread?.peer.rawValue { openThread = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: service.changeNotification)) { _ in refresh() }
    }

    private func refresh() {
        do { thread = try service.thread(); failure = nil }
        catch { thread = nil; failure = error.localizedDescription }
    }
}

@MainActor
private struct MailConversationView: View {
    let service: any MailboxService
    let onReport: ((NexusReportRequest) throws -> Void)?
    @Environment(\.scenePhase) private var scenePhase
    @State private var thread: MailThread?
    @State private var draft = ""
    @State private var loadFailure: String?
    @State private var errorText: String?
    @State private var report: LocalMessage?
    @State private var confirmBlock = false
    @State private var visible = false

    var body: some View {
        VStack(spacing: 0) {
            if let thread {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if thread.messages.isEmpty {
                                ContentUnavailableView("Start the conversation", systemImage: "bubble.left.and.bubble.right",
                                                       description: Text("Send a message to the \(thread.peer.title) persona on this device."))
                            }
                            ForEach(thread.messages) { message in
                                bubble(message)
                                    .id(message.id)
                            }
                        }
                        .padding()
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: thread.messages.last?.id) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
                Divider()
                if thread.sendingAvailable {
                    let draftLength = draft.trimmingCharacters(in: .whitespacesAndNewlines).count
                    if draftLength > 2000 {
                        Label("Over limit by \(draftLength - 2000) (max 2,000)", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal).padding(.top, 8)
                    } else if draftLength >= 1800 {
                        Text("\(2000 - draftLength) characters remaining")
                            .font(.footnote).foregroundStyle(NexusTheme.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal).padding(.top, 8)
                    }
                    HStack(alignment: .bottom) {
                        TextField("Message \(thread.peer.title)", text: $draft, axis: .vertical)
                            .lineLimit(1...5).padding(9).background(NexusTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        Button("Send", systemImage: "arrow.up.circle.fill") {
                            do { try service.send(draft); draft = ""; refresh() }
                            catch { errorText = error.localizedDescription; refresh() }
                        }
                        .labelStyle(.iconOnly).font(.title).frame(minWidth: 44, minHeight: 44)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .disabled(draftLength > 2000)
                    }
                    .padding()
                } else {
                    Label(thread.blockedByViewer ? "You blocked this contact" : "Messaging unavailable",
                          systemImage: "hand.raised").font(.callout).padding()
                }
            } else if let loadFailure {
                ContentUnavailableView {
                    Label("Conversation unavailable", systemImage: "exclamationmark.bubble")
                } description: {
                    Text(loadFailure)
                } actions: {
                    Button("Retry conversation", action: refresh)
                }
            } else {
                ProgressView("Loading messages")
            }
        }
        .navigationTitle(thread?.peer.title ?? "Conversation")
        .navigationBarTitleDisplayMode(.inline)
        .background(NexusTheme.background)
        .toolbar {
            if let thread {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Contact options", systemImage: "ellipsis.circle") {
                        Button(thread.blockedByViewer ? "Unblock contact" : "Block contact") { confirmBlock = true }
                    }
                }
            }
        }
        .confirmationDialog(thread?.blockedByViewer == true ? "Unblock this contact?" : "Block this contact?",
                            isPresented: $confirmBlock, titleVisibility: .visible) {
            Button(thread?.blockedByViewer == true ? "Unblock" : "Block", role: .destructive) {
                guard let thread else { return }
                do { try service.setBlocked(!thread.blockedByViewer); refresh() }
                catch { errorText = error.localizedDescription; refresh() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Blocking stops messages in both directions on this device. Earlier messages remain in the conversation.") }
        .sheet(item: $report) { item in
            if let onReport {
                SocialReportSheet(subject: "Message from \(item.sender.title)",
                                  evidence: item.reportExcerpt, submit: { reason in
                    try onReport(item.reportRequest(reason: reason))
                })
            }
        }
        .alert("Message action failed", isPresented: Binding(get: { errorText != nil },
                                                            set: { if !$0 { errorText = nil } })) {
            Button("OK") {}
        } message: { Text(errorText ?? "") }
        .onAppear { visible = true; refresh() }
        .onDisappear { visible = false }
        .onChange(of: report?.id) { _, id in if id == nil { refresh() } }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: service.changeNotification)) { _ in refresh() }
    }

    private func refresh() {
        do {
            thread = try service.thread()
            if visible && report == nil && scenePhase == .active && (thread?.unreadCount ?? 0) > 0 {
                try service.markReceivedMessagesRead()
                thread = try service.thread()
            }
            loadFailure = nil
        } catch {
            thread = nil
            loadFailure = error.localizedDescription
        }
    }

    private func bubble(_ message: LocalMessage) -> some View {
        let own = message.sender.rawValue == service.personaID
        return VStack(alignment: own ? .trailing : .leading, spacing: 4) {
            Text(message.text)
                .textSelection(.enabled)
                .padding(12).foregroundStyle(own ? NexusTheme.onAccent : NexusTheme.text)
                .background(own ? NexusTheme.accent : NexusTheme.surface, in: RoundedRectangle(cornerRadius: 15))
            HStack(spacing: 8) {
                Text(message.sentAt, format: .dateTime.month().day().hour().minute())
                if let receipt = message.receiptLabel(for: service.personaID) {
                    if let readAt = message.readAt {
                        Text("\(receipt) · \(readAt.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text(receipt)
                    }
                }
                if !own, onReport != nil {
                    Button("Report", systemImage: "flag") { report = message }
                        .accessibilityLabel("Report this message")
                }
            }
            .font(.caption).foregroundStyle(NexusTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: own ? .trailing : .leading)
    }
}

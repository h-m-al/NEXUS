import Foundation
import SwiftUI

@MainActor
struct InvitePlayerButton: View {
    let model: FirebaseWorkspaceModel
    let peer: String
    @State private var notice: String?
    @State private var sent = false
    @State private var busy = false

    var body: some View {
        if let owner = model.account.identity?.userID, owner != peer {
            Button(sent ? "Invite sent" : "Invite as friend", systemImage: sent ? "checkmark" : "person.badge.plus") {
                guard !busy else { return }
                busy = true
                notice = nil
                Task { @MainActor in
                    defer { busy = false }
                    do {
                        try await FirebaseDirectMessages(account: model.account, viewer: owner).invite(peer)
                        sent = true
                    } catch is CancellationError { }
                    catch { notice = error.localizedDescription }
                }
            }
            .disabled(busy || sent)
            if busy { ProgressView("Sending invitation") }
            if let notice { Text(notice).font(.callout).foregroundStyle(NexusTheme.danger) }
        }
    }
}

@MainActor
struct FriendsAndPrivacyView: View {
    let model: FirebaseWorkspaceModel
    let viewer: String
    @State private var invitations: [FriendInvitation] = []
    @State private var blocked: [String] = []
    @State private var policy: FriendPrivacy?
    @State private var pendingRemoval: FriendInvitation?
    @State private var unblock: String?
    @State private var target = ""
    @State private var problem: String?
    @State private var notice: String?
    @State private var busy = false
    @State private var refreshID = UUID()
    @State private var contactSyncFailed = false
    @State private var names: [String: String] = [:]
    @Environment(\.scenePhase) private var phase

    private var service: FirebaseDirectMessages { .init(account: model.account, viewer: viewer) }
    private var incoming: [FriendInvitation] {
        invitations.filter { !$0.accepted && $0.recipient == viewer && !blocked.contains($0.sender) }
    }
    private var outgoing: [FriendInvitation] { invitations.filter { !$0.accepted && $0.sender == viewer } }
    private var friends: [FriendInvitation] { invitations.filter(\.accepted) }

    var body: some View {
        Form {
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
                    Button("Try again") { Task { await refresh() } }
                }
            } else if let notice {
                Label(notice, systemImage: "checkmark.circle").foregroundStyle(NexusTheme.accent)
            }
            if busy { ProgressView("Updating contacts") }
            if contactSyncFailed && problem == nil {
                Label("Contacts may be out of date. Refresh to check invitations.", systemImage: "wifi.exclamationmark")
                    .font(.footnote).foregroundStyle(NexusTheme.gold)
            }
            if let policy {
                Section {
                    StudioHeading(symbol: "person.2.fill", eyebrow: "Your circle",
                        title: incoming.isEmpty ? "No pending invitations" : incoming.count == 1 ? "1 invitation received" : "\(incoming.count) invitations received",
                        detail: "\(friends.count) \(friends.count == 1 ? "friend" : "friends") · \(outgoing.count) sent · \(blocked.count) blocked")
                }.listRowBackground(NexusTheme.surface)
                requests
                contacts
                audiences(policy)
                restrictions
            } else if !busy && problem == nil {
                ProgressView("Loading your privacy choices")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy)
        .nexusReadingColumn()
        .navigationTitle("Friends and privacy")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }.disabled(busy)
            }
        }
        .refreshable { await refresh() }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            await refresh()
            await followInvitations()
        }
        .alert("Remove friend?", isPresented: Binding(get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }), presenting: pendingRemoval) { item in
            Button("Remove friend", role: .destructive) { respond(item, accept: false) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Friends-only access will end for both of you. Existing messages stay in your inboxes.") }
    }

    private func audiences(_ confirmed: FriendPrivacy) -> some View {
        Section {
            Toggle("Messages from friends only", isOn: setting(\.messages, confirmed))
            Toggle("Share profile with friends only", isOn: setting(\.profile, confirmed))
        } header: { Text("Who can reach you") } footer: {
            Text("These limits apply when incoming messages and profile sharing are on. Turning either feature off keeps it off for everyone.")
        }
    }

    @ViewBuilder private var requests: some View {
        Section {
            TextField("Player account ID", text: $target)
                .autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityIdentifier("invite.account")
            Button("Send invitation", systemImage: "person.badge.plus") {
                let peer = target.trimmingCharacters(in: .whitespacesAndNewlines)
                update("Invitation sent.") {
                    try await service.invite(peer)
                    target = ""
                }
            }
            .accessibilityIdentifier("invite.send")
            .disabled(!FirebaseDirectMessages.canAddress(target.trimmingCharacters(in: .whitespacesAndNewlines), from: viewer))
        } header: { Text("Invite a player") } footer: {
            Text("You can also invite someone from their shared gamer profile. They choose whether to accept.")
        }
        if !incoming.isEmpty {
            Section("Received") {
                ForEach(incoming) { item in
                    person(item.sender)
                    StudioPair {
                        Button("Accept") { respond(item, accept: true) }.buttonStyle(.borderedProminent)
                            .foregroundStyle(NexusTheme.onAccent)
                            .accessibilityIdentifier("invite.accept." + item.id)
                    } second: {
                        Button("Decline") { respond(item, accept: false) }.buttonStyle(.bordered)
                            .accessibilityIdentifier("invite.decline." + item.id)
                    }.controlSize(.large)
                }
            }
        }
        if !outgoing.isEmpty {
            Section("Waiting for a response") {
                ForEach(outgoing) { item in
                    person(item.recipient)
                    Button("Cancel invitation") { respond(item, accept: false) }
                }
            }
        }
    }

    private var contacts: some View {
        Section("Friends · \(friends.count)") {
            if friends.isEmpty {
                Label("Accepted invitations appear here.", systemImage: "person.2")
                    .font(.callout).foregroundStyle(NexusTheme.secondary)
            }
            ForEach(friends) { item in
                let peer = item.peer(for: viewer)
                Group {
                    person(peer)
                    if !blocked.contains(peer) {
                        NavigationLink("Open conversation") {
                            FirebaseConversationView(service: service, peer: peer, model: model, handle: names[peer])
                        }
                    }
                    Button("Remove friend", role: .destructive) { pendingRemoval = item }.buttonStyle(.borderless)
                }

            }
        }
    }

    private var restrictions: some View {
        Section {
            if blocked.isEmpty { Text("No blocked players").foregroundStyle(NexusTheme.secondary) }
            ForEach(blocked, id: \.self) { peer in
                person(peer)
                Button("Unblock player") { unblock = peer }
            }
        } header: { Text("Blocked players") } footer: {
            Text("A block stops new messages, read receipts and shared profile access in both directions. It does not remove a friendship.")
        }
        .alert("Unblock this player?", isPresented: Binding(get: { unblock != nil },
             set: { if !$0 { unblock = nil } }), presenting: unblock) { peer in
            Button("Unblock") { update("Block removed.") { try await service.setBlocked(false, peer: peer) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Your normal message and profile privacy settings will apply.") }
    }

    private func person(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(blocked.contains(id) ? "Blocked player" : (names[id] ?? "Player"), systemImage: "person.crop.circle")
                .font(.headline)
            Text("Account · " + String(id.suffix(6))).font(.footnote.monospaced()).foregroundStyle(NexusTheme.secondary)
            DisclosureGroup("Full account ID") { Text(id).font(.caption.monospaced()).textSelection(.enabled).privacySensitive() }
        }
        .task(id: refreshID) {
            guard !blocked.contains(id) else { return }
            let saved = try? await FirebaseGamerCards(account: model.account).displayHandle(id)
            if !Task.isCancelled && !blocked.contains(id) && model.account.identity?.userID == viewer {
                names[id] = saved.map { "@" + $0 }
            }
        }
    }

    private func setting(_ path: WritableKeyPath<FriendPrivacy, Bool>, _ saved: FriendPrivacy) -> Binding<Bool> {
        Binding(get: { saved[keyPath: path] }, set: { enabled in
            var value = saved
            value[keyPath: path] = enabled
            update("Privacy saved.") { try await service.savePrivacy(value) }
        })
    }

    private func respond(_ item: FriendInvitation, accept: Bool) {
        update(accept ? "Invitation accepted." : (item.accepted ? "Friend removed." : "Invitation closed.")) {
            try await service.respond(to: item, accept: accept)
        }
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        do { try await load(); problem = nil }
        catch is CancellationError { }
        catch IdentityIssue.signInAgain { model.endSession() }
        catch {
            policy = nil
            names = [:]
            problem = error.localizedDescription
        }
    }

    private func followInvitations() async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(contactSyncFailed ? 30 : 10)) } catch { return }
            guard phase == .active, model.account.identity?.userID == viewer else { return }
            guard !busy, policy != nil, pendingRemoval == nil, unblock == nil else { continue }
            let revision = refreshID
            do { try await load(watching: revision) }
            catch is CancellationError { return }
            catch {
                if !Task.isCancelled && revision == refreshID && !busy { contactSyncFailed = true }
            }
        }
    }

    private func load(watching revision: UUID? = nil) async throws {
        let restrictions = try await service.blockedPlayers()
        let saved = try await service.friendPrivacy()
        let received = try await service.invitations()
        try Task.checkCancellation()
        guard model.account.identity?.userID == viewer else { throw CancellationError() }
        if let revision {
            guard revision == refreshID, phase == .active, !busy, policy != nil,
                  pendingRemoval == nil, unblock == nil else { return }
            contactSyncFailed = false
            guard invitations != received || blocked != restrictions || policy != saved else { return }
            notice = nil
        } else { contactSyncFailed = false }
        names = [:]
        refreshID = UUID()
        blocked = restrictions
        policy = saved
        invitations = received
    }

    private func update(_ result: String, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        notice = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                try await action()
                do { try await load(); notice = result }
                catch IdentityIssue.signInAgain { model.endSession() }
                catch {
                    policy = nil
                    names = [:]
                    problem = result + " Refresh to see the latest state."
                }
            } catch is CancellationError { }
            catch IdentityIssue.signInAgain { model.endSession() }
            catch CaseServiceIssue.conflict {
                policy = nil
                names = [:]
                problem = "This changed on another device. Refresh before trying again."
            }
            catch { problem = error.localizedDescription }
        }
    }
}

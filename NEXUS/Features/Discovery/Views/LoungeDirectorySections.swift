import Foundation
import SwiftUI

/// A reusable code is a way to find a public room, never an access token.
/// Only retain rooms this account created on this device. Resolve them against
/// the server before showing the host controls.
@MainActor
struct LoungeDirectorySections: View {
    let account: FirebaseIdentityService
    @Binding var code: String
    let open: (String) -> Void
    @State private var creating = false
    @State private var recent = [String]()
    @State private var resolved: [String: ManagedLounge] = [:]
    @Environment(\.scenePhase) private var phase

    private var key: String? {
        guard let uid = account.identity?.userID else { return nil }
        return "nexus.rooms." + account.configuration.projectID + "." + uid
    }

    var body: some View {
        Section {
            Button { open("commons") } label: {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Practice commons").font(.headline)
                        Text("Public lounge · Preview before joining")
                            .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                } icon: {
                    Image(systemName: "waveform").font(.title2)
                        .frame(width: 48, height: 48)
                        .background(NexusTheme.accent.opacity(0.12), in: Circle())
                }
            }
            .accessibilityIdentifier("lounge.commons")
            Button("Create a room", systemImage: "plus.circle") { creating = true }
                .frame(minHeight: 44)
                .accessibilityIdentifier("lounge.create")
                .studioSheet(isPresented: $creating) {
                    NavigationStack {
                        NewLoungeForm(account: account) { room in
                            guard room.ownerUID == account.identity?.userID, let key else { return }
                            remember([room.id] + Self.saved(key))
                            creating = false
                            open(room.id)
                        }
                    }
                }
        } header: { Text("Voice lounges") } footer: {
            Text("See who’s here, then choose a partner. Voice starts only after both members join the call.")
        }

        Section {
            TextField("Room ID", text: $code)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { openCode() }
                .accessibilityIdentifier("lounge.code")
            Button("Preview lounge") { openCode() }
                .buttonStyle(StudioAction())
                .disabled(ManagedLounge.normalize(code).isEmpty)
                .accessibilityIdentifier("lounge.preview")
        } header: { Text("Join by code") } footer: {
            Text("Paste a room code or enter a public room ID. Squad lounges require a confirmed seat.")
        }
        .task(id: phase == .active ? key : nil) {
            guard phase == .active else { resolved = [:]; return }
            await refreshRecent()
        }
        if !recent.isEmpty {
            Section("Your recent rooms on this device") {
                ForEach(recent, id: \.self) { room in
                    Button { open(room) } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                if let info = resolved[room] {
                                    Text(info.title).font(.headline).foregroundStyle(NexusTheme.text)
                                }
                                Text(room).font(.callout.monospaced())
                                    .foregroundStyle(NexusTheme.secondary).lineLimit(nil)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        } icon: {
                            Image(systemName: resolved[room]?.state == .locked ? "lock.fill" : "clock.arrow.circlepath")
                        }
                    }
                    .swipeActions {
                        Button("Forget", role: .destructive) {
                            resolved[room] = nil
                            remember(recent.filter { $0 != room })
                        }
                    }
                }
            }
        }
    }

    /// Refresh titles only for this signed-in host. A lost connection must not
    /// erase a usable code. A confirmed end or different owner removes it.
    private func refreshRecent() async {
        guard let key, let uid = account.identity?.userID else { return }
        recent = Self.saved(key)
        resolved = [:]
        let directory = FirebaseRoomDirectory(account: account)
        for id in recent {
            guard !Task.isCancelled, self.key == key else { return }
            do {
                let room = try await directory.resolve(id)
                guard !Task.isCancelled, self.key == key else { return }
                guard recent.contains(id) else { continue }
                if room.ownerUID == uid, room.state != .closed { resolved[id] = room }
                else { remember(recent.filter { $0 != id }) }
            } catch is CancellationError { return }
            catch IdentityIssue.signInAgain { return }
            catch { continue }
        }
    }

    private static func saved(_ key: String) -> [String] {
        let codes = UserDefaults.standard.stringArray(forKey: key) ?? []
        return ManagedLounge.recentCodes(codes)
    }

    private func remember(_ codes: [String]) {
        guard let key else { return }
        recent = ManagedLounge.recentCodes(codes)
        UserDefaults.standard.set(recent, forKey: key)
    }

    private func openCode() {
        let id = ManagedLounge.normalize(code)
        if !id.isEmpty { open(id) }
    }
}

@MainActor
private struct NewLoungeForm: View {
    let account: FirebaseIdentityService
    let open: (ManagedLounge) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var proposal: ManagedLounge?
    @State private var creating = false
    @State private var problem: String?
    @FocusState private var typing: Bool

    private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section {
                StudioHeading(symbol: "waveform", eyebrow: "Two-person voice", title: "Host a lounge",
                    detail: "Share a code, choose a partner and start muted.")
                TextField("Room name", text: $title)
                    .focused($typing).submitLabel(.done).onSubmit { typing = false }
                    .accessibilityIdentifier("lounge.name")
                Text(name.utf16.count > 48 ? "The name is too long. Shorten it to continue." : "Choose a short name without personal details.")
                    .font(.footnote).foregroundStyle(name.utf16.count > 48 ? NexusTheme.danger : NexusTheme.secondary)
            } header: { Text("Public room") } footer: {
                Text("Use 3–48 characters. Signed-in players with the code can enter until you lock the room.")
            }
            Section {
                Label("Lock the room to pause new joins.", systemImage: "lock")
                Label("Remove a member or end the room.", systemImage: "person.2")
            } header: { Text("As host") }
            Section {
                if let problem { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger) }
                if creating { ProgressView("Creating room") }
                Button(problem == nil ? "Create room" : "Try again") { create() }
                    .buttonStyle(StudioAction())
                    .disabled(!ManagedLounge.validTitle(name) || creating)
                    .accessibilityIdentifier("lounge.create.confirm")
            }
        }
        .nexusReadingColumn(maximum: 600)
        .navigationTitle("New lounge")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .interactiveDismissDisabled(creating)
        .disabled(creating)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(creating) }
        }
    }

    private func create() {
        guard !creating, let owner = account.identity?.userID else { return }
        typing = false
        creating = true
        problem = nil
        Task { @MainActor in
            defer { creating = false }
            do {
                let room: ManagedLounge
                if let proposal, proposal.title == name, proposal.ownerUID == owner { room = proposal }
                else { room = try ManagedLounge.draft(title: name, owner: owner) }
                proposal = room
                let saved = try await FirebaseRoomDirectory(account: account).create(room)
                guard account.identity?.userID == owner else { return }
                open(saved)
            } catch is CancellationError { }
            catch { problem = error.localizedDescription }
        }
    }
}

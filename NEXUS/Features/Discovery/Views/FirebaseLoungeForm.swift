import Foundation
import AVFAudio
import Combine
import SwiftUI

@MainActor
struct FirebaseLoungeForm: View {
    private struct Subscription: Equatable {
        let room: String
        let revision = UUID()
    }

    private struct HandleRequest: Equatable {
        let subscription: Subscription?
        let seat: Int?
    }

    private typealias Partner = StudioCall.Member
    @Environment(StudioCall.self) private var call
    private var partner: Partner? {
        guard let current = call.connection, current.person.room == subscription?.room else { return nil }
        return current.person
    }

    private func endHere() {
        if partner != nil { call.stop() }
    }

    let model: FirebaseWorkspaceModel
    let onReport: (LoungeReportTarget) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Binding var selectedRoom: String
    @State private var room = ""
    @State private var managed: ManagedLounge?
    @State private var removing: Partner?
    @State private var closing: ManagedLounge?
    @State private var confirmSwitch = false
    @State private var priorRoom: String?
    @State private var subscription: Subscription?
    @State private var status = LoungeSubscriptionState.connecting
    @State private var failure: String?
    @State private var labels: [String: Int] = [:]
    @State private var nextLabel = 1
    @State private var memberLimit = 20
    @State private var detailsDelayed = false
    @State private var handles: [String: String] = [:]
    @State private var squadTitle: String?
    @State private var membershipFeedback = 0
    @State private var suspensionEnd: Date?
    @State private var roomNotice: String?
    @State private var leaveRequest: Subscription?

    init(model: FirebaseWorkspaceModel, selectedRoom: Binding<String>, onReport: @escaping (LoungeReportTarget) -> Void) {
        self.model = model
        self.onReport = onReport
        _selectedRoom = selectedRoom
        let initialRoom = selectedRoom.wrappedValue
        _room = State(initialValue: initialRoom)
        _subscription = State(initialValue: initialRoom.isEmpty ? nil : Subscription(room: initialRoom))
    }

    private var active: Subscription? { scenePhase == .active ? subscription : nil }

    private var displayedMembers: [String] {
        Array(labels.keys.sorted { labels[$0, default: 0] < labels[$1, default: 0] }.prefix(memberLimit))
    }

    var body: some View {
        if let watching = subscription {
            roomSummary(watching)
                .modifier(WorkspaceDetailBack(
                    title: "Back to lounges", identifier: "lounge.navigationBack",
                    visible: canReturnFromPreview, enabled: !model.busy,
                    action: {
                        guard subscription == watching, canReturnFromPreview else { return }
                        clear()
                        room = ""
                    }
                ))
            if let managed, managed.ownerUID == model.account.identity?.userID, failure == nil {
                hostControls(managed)
            }
            observedMembership(watching)
        } else {
            LoungeDirectorySections(account: model.account, code: $room, open: preview)
        }
    }

    // Once seated, use the existing explicit switch/leave confirmation.
    private var canReturnFromPreview: Bool {
        guard case .live(let roster) = status else { return false }
        return !roster.joined && partner == nil && failure == nil && !confirmSwitch && priorRoom == nil
    }

    private func roomSummary(_ watching: Subscription) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                StudioRoomHeading(name: roomTitle(watching.room),
                                  details: "Two-person voice · Select each other on the same Wi-Fi.",
                                  bay: watching.room == "voice-rl-doubles", local: false, identifier: "lounge.title")
                if let managed {
                    Label(managed.state == .locked ? "Locked to new members" : "Open by code",
                          systemImage: managed.state == .locked ? "lock.fill" : "person.2")
                        .font(.subheadline.weight(.medium)).foregroundStyle(NexusTheme.secondary)
                    Text(managed.id).font(.callout.monospaced()).textSelection(.enabled)
                    ShareLink(item: managed.id) { Label("Share room code", systemImage: "square.and.arrow.up") }
                        .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 6)
            if failure != nil {
                Button("Reconnect") { preview(watching.room) }
            }
            Button("Change lounge") {
                if case .live(let roster) = status, roster.joined { confirmSwitch = true }
                else { clear(); room = "" }
            }
            .confirmationDialog("Switch lounges?", isPresented: $confirmSwitch, titleVisibility: .visible) {
                Button("Leave and choose another lounge", role: .destructive) {
                    changeMembership(false, watching: watching, returnToList: true)
                }
                Button("Stay in lounge", role: .cancel) { }
            } message: { Text("Leaving ends voice and frees this room’s place. Your squad seat stays yours.") }
        }
    }

    // Scope stream ownership, alerts and the voice sheet to one section. Adding
    // host controls must not add a second stream or duplicate presentation.
    private func observedMembership(_ current: Subscription) -> some View {
        membership(current)
        .alert("Remove this member?", isPresented: Binding(get: { removing != nil },
               set: { if !$0 { removing = nil } }), presenting: removing) { member in
            Button("Remove from room", role: .destructive) { remove(member) }
            Button("Cancel", role: .cancel) {}
        } message: { member in
            Text("\(member.label) will lose room and voice access. They can join again if the room is open.")
        }
        .sensoryFeedback(.success, trigger: membershipFeedback)
        .task(id: subscription) {
            squadTitle = nil
            guard let room = subscription?.room, let id = FirebaseSquadCatalog.squad(forRoom: room) else { return }
            if FirebaseSquadCatalog.isCustom(id) {
                let details = try? await FirebaseSquadDirectory(account: model.account).listing(id)
                if !Task.isCancelled { squadTitle = details?.title }
            } else {
                squadTitle = LobbyMatch.catalog(using: SquadPreferences().matching).first { $0.lobby.id == id }?.lobby.title
            }
        }
        .onChange(of: scenePhase) { _, next in
            if next != .active { handles.removeAll() }
        }
        .alert("Leave this lounge?", isPresented: Binding(
            get: { leaveRequest != nil }, set: { if !$0 { leaveRequest = nil } }),
            presenting: leaveRequest) { watching in
                Button("Leave lounge", role: .destructive) { changeMembership(false, watching: watching) }
                Button("Stay in lounge", role: .cancel) {}
            } message: { _ in Text("If you joined through a squad, you’ll keep your seat.") }
        .confirmationDialog("Move to this lounge?", isPresented: Binding(
            get: { priorRoom != nil }, set: { if !$0 { priorRoom = nil } }),
            titleVisibility: .visible, presenting: priorRoom) { previous in
                Button("Leave previous lounge and join muted") {
                    changeMembership(true, watching: current, leaving: previous)
                }
                Button("Stay in previous lounge", role: .cancel) {}
            } message: { _ in
                Text("This ends the previous voice connection and frees its room seat first. Your squad seat stays yours.")
            }
        .onChange(of: call.suspensionEnd) { _, end in
            if end != nil { suspensionEnd = end }
        }
        .task(id: active) {
            guard let watching = active, ManagedLounge.recognizes(watching.room) else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(8))
                    guard failure == nil, !model.busy else { continue }
                    try await checkManaged(watching)
                } catch is CancellationError { return }
                catch {
                    guard active == watching, !Task.isCancelled else { return }
                    if managed == nil { failure = error.localizedDescription; endHere(); return }
                    // Permissions are checked again on every database write.
                    detailsDelayed = true
                }
            }
        }
        .task(id: active) {
            guard let watching = active, let squad = FirebaseSquadCatalog.squad(forRoom: watching.room),
                  !model.account.configuration.isEmulator else { return }
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    guard case .live = status, failure == nil else { continue }
                    _ = try await model.account.maintainLease(squad)
                }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, active == watching else { return }
                endHere()
                failure = "Private room access could not be renewed. Check your squad seat and reconnect."
            }
        }
        .task(id: active) {
            guard let watching = active else { return }
            do {
                try await checkManaged(watching)
                try await FirebaseLoungeService(account: model.account).observe(room: watching.room) { change in
                    guard active == watching else { return }
                    if case .live(let before) = status, before.joined,
                       case .live(let after) = change, !after.joined {
                        roomNotice = "You’re no longer in this lounge."
                    }
                    status = change
                    if case .live(let roster) = change {
                        FirebaseLoungeService(account: model.account).observeSeat(
                            roster.joined, room: watching.room, owner: roster.currentUser)
                        updateLabels(roster)
                        if let partner, !roster.joined || !roster.members.contains(partner.id) {
                            roomNotice = roster.joined ? "\(partner.label) left the room. You’re still a member." : "You’re no longer in this lounge."
                            endHere()
                        }
                    } else if change == .reconnecting, partner != nil {
                        endHere()
                        roomNotice = "Voice stopped when the connection dropped. Choose a member to reconnect."
                    }
                }
            } catch is CancellationError {
                if model.account.identity == nil { model.endSession() }
            } catch IdentityIssue.signInAgain {
                if active == watching { model.endSession() }
            } catch {
                guard active == watching, !Task.isCancelled else { return }
                endHere()
                failure = error.localizedDescription
            }
        }
    }

    @ViewBuilder private func membership(_ watching: Subscription) -> some View {
        Section {
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
            } else {
                switch status {
                case .connecting: ProgressView("Connecting to room")
                case .reconnecting: ProgressView("Connection interrupted. Reconnecting…")
                case .live(let roster):
                    LabeledContent("Members", value: "\(roster.members.count)")
                    if roster.members.isEmpty {
                        Text("This room has no members yet.").foregroundStyle(NexusTheme.secondary)
                    } else {
                        if roster.joined {
                            let current = partner != nil ? call.state : .stopped
                            Label(current == .stopped ? "You · Mic off" : "You · " + current.rawValue,
                                  systemImage: current.symbol)
                                .font(.headline).foregroundStyle(NexusTheme.accent)
                                .accessibilityIdentifier("lounge.personalState")
                            if labels.isEmpty { Text("Waiting for another member to join.").foregroundStyle(NexusTheme.secondary) }
                        }
                        ForEach(displayedMembers, id: \.self) { uid in
                            memberRow(uid: uid, watching: watching, joined: roster.joined)
                                .task(id: HandleRequest(subscription: active, seat: labels[uid])) {
                                    await loadHandle(uid, watching: watching)
                                }
                                .onDisappear { handles[uid] = nil }
                        }
                        if labels.count > memberLimit {
                            Button("Show more members") { memberLimit += 20 }
                        }
                    }
                    if let end = suspensionEnd, end > .now {
                        TimelineView(.explicit([Date.now, end])) { tick in
                            if tick.date < end {
                                Label(LoungeSuspension(endsAt: end).localizedDescription, systemImage: "clock")
                                    .foregroundStyle(NexusTheme.danger)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("lounge.restricted")
                                NavigationLink("Check account notices") {
                                    Form { FirebaseWarningsForm(model: model) }
                                        .nexusReadingColumn().navigationTitle("Account notices")
                                }
                                .accessibilityIdentifier("lounge.notices")
                            }
                        }
                    }
                    if let roomNotice {
                        Text(roomNotice).font(.callout).foregroundStyle(NexusTheme.secondary)
                    }
                    if detailsDelayed {
                        NexusFeedback(message: "Room details could not refresh. Trying again shortly.", problem: true)
                    }
                    let lockedOut = !roster.joined && managed?.canEnter(roster.currentUser) == false
                    if lockedOut { Text("The host has locked this room. Wait for it to reopen.").font(.callout) }
                    Button(roster.joined ? "Leave lounge" : "Join lounge", role: roster.joined ? .destructive : nil) {
                        if roster.joined { leaveRequest = watching }
                        else {
                            let previous = call.connection?.person.room ??
                                FirebaseLoungeService(account: model.account).rememberedRoom()
                            if let previous, previous != watching.room { priorRoom = previous }
                            else { changeMembership(true, watching: watching) }
                        }
                    }
                        .disabled(lockedOut)
                        .buttonStyle(StudioAction())
                        .accessibilityIdentifier(roster.joined ? "lounge.leave" : "lounge.join")
                        .foregroundStyle(NexusTheme.onAccent)
                }
            }
        } footer: {
            Text("A room member may be outside voice. Join muted or listen only. Close voice to stop audio, or leave the lounge to end room membership.")
        }
    }

    private var directory: FirebaseRoomDirectory { FirebaseRoomDirectory(account: model.account) }

    private func roomTitle(_ id: String) -> String {
        if let managed { return managed.title }
        if let squadTitle { return squadTitle }
        if FirebaseSquadCatalog.squad(forRoom: id) != nil { return "Squad lounge" }
        return id == "commons" ? "Practice commons" : id
    }

    private func preview(_ raw: String) {
        let code = ManagedLounge.normalize(raw)
        guard !code.isEmpty else { return }
        clear()
        room = code
        selectedRoom = code
        subscription = Subscription(room: code)
    }

    @ViewBuilder private func hostControls(_ current: ManagedLounge) -> some View {
        Section {
            Button(current.state == .locked ? "Unlock room" : "Lock room",
                   systemImage: current.state == .locked ? "lock.open" : "lock") {
                model.perform {
                    let saved = try await directory.setState(current.state == .locked ? .open : .locked, for: current)
                    guard subscription?.room == current.id else { return nil }
                    managed = saved
                    return nil
                }
            }
            .accessibilityIdentifier("lounge.toggleLock")
            Button("End room for everyone", role: .destructive) { closing = current }
                .alert("End this room?", isPresented: Binding(get: { closing != nil },
                    set: { if !$0 { closing = nil } }), presenting: closing) { room in
                    Button("End room", role: .destructive) {
                        model.perform {
                            _ = try await directory.setState(.closed, for: room)
                            if subscription?.room == room.id { clear(); self.room = "" }
                            return "Room ended. The old code can no longer be used."
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { room in
                    Text("Everyone will leave \(room.title) and voice will stop. You can’t reopen this room.")
                }
        } header: { Text("Host controls") } footer: {
            Text("Lock to prevent new joins. Once you join, use a member’s options to remove them.")
        }
    }

    /// Ask for just the visible member’s public handle. Changing one seat must
    /// not fetch every other player's photo or erase all their labels.
    private func loadHandle(_ uid: String, watching: Subscription) async {
        guard active == watching, !Task.isCancelled, let seat = labels[uid],
              let viewer = model.account.identity?.userID, model.identity?.userID == viewer else { return }
        let name = try? await FirebaseGamerCards(account: model.account).displayHandle(uid)
        guard !Task.isCancelled, active == watching, labels[uid] == seat,
              model.account.identity?.userID == viewer, model.identity?.userID == viewer else { return }
        handles[uid] = name.map { "@" + $0 }
    }

    @ViewBuilder private func memberRow(uid: String, watching: Subscription, joined: Bool) -> some View {
        let name = handles[uid] ?? "Member \(labels[uid, default: 0])"
        if joined {
            HStack(spacing: 12) {
                Button {
                    if let current = call.connection {
                        if current.person.room == watching.room && current.person.id == uid {
                            call.minimized = false
                        } else {
                            roomNotice = "Close your current voice conversation before starting another."
                        }
                    } else if let owner = model.account.identity?.userID, owner == model.identity?.userID {
                        call.start(person: Partner(id: uid, label: name, room: watching.room),
                                   title: roomTitle(watching.room), owner: owner)
                    }
                } label: {
                    Label(partner?.id == uid ? "Return to voice" : "Voice with \(name)", systemImage: "headphones")
                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("lounge.voice.\(labels[uid, default: 0])")
                Menu {
                    Button("Report \(name)", systemImage: "flag") {
                        onReport(LoungeReportTarget(room: watching.room, memberUID: uid, label: name))
                    }.accessibilityIdentifier("lounge.report")
                    if let managed, managed.ownerUID == model.account.identity?.userID {
                        Button("Remove from room", systemImage: "person.fill.xmark", role: .destructive) {
                            removing = Partner(id: uid, label: name, room: watching.room)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle.fill")
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundStyle(NexusTheme.accent)
                        .frame(minWidth: 52, minHeight: 52)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Options for \(name)")
                .accessibilityIdentifier("lounge.options.\(labels[uid, default: 0])")
            }.buttonStyle(.borderless)
        } else { Label(name, systemImage: "person") }
    }

    private func checkManaged(_ watching: Subscription) async throws {
        if ManagedLounge.recognizes(watching.room) {
            let saved = try await directory.resolve(watching.room)
            try Task.checkCancellation()
            guard active == watching else { throw CancellationError() }
            detailsDelayed = false
            if let managed, managed.id == saved.id, saved.revision < managed.revision { return }
            guard saved.state != .closed else {
                managed = nil
                throw CaseServiceIssue.invalidInput("This room has ended. Choose a different lounge.")
            }
            managed = saved
        }
    }

    private func remove(_ member: Partner) {
        guard let managed, managed.id == member.room, labels[member.id] != nil else { return }
        model.perform {
            try await directory.remove(member.id, from: managed)
            return "\(member.label) was removed from the room."
        }
    }

    private func changeMembership(_ joined: Bool, watching: Subscription, returnToList: Bool = false,
                                  leaving prior: String? = nil) {
        guard subscription == watching, !model.busy, let owner = model.account.identity?.userID else { return }
        if !joined { endHere() }
        model.perform {
            roomNotice = nil
            do {
                let service = FirebaseLoungeService(account: model.account)
                if let prior, joined, prior != watching.room {
                    if call.connection?.person.room == prior { call.stop() }
                    // A failed leave must not be followed by a join.
                    try await service.setJoined(false, room: prior)
                    guard subscription == watching, model.account.identity?.userID == owner else { return nil }
                    try Task.checkCancellation()
                    roomNotice = "Previous lounge left. Joining this one muted…"
                }
                try await service.setJoined(joined, room: watching.room)
                guard subscription == watching else { return nil }
                membershipFeedback += 1
                if !joined && returnToList {
                    clear()
                    room = ""
                    return "You left the room."
                }
                if joined { suspensionEnd = nil } else { endHere() }
                roomNotice = joined ? "You joined this room. Your microphone is off." : "You’re no longer in this lounge."
            } catch let restriction as LoungeSuspension {
                if subscription == watching { roomNotice = nil; suspensionEnd = restriction.endsAt }
            } catch {
                if subscription == watching { roomNotice = nil }
                throw error
            }
            return nil
        }
    }

    private func clear() {
        endHere()
        subscription = nil
        managed = nil
        detailsDelayed = false
        memberLimit = 20
        selectedRoom = ""
        removing = nil
        closing = nil
        confirmSwitch = false
        priorRoom = nil
        leaveRequest = nil
        roomNotice = nil
        suspensionEnd = nil
        status = .connecting
        failure = nil
        squadTitle = nil
        labels.removeAll()
        handles.removeAll()
        nextLabel = 1
        model.clearMessage()
    }

    private func updateLabels(_ roster: LoungeRoster) {
        let others = roster.members.subtracting([roster.currentUser])
        labels = labels.filter { others.contains($0.key) }
        handles = handles.filter { others.contains($0.key) }
        for member in others.sorted() where labels[member] == nil {
            labels[member] = nextLabel
            nextLabel += 1
        }
    }
}

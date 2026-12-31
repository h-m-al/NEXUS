import Foundation
import SwiftUI

@MainActor
struct FirebaseSquadDetail: View {
    let model: FirebaseWorkspaceModel
    @Environment(StudioCall.self) private var call
    let squad: GameLobby
    let back: () -> Void
    let openRoom: (String) -> Void
    @State private var seat = SquadSeatState()
    @State private var showingLeave = false
    @State private var issue: String?
    @State private var loungeIssue: FirebaseSquadMembership.LoungeAccessIssue?
    @State private var confirmation = 0
    @Environment(\.scenePhase) private var phase
    private var service: FirebaseSquadMembership { .init(account: model.account) }
    private var roomID: String { LoungeRoom.squad(squad).id }

    // Waiting for an HTTPS readiness check must not trap the player.
    // Only this read/authorization step may be abandoned, never a roster change.
    private var canReturn: Bool {
        !model.busy && (seat.operation == nil || seat.operation == .open)
            && seat.departure == nil && !showingLeave
    }

    private func returnToSquads() {
        guard canReturn else { return }
        if seat.operation == .open {
            // Invalidate the captured revision before the view disappears.
            // A late response must not navigate. The actual seat stays in Firestore.
            seat = SquadSeatState()
        }
        back()
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(squad.game.rawValue.uppercased()).tracking(1).font(.caption.bold())
                    .foregroundStyle(NexusTheme.accent)
                Text(squad.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text([squad.language.rawValue, squad.rank.rawValue, squad.style.rawValue].joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                if let region = squad.region { Label(region.rawValue, systemImage: "globe").font(.subheadline) }
                Text(squad.goal)
            }.padding(.vertical, 6)
            if let operation = seat.operation {
                ProgressView(progress(operation))
            } else if let membership = seat.roster {
                LabeledContent("Players", value: "\(membership.count) / \(squad.capacity)")
                if seat.permits(squad: squad.id, room: roomID) {
                    Label("You have a seat", systemImage: "person.fill.checkmark")
                        .foregroundStyle(NexusTheme.accent).font(.headline)
                    if seat.promoted { Text("You moved from the waitlist into the squad.") }
                    primary("Open squad lounge", icon: "headphones", operation: .open)
                    if let loungeIssue {
                        Label(loungeIssue.localizedDescription, systemImage: "exclamationmark.circle")
                            .foregroundStyle(NexusTheme.danger)
                            .accessibilityIdentifier("squad.accessUnavailable")
                    }
                    Button("Leave squad", role: .destructive) {
                        guard let uid = model.identity?.userID, uid == model.account.identity?.userID else {
                            issue = "Sign in again to check this seat."
                            return
                        }
                        guard seat.askToLeave(owner: uid, squad: squad.id, room: roomID) else { return }
                        showingLeave = true
                    }
                    .accessibilityIdentifier("squad.leave." + squad.id)
                } else if membership.joined {
                    Text("This seat doesn’t match the lounge. Refresh to check access.")
                } else if let position = membership.position {
                    Label("Waitlist position #\(position) of \(membership.waitingCount)", systemImage: "clock")
                    Button("Leave waitlist") { request(.withdraw) }
                } else if membership.count < squad.capacity && membership.waitingCount == 0 {
                    primary("Join squad", icon: "person.badge.plus", operation: .join)
                } else {
                    Label("This squad is full.", systemImage: "person.2.fill")
                    Button("Join waitlist") { request(.wait) }
                }
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
            }
            Button(issue == nil ? "Refresh members" : "Retry membership check") { request(.refresh) }
                .disabled(seat.operation != nil)
            Button("Back to squads", action: returnToSquads).disabled(!canReturn)
        }
        .modifier(WorkspaceDetailBack(
            title: "Back to squads", identifier: "squad.navigationBack",
            enabled: canReturn,
            allowsRetap: true, action: returnToSquads
        ))
        .alert("Leave \(squad.title)?", isPresented: $showingLeave, presenting: seat.departure) { request in
            Button("Stay in squad", role: .cancel) { seat.stay() }
            Button("Leave squad", role: .destructive) {
                let uid = model.account.identity?.userID
                guard seat.confirmLeave(request, owner: uid, squad: squad.id, room: roomID) != nil else { return }
                if call.connection?.person.room == roomID { call.stop("Voice stopped before leaving the squad.") }
                issue = nil
            }
        } message: { _ in
            Text("You’ll leave the lounge and give up your seat. The next player on the waitlist may get your spot.")
        }
        .onChange(of: model.account.identity?.userID) { _, _ in
            showingLeave = false
            seat.stay()
            seat = SquadSeatState()
            loungeIssue = nil
            request(.refresh)
        }
        .sensoryFeedback(.success, trigger: confirmation)
        .onChange(of: phase, initial: true) { _, value in
            if value == .active { request(.refresh) }
        }
        .task(id: seat.revision) { [operation = seat.operation, token = seat.revision] in
            guard let operation else { return }
            await perform(operation, token: token)
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard !model.busy, seat.operation == nil, seat.departure == nil, seat.roster != nil else { continue }
                let before = seat.revision
                do {
                    let actual = try await service.roster(squad.id)
                    guard !Task.isCancelled, before == seat.revision,
                          let token = seat.begin(.refresh) else { continue }
                    finish(token, actual)
                    issue = nil
                } catch {
                    guard !Task.isCancelled, before == seat.revision, let token = seat.begin(.refresh) else { continue }
                    seat.finish(token, roster: nil)
                    issue = "Couldn’t verify your place. Check your connection and retry."
                }
            }
        }
    }

    private func primary(_ title: String, icon: String, operation: SquadSeatState.Operation) -> some View {
        Button { request(operation) } label: {
            Label(title, systemImage: icon).font(.headline)
                .frame(maxWidth: .infinity, minHeight: 34).foregroundStyle(NexusTheme.onAccent)
        }.buttonStyle(StudioAction())
        .accessibilityIdentifier("squad.primary." + squad.id)
    }

    private func progress(_ op: SquadSeatState.Operation) -> String {
        switch op {
        case .refresh: "Checking your seat"
        case .join: "Joining squad"
        case .wait: "Joining waitlist"
        case .withdraw: "Leaving waitlist"
        case .leave: "Leaving squad"
        case .open: "Checking lounge access"
        }
    }

    private func request(_ operation: SquadSeatState.Operation) {
        guard seat.begin(operation) != nil else { return }
        if operation != .refresh { loungeIssue = nil }
        issue = nil
    }

    private func finish(_ token: UUID, _ next: FirebaseSquadMembership.Roster) {
        let confirming = seat.operation == .join || seat.roster?.position != nil
        guard seat.finish(token, roster: next) else { return }
        if !next.joined { loungeIssue = nil }
        if confirming, seat.permits(squad: squad.id, room: roomID) {
            confirmation += 1
        }
    }

    private func perform(_ operation: SquadSeatState.Operation, token: UUID) async {
        guard token == seat.revision, !Task.isCancelled else { return }
        guard let uid = model.identity?.userID, uid == model.account.identity?.userID,
              operation != .leave || seat.leavingOwner == uid else {
            seat.finish(token, roster: nil)
            issue = "Sign in again to check this seat."
            return
        }
        do {
            let next: FirebaseSquadMembership.Roster
            switch operation {
            case .refresh: next = try await service.roster(squad.id)
            case .join: next = try await service.join(squad.id)
            case .wait: next = try await service.wait(squad.id)
            case .withdraw: next = try await service.withdraw(squad.id)
            case .leave: next = try await service.leave(squad.id, lounge: roomID)
            case .open:
                guard seat.permits(squad: squad.id, room: roomID) else { throw CaseServiceIssue.denied }
                try await service.waitForLoungeAccess(squad.id)
                guard !Task.isCancelled, token == seat.revision else { return }
                next = try await service.roster(squad.id)
            }
            guard !Task.isCancelled, uid == model.account.identity?.userID,
                  token == seat.revision else { return }
            finish(token, next)
            if operation == .open {
                guard phase == .active, seat.permits(squad: squad.id, room: roomID) else {
                    issue = "Lounge access could not be confirmed. Check your seat again."
                    return
                }
                openRoom(roomID)
            }
        } catch {
            // A conflicting join or interrupted response may have changed the
            // roster. Never issue another mutation to find out.
            guard !Task.isCancelled, uid == model.account.identity?.userID, token == seat.revision else { return }
            let denied = (error as? CaseServiceIssue) == .denied
            var latest: FirebaseSquadMembership.Roster?
            if operation == .leave || (!denied && operation != .refresh) {
                latest = try? await service.roster(squad.id)
            }
            guard !Task.isCancelled, uid == model.account.identity?.userID,
                  seat.finish(token, roster: latest) else { return }
            if operation == .open, latest?.joined == true,
               let reason = error as? FirebaseSquadMembership.LoungeAccessIssue {
                loungeIssue = reason
                return
            }
            issue = denied ? "This account cannot perform that action." :
                latest == nil ? "Couldn’t confirm your seat. Check your connection and retry." : error.localizedDescription
        }
    }
}

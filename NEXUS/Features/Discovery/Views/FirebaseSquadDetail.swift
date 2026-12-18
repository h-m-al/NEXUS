import SwiftUI

@MainActor
struct FirebaseSquadDetail: View {
    let model: FirebaseWorkspaceModel
    let squad: GameLobby
    let back: () -> Void
    let openRoom: (String) -> Void
    @State private var membership: FirebaseSquadMembership.Roster?
    private var service: FirebaseSquadMembership { FirebaseSquadMembership(account: model.account) }
    private var roomID: String { LoungeRoom.squad(squad).id }

    var body: some View {
        Section(squad.title) {
            Text(squad.goal)
            LabeledContent("Game", value: squad.game.rawValue)
            LabeledContent("Language", value: squad.language.rawValue)
            if let membership {
                LabeledContent("Players", value: "\(membership.count) / \(squad.capacity)")
                if membership.joined {
                    Label("You have a seat", systemImage: "person.fill.checkmark")
                    Button("Open squad lounge") {
                        model.perform {
                            let current = try await service.roster(squad.id)
                            self.membership = current
                            guard current.joined else { return "Your seat is no longer active." }
                            openRoom(roomID)
                            return nil
                        }
                    }
                    Button("Leave squad", role: .destructive) {
                        model.perform {
                            self.membership = try await service.leave(squad.id, lounge: roomID)
                            return "You left the squad and its lounge."
                        }
                    }
                } else if let position = membership.position {
                    Label("Waitlist position #\(position) of \(membership.waitingCount)", systemImage: "clock")
                    Button("Leave waitlist") {
                        model.perform {
                            self.membership = try await service.withdraw(squad.id)
                            return "You left the waitlist."
                        }
                    }
                } else if membership.count < squad.capacity {
                    Button("Join squad") {
                        model.perform {
                            self.membership = try await service.join(squad.id)
                            return "You joined the squad."
                        }
                    }
                } else {
                    Text("This squad is full.").foregroundStyle(.secondary)
                    Button("Join waitlist") {
                        model.perform {
                            self.membership = try await service.wait(squad.id)
                            return nil
                        }
                    }
                }
            }
            Button("Refresh members", action: refresh)
            Button("Back to squads", action: back)
        }.task(id: squad.id) { refresh() }
    }

    private func refresh() {
        model.perform {
            membership = try await service.roster(squad.id)
            return nil
        }
    }
}

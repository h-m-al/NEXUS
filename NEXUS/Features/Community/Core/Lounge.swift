import Foundation
#if canImport(SwiftUI)
import Observation
#endif

nonisolated enum LoungeAccess: String, Codable, CaseIterable {
    case open = "Open", invited = "Invite only", squad = "Squad members"
}

nonisolated struct LoungeRoom: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    let game: CommunityGame
    let language: CommunityLanguage
    let capacity: Int
    let access: LoungeAccess
    let owner: String?
    let invited: Set<String>
    let squadID: String?

    static let commons = Self(id: "commons", title: "Practice commons", game: .rocketLeague,
                              language: .english, capacity: 8, access: .open, owner: nil, invited: [], squadID: nil)

    static func squad(_ lobby: GameLobby) -> Self {
        Self(id: "voice-" + lobby.id, title: lobby.title, game: lobby.game, language: lobby.language,
             capacity: lobby.capacity, access: .squad, owner: nil, invited: [], squadID: lobby.id)
    }

    static func make(title: String, game: CommunityGame, language: CommunityLanguage, capacity: Int,
                     owner: String, access: LoungeAccess, invited: Set<String>) throws -> Self {
        let room = Self(id: "room-" + UUID().uuidString, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                        game: game, language: language, capacity: capacity, access: access,
                        owner: owner, invited: invited, squadID: nil)
        guard room.validStoredRoom else { throw LoungeError.invalidRoom }
        return room
    }

    var validStoredRoom: Bool {
        guard let owner, ["player", "coach"].contains(owner), id.hasPrefix("room-"),
              (3...50).contains(title.count), (1...16).contains(capacity),
              title == title.trimmingCharacters(in: .whitespacesAndNewlines), squadID == nil,
              !invited.contains(owner), invited.isSubset(of: ["player", "coach"]) else { return false }
        return (access == .open && invited.isEmpty) || access == .invited
    }

    func permits(persona: String, state: LocalSquadDirectory) -> Bool {
        guard ["player", "coach"].contains(persona) else { return false }
        switch access {
        case .open: return true
        case .invited: return owner == persona || invited.contains(persona)
        case .squad: return squadID.map { state.snapshot(for: persona).joinedIDs.contains($0) } ?? false
        }
    }
}

extension LocalSquadDirectory {
    var rooms: [LoungeRoom] { [.commons] + voiceRooms + lobbies.map(LoungeRoom.squad) }
}

nonisolated enum LoungeError: LocalizedError {
    case invalidRoom, unavailable, membershipRequired, roomFull, alreadyConnected
    var errorDescription: String? {
        switch self {
        case .invalidRoom: return "Use a room name of 3–50 characters, a valid access policy and 1–16 seats."
        case .unavailable: return "This voice room is unavailable."
        case .membershipRequired: return "This persona needs a squad membership or invitation for this room."
        case .roomFull: return "The room is full. Try another room."
        case .alreadyConnected: return "This persona already has a local room open. Leave that room first."
        }
    }
}

nonisolated struct LoungeSeat: Identifiable, Equatable {
    let id: UUID
    let persona: String
    let roomID: String
    var muted: Bool
    var deafened = false
}

nonisolated struct LoungeParticipant: Identifiable, Equatable {
    let persona: String
    let muted: Bool
    let deafened: Bool
    var id: String { persona }
}

@MainActor
protocol LoungeService: AnyObject {
    func connect(persona: String, to roomID: String, muted: Bool, state: LocalSquadDirectory) throws -> LoungeSeat
    func attendees(for seat: LoungeSeat) -> [LoungeParticipant]
    func update(_ seat: LoungeSeat)
    func leave(_ seat: LoungeSeat)
}

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class LocalLoungeService: LoungeService {
    static let shared = LocalLoungeService()
    private var seats: [UUID: LoungeSeat] = [:]

    func connect(persona: String, to roomID: String, muted: Bool, state: LocalSquadDirectory) throws -> LoungeSeat {
        guard let room = state.rooms.first(where: { $0.id == roomID }) else { throw LoungeError.unavailable }
        guard room.permits(persona: persona, state: state) else { throw LoungeError.membershipRequired }
        guard !seats.values.contains(where: { $0.persona == persona }) else { throw LoungeError.alreadyConnected }
        guard seats.values.filter({ $0.roomID == roomID }).count < room.capacity else { throw LoungeError.roomFull }
        let seat = LoungeSeat(id: UUID(), persona: persona, roomID: roomID, muted: muted)
        seats[seat.id] = seat
        return seat
    }

    func attendees(for seat: LoungeSeat) -> [LoungeParticipant] {
        guard let viewer = seats[seat.id], viewer.roomID == seat.roomID,
              viewer.persona == seat.persona else { return [] }
        return seats.values.filter { $0.roomID == seat.roomID }.map {
            LoungeParticipant(persona: $0.persona, muted: $0.muted, deafened: $0.deafened)
        }.sorted { $0.persona < $1.persona }
    }

    func update(_ seat: LoungeSeat) {
        guard let registered = seats[seat.id], registered.roomID == seat.roomID,
              registered.persona == seat.persona else { return }
        seats[seat.id] = seat
    }

    func leave(_ seat: LoungeSeat) {
        guard seats[seat.id]?.persona == seat.persona else { return }
        seats[seat.id] = nil
    }

    func revokeMembership(persona: String, squadID: String) {
        seats = seats.filter { !($0.value.persona == persona && $0.value.roomID == "voice-" + squadID) }
    }
}

/// Guidance for the on-device input check only. A live call has its own audio state.
nonisolated enum LocalMicGuide {
    static func text(interrupted: Bool = false, deafened: Bool = false, requesting: Bool = false,
                     unavailable: Bool = false, active: Bool = false) -> String {
        if interrupted { return "Microphone stopped. Reconnect muted when ready." }
        if deafened { return "Deafened. Your microphone is off. Undeafen to return muted." }
        if requesting { return "Waiting for microphone access. You can stay muted." }
        if unavailable { return "Microphone off. You can stay in the room without using it." }
        if active { return "Checking this device’s microphone. Nothing is recorded or sent. Mute or minimise to stop." }
        return "Unmute to check this device’s microphone. Nothing is recorded or sent."
    }
}

nonisolated enum LoungePhase: Equatable { case idle, joined, interrupted }

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class LoungeSession {
    let persona: String
    let roomID: String
    private let service: any LoungeService
    private let state: () throws -> LocalSquadDirectory
    private(set) var phase = LoungePhase.idle
    private(set) var seat: LoungeSeat?
    var participants: [LoungeParticipant] { seat.map(service.attendees(for:)) ?? [] }

    init(persona: String, roomID: String, service: any LoungeService,
         state: @escaping () throws -> LocalSquadDirectory) {
        self.persona = persona
        self.roomID = roomID
        self.service = service
        self.state = state
    }

    func join(muted: Bool) throws {
        if seat != nil, !participants.isEmpty { return }
        // A historical preference cannot opt a person into capture. Only the
        // explicit microphone action may move a fresh seat out of muted.
        seat = try service.connect(persona: persona, to: roomID, muted: true, state: state())
        phase = .joined
    }

    func setAudio(muted: Bool, deafened: Bool) {
        guard var current = seat, !participants.isEmpty else { return }
        current.muted = muted || deafened || current.deafened
        current.deafened = deafened
        service.update(current)
        seat = current
    }

    func interrupt() {
        guard phase == .joined else { return }
        leave()
        phase = .interrupted
    }

    func leave() {
        if let seat { service.leave(seat) }
        seat = nil
        phase = .idle
    }
}

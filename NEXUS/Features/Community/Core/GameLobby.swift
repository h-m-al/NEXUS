import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

/// The server region a squad wants to play in. No device location is collected.
nonisolated enum SquadRegion: String, CaseIterable, Codable {
    case bahrain = "Bahrain"
    case middleEast = "Middle East"
    case europe = "Europe"
    case asia = "Asia Pacific"
    case africa = "Africa"
    case americas = "Americas"
}

nonisolated struct GameLobby: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    let host: String
    let goal: String
    let game: CommunityGame
    let rank: CommunityRank
    let language: CommunityLanguage
    let style: PlayStyle
    let occupants: Int
    let capacity: Int
    var region: SquadRegion? = nil

    // Stable identifiers can be mapped to a future room service when a player joins.
    static let samples = [
        Self(id: "rl-rotations", title: "Back-post rotations", host: "PearlBoost",
             goal: "Two friends looking for a third to practise fast rotations in ranked 3v3.",
             game: .rocketLeague, rank: .gold, language: .english, style: .competitive, occupants: 2, capacity: 3),
        Self(id: "val-retakes", title: "Squad Alpha", host: "MintLineup",
             goal: "Practise entry trades and coordinated retakes on Ascent with a four-player core.",
             game: .valorant, rank: .platinum, language: .arabic, style: .competitive, occupants: 4, capacity: 5),
        Self(id: "ow-dive", title: "Dive timing workshop", host: "PocketEcho",
             goal: "Take turns leading a dive on support and damage heroes.",
             game: .overwatch, rank: .silver, language: .english, style: .casual, occupants: 2, capacity: 5),
        Self(id: "apex-route", title: "Edge of the ring", host: "TideScout",
             goal: "Explore safer landing routes and build a consistent drop routine.",
             game: .apex, rank: .bronze, language: .french, style: .casual, occupants: 1, capacity: 3),
        Self(id: "rl-doubles", title: "Bahrain doubles", host: "SandDrift",
             goal: "A relaxed doubles session for practising wall reads.",
             game: .rocketLeague, rank: .gold, language: .arabic, style: .casual, occupants: 1, capacity: 2, region: .bahrain),
        Self(id: "val-scrim", title: "Five-stack scrim", host: "NeonFalcon",
             goal: "A full squad preparing defensive setups for a fictional tournament.",
             game: .valorant, rank: .diamond, language: .english, style: .competitive, occupants: 5, capacity: 5)
    ]
}

nonisolated struct LobbyFilters: Equatable {
    var search = ""
    var game: CommunityGame?
    var rank: CommunityRank?
    var language: CommunityLanguage?
    var joinedOnly = false
    var style: PlayStyle?
    var region: SquadRegion?

    func matches(_ lobby: GameLobby, joinedIDs: Set<String>) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = [lobby.title, lobby.host, lobby.goal, lobby.game.rawValue,
                      lobby.language.rawValue, lobby.rank.rawValue, lobby.style.rawValue, lobby.region?.rawValue ?? ""]
        let terms = query.split(whereSeparator: \.isWhitespace)
            .map { String($0.drop(while: { $0 == "@" })) }.filter { !$0.isEmpty }
        return (game == nil || game == lobby.game)
            && (rank == nil || rank == lobby.rank)
            && (language == nil || language == lobby.language)
            && (style == nil || style == lobby.style)
            && (region == nil || region == lobby.region)
            && (!joinedOnly || joinedIDs.contains(lobby.id))
            && terms.allSatisfy { term in fields.contains { $0.localizedStandardContains(term) } }
    }
}

nonisolated struct LobbyMatch: Identifiable {
    let lobby: GameLobby
    let score: Int
    let reasons: [String]
    var id: String { lobby.id }

    static func catalog(using preferences: NexusPreferences, additional: [GameLobby] = [],
                        filters: LobbyFilters = LobbyFilters(), joinedIDs: Set<String> = []) -> [Self] {
        (GameLobby.samples + additional.sorted { $0.id < $1.id })
            .filter { filters.matches($0, joinedIDs: joinedIDs) }
            .map { Self($0, preferences: preferences) }
            .sorted { $0.score > $1.score }
    }

    init(_ lobby: GameLobby, preferences: NexusPreferences) {
        self.lobby = lobby
        let match = preferences.match(game: lobby.game.rawValue, language: lobby.language.rawValue,
                                      rank: lobby.rank.rawValue, style: lobby.style.rawValue)
        score = match.score
        reasons = match.reasons
    }
}

nonisolated struct SquadDraft {
    var title = ""
    var goal = ""
    var game: CommunityGame = .rocketLeague
    var rank: CommunityRank = .gold
    var language: CommunityLanguage = .english
    var style: PlayStyle = .casual
    var capacity = 4
    var region: SquadRegion? = nil

    func lobby(host: String, id: String = "squad-" + UUID().uuidString) throws -> GameLobby {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...50).contains(title.unicodeScalars.count), (5...200).contains(goal.unicodeScalars.count), (2...16).contains(capacity) else {
            throw CommunityError.invalidLobby
        }
        return GameLobby(id: id, title: title, host: host, goal: goal,
                         game: game, rank: rank, language: language, style: style, occupants: 0, capacity: capacity, region: region)
    }
}

nonisolated struct SquadWaitlistEntry: Identifiable, Codable, Equatable, Comparable {
    let personaID: String
    let requestedAt: Date
    let sequence: Int

    var id: String { personaID }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.requestedAt != rhs.requestedAt { return lhs.requestedAt < rhs.requestedAt }
        if lhs.sequence != rhs.sequence { return lhs.sequence < rhs.sequence }
        return lhs.personaID < rhs.personaID
    }

    static func ordered(_ entries: [Self]) -> [Self] {
        entries.sorted()
    }
}

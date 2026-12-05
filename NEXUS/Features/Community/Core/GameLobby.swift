import Foundation

nonisolated struct GameLobby: Identifiable {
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
             game: .rocketLeague, rank: .gold, language: .arabic, style: .casual, occupants: 1, capacity: 2),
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

    func matches(_ lobby: GameLobby, joinedIDs: Set<String>) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = [lobby.title, lobby.host, lobby.goal, lobby.game.rawValue]
        return (game == nil || game == lobby.game)
            && (rank == nil || rank == lobby.rank)
            && (language == nil || language == lobby.language)
            && (!joinedOnly || joinedIDs.contains(lobby.id))
            && (query.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(query) })
    }
}

nonisolated struct LobbyMatch: Identifiable {
    let lobby: GameLobby
    let score: Int
    let reasons: [String]
    var id: String { lobby.id }

    init(_ lobby: GameLobby, profile: GamerProfile) {
        self.lobby = lobby
        var points = 0
        var explanations: [String] = []
        if profile.favouriteGames.contains(lobby.game) {
            points += 4
            explanations.append("Favourite game")
        }
        if profile.preferredLanguage == lobby.language {
            points += 2
            explanations.append("\(lobby.language.rawValue) language")
        }
        if profile.rank == lobby.rank {
            points += 1
            explanations.append("\(lobby.rank.rawValue) rank")
        }
        if profile.playStyle == lobby.style {
            points += 1
            explanations.append("\(lobby.style.rawValue) play")
        }
        score = points
        reasons = explanations
    }
}

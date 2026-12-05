import Foundation

nonisolated enum CommunityGame: String, Codable, CaseIterable {
    case rocketLeague = "Rocket League"
    case valorant = "VALORANT"
    case overwatch = "Overwatch 2"
    case apex = "Apex Legends"
}

nonisolated enum CommunityRank: String, Codable, CaseIterable {
    case bronze = "Bronze", silver = "Silver", gold = "Gold"
    case platinum = "Platinum", diamond = "Diamond"
}

nonisolated enum CommunityLanguage: String, Codable, CaseIterable {
    case arabic = "Arabic", english = "English", french = "French"
}

nonisolated enum PlayStyle: String, Codable, CaseIterable {
    case casual = "Casual", competitive = "Competitive"
}

nonisolated struct GamerProfile: Codable, Equatable {
    var username: String
    var biography: String
    var favouriteGames: Set<CommunityGame>
    var rank: CommunityRank
    var preferredLanguage: CommunityLanguage
    var playStyle: PlayStyle

    static func sample(for personaID: String) -> Self {
        switch personaID.lowercased() {
        case "coach":
            return Self(username: "OrbitCoach", biography: "Coaching calm comms, post-plant setups and repeatable entry drills.",
                        favouriteGames: [.valorant, .overwatch], rank: .platinum,
                        preferredLanguage: .arabic, playStyle: .competitive)
        case "admin":
            return Self(username: "BeaconMod", biography: "Hosting welcoming practice sessions and friendly community nights.",
                        favouriteGames: [.overwatch], rank: .silver, preferredLanguage: .english, playStyle: .casual)
        default:
            return Self(username: "DunePilot", biography: "Usually on the back post. Learning better rotations with my squad.",
                        favouriteGames: [.rocketLeague], rank: .gold, preferredLanguage: .english, playStyle: .competitive)
        }
    }

    func validated() throws -> Self {
        var result = self
        result.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        result.biography = biography.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...20).contains(result.username.count),
              result.username.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || $0 == 95 }) else {
            throw CommunityError.invalidUsername
        }
        guard result.biography.count <= 180 else { throw CommunityError.longBiography }
        guard !favouriteGames.isEmpty else { throw CommunityError.noFavouriteGame }
        return result
    }
}

nonisolated enum CommunityError: LocalizedError {
    case invalidUsername, longBiography, noFavouriteGame
    case unknownLobby, lobbyFull, alreadyJoined, notJoined, invalidArchive

    var errorDescription: String? {
        switch self {
        case .invalidUsername: return "Use 3–20 letters (A–Z), numbers or underscores for your username."
        case .longBiography: return "Keep your bio to 180 characters or fewer."
        case .noFavouriteGame: return "Choose at least one favourite game."
        case .unknownLobby: return "This lobby is unavailable."
        case .lobbyFull: return "This lobby has no open spots."
        case .alreadyJoined: return "You have already joined this lobby."
        case .notJoined: return "You are not in this lobby."
        case .invalidArchive: return "The saved community data could not be read. Your file has been preserved."
        }
    }
}

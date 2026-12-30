import Foundation

nonisolated enum CommunityGame: String, Codable, CaseIterable {
    case rocketLeague = "Rocket League"
    case valorant = "VALORANT"
    case overwatch = "Overwatch 2"
    case apex = "Apex Legends"
    case mw4 = "MW4"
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
    // Optional fields keep version-one profile archives decodable.
    var avatarJPEG: Data? = nil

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

    /// Keep changes to other fields when two windows edit the same profile.
    func merging(changesFrom base: Self, into latest: Self) throws -> Self {
        var merged = latest
        func apply<Value: Equatable>(_ key: WritableKeyPath<Self, Value>) throws {
            let edit = self[keyPath: key]
            guard edit != base[keyPath: key] else { return }
            guard latest[keyPath: key] == base[keyPath: key] || edit == latest[keyPath: key] else {
                throw CommunityError.profileChanged
            }
            merged[keyPath: key] = edit
        }
        try apply(\.username)
        try apply(\.biography)
        try apply(\.favouriteGames)
        try apply(\.rank)
        try apply(\.preferredLanguage)
        try apply(\.playStyle)
        try apply(\.avatarJPEG)
        return merged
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
        if let photo = avatarJPEG {
            guard photo.count <= 96 * 1024, photo.starts(with: [0xff, 0xd8]), photo.suffix(2) == Data([0xff, 0xd9]) else {
                throw CommunityError.invalidPhoto
            }
        }
        return result
    }
}

nonisolated enum CommunityError: LocalizedError {
    case invalidPhoto, invalidLobby, creationUnavailable, profileChanged
    case invalidUsername, longBiography, noFavouriteGame
    case unknownLobby, lobbyFull, lobbyNotFull, alreadyJoined, notJoined, notWaitlisted, waitlistUnavailable, invalidArchive

    var errorDescription: String? {
        switch self {
        case .profileChanged: return "This profile field was also edited in another window. Reload the saved profile to review the change."
        case .invalidPhoto: return "Choose a smaller photo in a supported image format."
        case .invalidLobby: return "Enter a title of 3–50 characters, a goal of 5–200 characters and a capacity of 2–16."
        case .creationUnavailable: return "This local store cannot create squads."
        case .invalidUsername: return "Use 3–20 letters (A–Z), numbers or underscores for your username."
        case .longBiography: return "Keep your bio to 180 characters or fewer."
        case .noFavouriteGame: return "Choose at least one favourite game."
        case .unknownLobby: return "This lobby is unavailable."
        case .lobbyFull: return "This lobby has no open spots."
        case .lobbyNotFull: return "This lobby already has an open spot. Join directly instead."
        case .alreadyJoined: return "You have already joined this lobby."
        case .notJoined: return "You are not in this lobby."
        case .notWaitlisted: return "You are not on the waitlist for this lobby."
        case .waitlistUnavailable: return "This local store does not support squad waitlists."
        case .invalidArchive: return "The saved community data could not be read. Your file has been preserved."
        }
    }
}

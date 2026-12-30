import Foundation

public nonisolated struct NexusMatch: Equatable, Sendable {
    public let score: Int
    public let reasons: [String]
}

public nonisolated struct NexusPreferences: Equatable, Sendable {
    public let enabled: Bool
    public let games: [String]
    public let rank: String?
    public let language: String?
    public let style: String?
    public let affinityGames: [String]

    public init(enabled: Bool = true, games: [String] = [], rank: String? = nil, language: String? = nil,
                style: String? = nil, affinityGames: [String] = []) {
        self.enabled = enabled
        self.games = games
        self.rank = rank
        self.language = language
        self.style = style
        self.affinityGames = affinityGames
    }

    public func match(game: String, language: String? = nil, rank: String? = nil, style: String? = nil) -> NexusMatch {
        guard enabled else { return NexusMatch(score: 0, reasons: []) }
        func agrees(_ left: String?, _ right: String?) -> Bool {
            guard let left, let right else { return false }
            let a = left.trimmingCharacters(in: .whitespacesAndNewlines)
            let b = right.trimmingCharacters(in: .whitespacesAndNewlines)
            return !a.isEmpty && a.caseInsensitiveCompare(b) == .orderedSame
        }

        var score = 0
        var reasons: [String] = []
        if games.contains(where: { agrees($0, game) }) {
            score += 4
            reasons.append("Favourite game")
        }
        if let language, agrees(self.language, language) {
            score += 2
            reasons.append(language + " language")
        }
        if let rank, agrees(self.rank, rank) {
            score += 1
            reasons.append(rank + " rank")
        }
        if let style, agrees(self.style, style) {
            score += 1
            reasons.append(style + " play")
        }
        if affinityGames.contains(where: { agrees($0, game) }) {
            score += 1
            reasons.append("Liked or bookmarked game")
        }
        return NexusMatch(score: score, reasons: reasons)
    }
}

public nonisolated struct NexusReportRequest: Sendable {
    public enum Kind: String, Sendable { case clip, comment, message, player }
    public let kind: Kind
    public let subjectID: String
    public let reportedUser: String
    public let reason: String
    public let evidence: String

    public init(kind: Kind, subjectID: String, reportedUser: String, reason: String, evidence: String) {
        self.kind = kind
        self.subjectID = subjectID
        self.reportedUser = reportedUser
        self.reason = reason
        self.evidence = evidence
    }
}

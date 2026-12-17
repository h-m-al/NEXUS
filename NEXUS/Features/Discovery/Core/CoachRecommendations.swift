import Foundation

extension SquadPreferences {
    @MainActor
    func coaches(_ listings: [FirebaseBookingService.Coach], viewer: String, search: String = "") -> [FirebaseBookingService.Coach] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = listings.filter {
            $0.id != viewer && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.game.localizedCaseInsensitiveContains(query))
        }
        return visible.sorted { a, b in
            let scoreA = matching.match(game: a.game).score, scoreB = matching.match(game: b.game).score
            if scoreA != scoreB { return scoreA > scoreB }
            return (a.name.lowercased(), a.id) < (b.name.lowercased(), b.id)
        }
    }
}

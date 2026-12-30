import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
#if canImport(SwiftUI)
import Observation
#endif

nonisolated struct PracticePlan: Identifiable, Codable, Equatable {
    let id: String
    var title: String
    var game: String
    var objective: String
    var steps: [String]
    var debrief: String

    static func new(from template: Self? = nil) -> Self {
        Self(id: UUID().uuidString, title: template?.title ?? "", game: template?.game ?? "",
             objective: template?.objective ?? "", steps: template?.steps ?? [""], debrief: template?.debrief ?? "")
    }

    func normalized() throws -> Self {
        let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var plan = self
        plan.title = trim(title)
        plan.game = trim(game)
        plan.objective = trim(objective)
        plan.debrief = trim(debrief)
        plan.steps = steps.map(trim).filter { !$0.isEmpty }
        guard (1...80).contains(plan.title.count), !plan.title.contains(where: \.isNewline) else { throw PracticeIssue.title }
        guard (1...60).contains(plan.game.count), !plan.game.contains(where: \.isNewline) else { throw PracticeIssue.game }
        guard (1...300).contains(plan.objective.count) else { throw PracticeIssue.objective }
        guard (1...12).contains(plan.steps.count),
              plan.steps.allSatisfy({ $0.count <= 240 && !$0.contains(where: \.isNewline) }) else { throw PracticeIssue.steps }
        guard (1...300).contains(plan.debrief.count) else { throw PracticeIssue.debrief }
        return plan
    }

    static let samples = [
        PracticePlan(id: "template-retake", title: "Retake timing", game: "VALORANT", objective: "Coordinate a two-player site retake around one shared cue.", steps: [
            "Ask the player to identify the exposed angle before moving.",
            "Rehearse the call, utility timing and first trade in a custom round.",
            "Repeat with the entry and support players swapping roles."
        ], debrief: "Which call gave your teammate enough time to trade?"),
        PracticePlan(id: "template-rotation", title: "Back-post rotation", game: "Rocket League", objective: "Keep a defender available when a teammate challenges the ball.", steps: [
            "Pause a sample replay at the first defensive challenge.",
            "Trace a route to the back post and name the uncovered lane.",
            "Replay the possession and compare the second defender’s position."
        ], debrief: "When could you challenge without leaving the goal exposed?")
    ]
}

nonisolated enum PracticeIssue: LocalizedError, Equatable {
    case access, title, game, objective, steps, debrief, changed, duplicate, invalidArchive

    var errorDescription: String? {
        switch self {
        case .access: return "Open the Coach demo to manage practice plans."
        case .title: return "Enter a one-line title of 1–80 characters."
        case .game: return "Enter a game name of 1–60 characters."
        case .objective: return "Describe the learning objective in 1–300 characters."
        case .steps: return "Enter 1–12 drill steps, one per line, up to 240 characters each."
        case .debrief: return "Enter a debrief question of 1–300 characters."
        case .changed: return "This plan changed in another window. Review the saved version before editing again."
        case .duplicate: return "A plan for this game already uses this title. Choose a different title."
        case .invalidArchive: return "The saved practice library could not be validated. Its file has been preserved."
        }
    }
}

nonisolated struct PracticeArchive: Codable {
    var version = 1
    var plans: [PracticePlan] = []

    static func validate(_ archive: Self) throws {
        guard archive.version == 1, Set(archive.plans.map(\.id)).count == archive.plans.count else {
            throw PracticeIssue.invalidArchive
        }
        var titlesByGame: [String: Set<String>] = [:]
        for plan in archive.plans {
            guard UUID(uuidString: plan.id)?.uuidString == plan.id, (try? plan.normalized()) == plan,
                  titlesByGame[plan.game.lowercased(), default: []].insert(plan.title.lowercased()).inserted else {
                throw PracticeIssue.invalidArchive
            }
        }
    }
}

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class CoachPracticeLibrary {
    let personaID: String
    private let url: URL?
    private(set) var plans: [PracticePlan] = []
    private(set) var loaded = false
    private(set) var loadError: String?

    init(personaID: String, fileURL: URL? = nil) {
        self.personaID = personaID
        self.url = fileURL
    }

    private func repository() throws -> NexusJSONStore<PracticeArchive> {
        guard personaID == "coach" else { throw PracticeIssue.access }
        let file = try url ?? NexusFiles.url("coach-practice-v1.json")
        return NexusJSONStore(fileURL: file, seed: { PracticeArchive() }, validate: PracticeArchive.validate)
    }

    private func read(_ store: NexusJSONStore<PracticeArchive>) throws -> PracticeArchive {
        do {
            let saved = try store.load()
            plans = saved.plans
            loaded = true
            loadError = nil
            return saved
        } catch {
            loadError = error.localizedDescription
            throw error
        }
    }

    func refresh() {
        do { _ = try read(repository()) }
        catch { loadError = error.localizedDescription }
    }

    private func update(_ change: (inout [PracticePlan]) throws -> Void) throws {
        let store = try repository()
        var archive = try read(store)
        try change(&archive.plans)
        try store.save(archive)
        plans = archive.plans
    }

    func save(_ draft: PracticePlan, replacing original: PracticePlan?) throws {
        try update { plans in
            let plan = try draft.normalized()
            guard UUID(uuidString: plan.id)?.uuidString == plan.id else { throw PracticeIssue.changed }
            let index = plans.firstIndex { $0.id == plan.id }
            if let original {
                guard let index, plans[index] == original else { throw PracticeIssue.changed }
            } else if index != nil { throw PracticeIssue.changed }

            guard !plans.contains(where: { $0.id != plan.id && $0.game.lowercased() == plan.game.lowercased()
                        && $0.title.lowercased() == plan.title.lowercased() }) else { throw PracticeIssue.duplicate }
            if let index { plans[index] = plan } else { plans.append(plan) }
        }
    }

    func remove(_ original: PracticePlan) throws {
        try update { plans in
            guard let index = plans.firstIndex(of: original) else { throw PracticeIssue.changed }
            plans.remove(at: index)
        }
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

nonisolated struct SquadPreferences: Equatable {
    var personalized = true
    var favouriteGame: String?

    var matching: NexusPreferences {
        matching(profile: nil)
    }

    func matching(profile: GamerCard?) -> NexusPreferences {
        NexusPreferences(enabled: personalized, games: favouriteGame.map { [$0] } ?? [],
                         rank: profile?.rank, language: profile?.language, style: profile?.style)
    }
}

nonisolated struct PrivatePreferencesRecord: Equatable {
    let uid: String
    let version: String?
    var squad = SquadPreferences()
    var discoverable = true
    var acceptsMessages = true
}

/// Keep the unsent preference with its original revision when the player
/// checks another tab. Discovery uses only the last confirmed server values.
nonisolated struct SquadPreferenceEditor {
    private(set) var saved: PrivatePreferencesRecord?
    var draft = SquadPreferences()
    var changed: Bool { saved.map { $0.squad != draft } ?? false }

    mutating func receive(_ value: PrivatePreferencesRecord, owner: String, replacing: Bool = false) {
        guard value.uid == owner, saved == nil || saved?.uid == owner,
              replacing || !changed else { return }
        saved = value
        draft = value.squad
    }
}

@MainActor
struct FirebasePrivatePreferences {
    let account: FirebaseIdentityService

    private struct Document: Decodable {
        struct Field: Decodable {
            let booleanValue: Bool?
            let stringValue: String?
        }
        let fields: [String: Field]
        let updateTime: String
    }

    private func documentURL(_ uid: String) -> URL {
        account.configuration.firestoreURL.appendingPathComponent("privatePreferences").appendingPathComponent(uid)
    }

    func load() async throws -> PrivatePreferencesRecord {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let (data, status) = try await account.authorized(URLRequest(url: documentURL(uid)))
        if status == 404 { return PrivatePreferencesRecord(uid: uid, version: nil) }
        return try record(uid: uid, data: data, status: status)
    }

    func squadProfile(for record: PrivatePreferencesRecord) async throws -> GamerCard? {
        guard record.uid == account.identity?.userID else { throw IdentityIssue.signInAgain }
        guard record.squad.personalized else { return nil }
        return try await FirebaseGamerCards(account: account).read(record.uid)?.card
    }

    func save(_ edits: SquadPreferences, basedOn previous: PrivatePreferencesRecord) async throws -> PrivatePreferencesRecord {
        guard account.identity?.userID == previous.uid else { throw IdentityIssue.signInAgain }
        let latest = try await load()
        guard latest.uid == previous.uid, account.identity?.userID == previous.uid else { throw IdentityIssue.signInAgain }
        // A repeated save after a lost reply can safely acknowledge the server's copy.
        if latest.squad == edits, latest.version != nil { return latest }
        guard latest.squad == previous.squad else { throw conflict }
        var fields: [String: [String: Any]] = [
            "personalized": ["booleanValue": edits.personalized],
            "discoverable": ["booleanValue": latest.discoverable],
            "acceptsMessages": ["booleanValue": latest.acceptsMessages]
        ]
        if let game = edits.favouriteGame { fields["favouriteGame"] = ["stringValue": game] }
        let name = account.configuration.databaseName + "/documents/privatePreferences/" + latest.uid
        let condition: [String: Any] = latest.version.map { ["updateTime": $0] } ?? ["exists": false]
        let write: [String: Any] = ["update": ["name": name, "fields": fields], "currentDocument": condition]
        let commitURL = URL(string: account.configuration.firestoreURL.absoluteString + ":commit")!
        var request = URLRequest(url: commitURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["writes": [write]])
        let (data, status) = try await account.authorized(request)
        if status == 409 || status == 412 || (status == 400 && String(decoding: data, as: UTF8.self).contains("FAILED_PRECONDITION")) { throw conflict }
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        struct Commit: Decodable {
            struct Result: Decodable { let updateTime: String }
            let writeResults: [Result]
        }
        guard let response = try? JSONDecoder().decode(Commit.self, from: data),
              let version = response.writeResults.first?.updateTime, !version.isEmpty else { throw CaseServiceIssue.invalidResponse }
        return PrivatePreferencesRecord(uid: latest.uid, version: version, squad: edits,
                                        discoverable: latest.discoverable, acceptsMessages: latest.acceptsMessages)
    }

    private var conflict: CaseServiceIssue {
        .invalidInput("Your squad preferences changed on another device. Reload preferences before saving.")
    }

    private func record(uid: String, data: Data, status: Int) throws -> PrivatePreferencesRecord {
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        guard let doc = try? JSONDecoder().decode(Document.self, from: data),
              !doc.updateTime.isEmpty,
              let personalized = doc.fields["personalized"]?.booleanValue,
              let discoverable = doc.fields["discoverable"]?.booleanValue,
              let acceptsMessages = doc.fields["acceptsMessages"]?.booleanValue,
              doc.fields["favouriteGame"] == nil || doc.fields["favouriteGame"]?.stringValue != nil
        else { throw CaseServiceIssue.invalidResponse }
        return PrivatePreferencesRecord(uid: uid, version: doc.updateTime,
                                        squad: SquadPreferences(personalized: personalized, favouriteGame: doc.fields["favouriteGame"]?.stringValue),
                                        discoverable: discoverable, acceptsMessages: acceptsMessages)
    }
}

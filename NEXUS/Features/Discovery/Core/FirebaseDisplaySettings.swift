import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct AccountDisplaySettings: Equatable {
    enum Appearance: String, CaseIterable { case dark, light, system }
    var appearance = Appearance.dark
    var reduceMotion = false
    var muteClips = true
}

@MainActor
struct FirebaseDisplaySettings {
    struct Saved {
        let uid: String
        let settings: AccountDisplaySettings
        let version: String?
    }
    let account: FirebaseIdentityService

    func load() async throws -> Saved {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let (data, status) = try await account.authorized(URLRequest(url: url(uid)))
        if status == 404 { return Saved(uid: uid, settings: .init(), version: nil) }
        return try record(uid: uid, data: data, status: status)
    }

    func save(_ settings: AccountDisplaySettings, basedOn old: Saved) async throws -> Saved {
        guard account.identity?.userID == old.uid else { throw IdentityIssue.signInAgain }
        let condition: [String:Any] = old.version.map { ["updateTime":$0] } ?? ["exists":false]
        let fields: [String:[String:Any]] = ["appearance":["stringValue":settings.appearance.rawValue],
                                             "reduceMotion":["booleanValue":settings.reduceMotion],
                                             "muteClips":["booleanValue":settings.muteClips]]
        let document = account.configuration.databaseName + "/documents/displaySettings/" + old.uid
        let write: [String:Any] = ["update":["name":document,"fields":fields], "currentDocument":condition]
        var req = URLRequest(url: URL(string: account.configuration.firestoreURL.absoluteString + ":commit")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["writes":[write]])
        let status: Int
        do { (_, status) = try await account.authorized(req) }
        catch {
            guard !Task.isCancelled, account.identity?.userID == old.uid,
                  let confirmed = try? await load(), confirmed.uid == old.uid,
                  confirmed.version != nil, confirmed.settings == settings else { throw error }
            return confirmed
        }
        if [400,409,412].contains(status) {
            let current = try await load()
            if current.uid == old.uid && current.version != nil && current.settings == settings { return current }
            throw CaseServiceIssue.invalidInput("Display settings changed on another device. Reload before saving.")
        }
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        let current = try await load()
        guard current.uid == old.uid, current.version != nil else { throw CaseServiceIssue.unavailable }
        return current
    }

    private func url(_ uid: String) -> URL { account.configuration.firestoreURL.appendingPathComponent("displaySettings/" + uid) }
    private func record(uid: String, data: Data, status: Int) throws -> Saved {
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        struct Document: Decodable {
            struct Field: Decodable { let stringValue: String?; let booleanValue: Bool? }
            let fields: [String:Field]
            let updateTime: String
        }
        let row = try JSONDecoder().decode(Document.self, from: data)
        guard let mode = row.fields["appearance"]?.stringValue.flatMap(AccountDisplaySettings.Appearance.init(rawValue:)),
              let motion = row.fields["reduceMotion"]?.booleanValue, let mute = row.fields["muteClips"]?.booleanValue else {
            throw CaseServiceIssue.invalidResponse
        }
        return Saved(uid: uid, settings: .init(appearance: mode, reduceMotion: motion, muteClips: mute), version: row.updateTime)
    }
}

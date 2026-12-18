import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct GamerCard: Equatable {
    var handle = ""
    var bio = ""
    var rank = "Bronze"
    var language = "English"
    var style = "Casual"
    var avatarJPEG: Data?
}

@MainActor
struct FirebaseGamerCards {
    let account: FirebaseIdentityService

    struct Saved {
        let card: GamerCard
        let version: String
    }

    func read(_ uid: String) async throws -> Saved? {
        guard FirebaseIdentityService.validUID(uid) else { throw CaseServiceIssue.invalidInput("Enter a valid player account ID.") }
        let url = account.configuration.firestoreURL.appendingPathComponent("gamerProfiles").appendingPathComponent(uid)
        let (data, status) = try await account.authorized(URLRequest(url: url))
        if status == 404 { return nil }
        if status == 403 { throw CaseServiceIssue.invalidInput("This player has no shared profile available.") }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        struct Document: Decodable {
            struct Value: Decodable { let stringValue: String?; let bytesValue: Data? }
            let fields: [String: Value]
            let updateTime: String
        }
        guard let doc = try? JSONDecoder().decode(Document.self, from: data),
              let handle = doc.fields["handle"]?.stringValue, let bio = doc.fields["bio"]?.stringValue,
              let rank = doc.fields["rank"]?.stringValue, let language = doc.fields["language"]?.stringValue,
              let style = doc.fields["style"]?.stringValue else { throw CaseServiceIssue.invalidResponse }
        let photo = doc.fields["avatar"]?.bytesValue
        guard doc.fields["avatar"] == nil || photo != nil else { throw CaseServiceIssue.invalidResponse }
        return Saved(card: GamerCard(handle: handle, bio: bio, rank: rank, language: language, style: style,
                                     avatarJPEG: photo), version: doc.updateTime)
    }

    func save(_ input: GamerCard, share: Bool, previous: Saved?, preferences: PrivatePreferencesRecord) async throws {
        guard let uid = account.identity?.userID, preferences.uid == uid else { throw IdentityIssue.signInAgain }
        var card = input
        card.handle = card.handle.trimmingCharacters(in: .whitespacesAndNewlines)
        card.bio = card.bio.trimmingCharacters(in: .whitespacesAndNewlines)
        guard card.handle.range(of: #"^[A-Za-z0-9_]{3,20}\z"#, options: .regularExpression) != nil else {
            throw CaseServiceIssue.invalidInput("Use 3–20 letters, numbers or underscores for your handle.")
        }
        guard card.bio.unicodeScalars.count <= 180 else { throw CaseServiceIssue.invalidInput("Keep your bio to 180 characters.") }
        let root = account.configuration.databaseName + "/documents/"
        let values = ["handle": card.handle, "bio": card.bio, "rank": card.rank, "language": card.language, "style": card.style]
        var fields = values.mapValues { ["stringValue": $0] }
        if let photo = card.avatarJPEG {
            guard photo.count <= 96 * 1024, photo.starts(with: [0xff, 0xd8]) else {
                throw CaseServiceIssue.invalidInput("Choose a smaller profile photo.")
            }
            fields["avatar"] = ["bytesValue": photo.base64EncodedString()]
        }
        let cardVersion: [String: Any] = previous.map { ["updateTime": $0.version] } ?? ["exists": false]
        var writes: [[String: Any]] = [["update": ["name": root + "gamerProfiles/" + uid, "fields": fields],
                                        "currentDocument": cardVersion]]
        // An inbox or match preference may have changed since this profile editor opened.
        let current = try await FirebasePrivatePreferences(account: account).load()
        guard current.uid == uid, account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
        guard current.discoverable == preferences.discoverable || current.discoverable == share else {
            throw CaseServiceIssue.invalidInput("Profile sharing changed on another device. Reload before saving.")
        }
        var privacy: [String: Any] = ["discoverable": ["booleanValue": share]]
        var preferenceWrite: [String: Any] = [:]
        if let version = current.version {
            preferenceWrite["updateMask"] = ["fieldPaths": ["discoverable"]]
            preferenceWrite["currentDocument"] = ["updateTime": version]
        } else {
            privacy["personalized"] = ["booleanValue": current.squad.personalized]
            privacy["acceptsMessages"] = ["booleanValue": current.acceptsMessages]
            preferenceWrite["currentDocument"] = ["exists": false]
        }
        preferenceWrite["update"] = ["name": root + "privatePreferences/" + uid, "fields": privacy]
        writes.append(preferenceWrite)
        let url = URL(string: account.configuration.firestoreURL.absoluteString + ":commit")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["writes": writes])
        let (data, status) = try await account.authorized(request)
        if [400, 409, 412].contains(status) {
            if let latest = try await read(uid), latest.card == card,
               (try await FirebasePrivatePreferences(account: account).load()).discoverable == share { return }
            if [409, 412].contains(status) || String(decoding: data, as: UTF8.self).contains("FAILED_PRECONDITION") {
                throw CaseServiceIssue.invalidInput("Your profile or privacy settings changed. Reload before saving.")
            }
        }
        if status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
    }
}

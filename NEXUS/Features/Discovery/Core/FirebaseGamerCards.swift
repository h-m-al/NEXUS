import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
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
    var featuredGame: String? = nil

    var validHandle: Bool {
        handle.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"^[A-Za-z0-9_]{3,20}\z"#, options: .regularExpression) != nil
    }
}

@MainActor
struct FirebaseGamerCards {
    let account: FirebaseIdentityService

    struct Saved {
        let card: GamerCard
        let version: String
    }

    /// Thread rows, share recipients and contacts never need someone's avatar
    /// bytes or biography. Ask Firestore for a single permitted field.
    func displayHandle(_ uid: String) async throws -> String? {
        guard FirebaseIdentityService.validUID(uid), !ConnectedMessageHistory.Thread.isClosed(uid) else { return nil }
        guard let viewer = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let profile = account.configuration.firestoreURL.appendingPathComponent("gamerProfiles").appendingPathComponent(uid)
        guard var parts = URLComponents(url: profile, resolvingAgainstBaseURL: false) else {
            throw CaseServiceIssue.invalidResponse
        }
        parts.queryItems = [URLQueryItem(name: "mask.fieldPaths", value: "handle")]
        guard let address = parts.url else { throw CaseServiceIssue.invalidResponse }
        try Task.checkCancellation()
        let (data, status) = try await account.authorized(URLRequest(url: address))
        try Task.checkCancellation()
        guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
        if status == 403 || status == 404 { return nil }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        struct Label: Decodable {
            struct Fields: Decodable { struct Value: Decodable { let stringValue: String }; let handle: Value }
            let name: String
            let fields: Fields
        }
        guard let row = try? JSONDecoder().decode(Label.self, from: data),
              row.name == account.configuration.databaseName + "/documents/gamerProfiles/" + uid else {
            throw CaseServiceIssue.invalidResponse
        }
        let text = row.fields.handle.stringValue
        guard GamerCard(handle: text).validHandle, text.count <= 20 else { throw CaseServiceIssue.invalidResponse }
        return text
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
                                     avatarJPEG: photo,
                                     featuredGame: doc.fields["featuredGame"]?.stringValue), version: doc.updateTime)
    }

    func save(_ input: GamerCard, share: Bool, previous: Saved?, preferences: PrivatePreferencesRecord) async throws {
        guard let uid = account.identity?.userID, preferences.uid == uid else { throw IdentityIssue.signInAgain }
        var card = input
        card.handle = card.handle.trimmingCharacters(in: .whitespacesAndNewlines)
        card.bio = card.bio.trimmingCharacters(in: .whitespacesAndNewlines)
        try SharingSafety.check(card.bio)
        guard card.validHandle else {
            throw CaseServiceIssue.invalidInput("Use 3–20 letters, numbers or underscores for your handle.")
        }
        guard card.bio.unicodeScalars.count <= 180 else { throw CaseServiceIssue.invalidInput("Keep your bio to 180 characters.") }
        guard ["Bronze","Silver","Gold","Platinum","Diamond"].contains(card.rank),
              ["Arabic","English","French"].contains(card.language),
              ["Casual","Competitive"].contains(card.style) else {
            throw CaseServiceIssue.invalidInput("Choose an available rank, language and play style.")
        }
        let root = account.configuration.databaseName + "/documents/"
        let values = ["handle": card.handle, "bio": card.bio, "rank": card.rank, "language": card.language, "style": card.style]
        var fields = values.mapValues { ["stringValue": $0] }
        if let game = card.featuredGame {
            guard ["Rocket League","VALORANT","Overwatch 2","Apex Legends","MW4"].contains(game) else {
                throw CaseServiceIssue.invalidInput("Choose one of the available games.")
            }
            fields["featuredGame"] = ["stringValue": game]
        }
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
        let data: Data, status: Int
        do { (data, status) = try await account.authorized(request) }
        catch {
            guard !Task.isCancelled, account.identity?.userID == uid, let stored = try? await read(uid),
                  stored.card == card, let privacy = try? await FirebasePrivatePreferences(account: account).load(),
                  privacy.uid == uid, privacy.version != nil, privacy.discoverable == share else { throw error }
            return
        }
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

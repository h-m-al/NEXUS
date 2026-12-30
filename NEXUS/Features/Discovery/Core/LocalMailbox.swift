import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

nonisolated enum MailPersona: String, Codable, CaseIterable {
    case player, coach

    var peer: MailPersona { self == .player ? .coach : .player }
    var title: String { self == .player ? "Player" : "Coach" }
}

nonisolated struct LocalMessage: Identifiable, Codable, Equatable {
    let id: UUID
    let sender: MailPersona
    let recipient: MailPersona
    let sentAt: Date
    let text: String
    var isRead: Bool
    var readAt: Date? = nil

    func receiptLabel(for viewer: String) -> String? {
        guard viewer == sender.rawValue else { return nil }
        return isRead ? "Read" : "Sent"
    }

    var reportExcerpt: String { String(text.prefix(400)) }

    func reportRequest(reason: String) -> NexusReportRequest {
        .init(kind: .message, subjectID: "dm-" + id.uuidString, reportedUser: sender.rawValue,
              reason: reason, evidence: reportExcerpt)
    }
}

nonisolated struct MailThread {
    let peer: MailPersona
    let messages: [LocalMessage]
    let blockedByViewer: Bool
    let sendingAvailable: Bool

    var unreadCount: Int { messages.lazy.filter { $0.sender == peer && !$0.isRead }.count }

    func matchesSearch(_ query: String) -> Bool {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return search.isEmpty || peer.title.localizedCaseInsensitiveContains(search)
            || messages.contains { $0.text.localizedCaseInsensitiveContains(search) }
    }
}

nonisolated enum SocialError: LocalizedError {
    case invalidPersona, messageLength, receivingUnavailable, corruptRecords
    case unknownHighlight, commentLength, invalidMedia, invalidTitle

    var errorDescription: String? {
        switch self {
        case .invalidPersona: return "Choose a Player or Coach demo to open this workspace."
        case .messageLength: return "Enter a message containing 1–2,000 characters."
        case .receivingUnavailable: return "Messaging is unavailable for this conversation."
        case .corruptRecords: return "The local records could not be read. The saved file has been preserved."
        case .unknownHighlight: return "This highlight is no longer in the local catalogue."
        case .commentLength: return "Enter a comment containing 1–500 characters."
        case .invalidMedia: return "Choose a playable MP4 or MOV up to 3 minutes and 100 MB."
        case .invalidTitle: return "Give the draft a title containing 1–80 characters."
        }
    }
}

nonisolated struct MailArchive: Codable {
    var version = 1
    var messages: [LocalMessage] = []
    // The only available contact for each demo persona is its peer.
    var blockedBy: Set<MailPersona> = []

    func validate() throws {
        guard version == 1, Set(messages.map(\.id)).count == messages.count,
              messages.allSatisfy({
                  $0.sender.peer == $0.recipient && (1...2000).contains($0.text.count)
                  && $0.text == $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
                  && $0.sentAt.timeIntervalSinceReferenceDate.isFinite
                  && ($0.readAt.map { $0.timeIntervalSinceReferenceDate.isFinite } ?? true)
                  && ($0.readAt == nil || $0.isRead)
              }) else { throw SocialError.corruptRecords }
    }
}

// UI operations read and write the local conversation cache. A backend adapter must
// derive its participants from an authenticated session and notify after a synced change.
// An accepted local write conveys no remote delivery or read acknowledgement.
@MainActor
protocol MailboxService {
    var personaID: String { get }
    var changeNotification: Notification.Name { get }
    func thread() throws -> MailThread
    func send(_ text: String) throws
    func markReceivedMessagesRead(visible: Set<UUID>) throws
    func setBlocked(_ blocked: Bool) throws
}

@MainActor
struct LocalMailboxService: MailboxService {
    let personaID: String
    var fileURL: URL?
    var acceptsMessages: (String) throws -> Bool = { _ in true }
    var now: () -> Date = Date.init
    var changeNotification: Notification.Name { .nexusMailboxChanged }

    private func viewer() throws -> MailPersona {
        guard let persona = MailPersona(rawValue: personaID) else { throw SocialError.invalidPersona }
        return persona
    }

    private func storage() throws -> NexusJSONStore<MailArchive> {
        let url = try fileURL ?? NexusFiles.url("direct-messages-v1.json")
        return NexusJSONStore(fileURL: url, seed: { MailArchive() }, validate: { try $0.validate() })
    }

    func thread() throws -> MailThread {
        let actor = try viewer()
        let records = try storage().load()
        let available = records.blockedBy.isEmpty && ((try? acceptsMessages(actor.peer.rawValue)) == true)
        return MailThread(peer: actor.peer, messages: records.messages,
                          blockedByViewer: records.blockedBy.contains(actor), sendingAvailable: available)
    }

    func send(_ text: String) throws {
        let actor = try viewer()
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try SharingSafety.check(body)
        guard (1...2000).contains(body.count) else { throw SocialError.messageLength }
        let store = try storage()
        var records = try store.load()
        guard records.blockedBy.isEmpty, try acceptsMessages(actor.peer.rawValue) else {
            throw SocialError.receivingUnavailable
        }
        // Appending preserves delivery order when the device clock changes.
        records.messages.append(LocalMessage(id: UUID(), sender: actor, recipient: actor.peer,
                                             sentAt: now(), text: body, isRead: false))
        try store.save(records)
        NotificationCenter.default.post(name: .nexusMailboxChanged, object: nil)
    }

    func markReceivedMessagesRead() throws {
        let ids = try thread().messages.map(\.id)
        try markReceivedMessagesRead(visible: Set(ids))
    }

    func markReceivedMessagesRead(visible: Set<UUID>) throws {
        let actor = try viewer()
        let store = try storage()
        var records = try store.load()
        guard records.blockedBy.isEmpty else { return }
        let unread = records.messages.indices.filter {
            records.messages[$0].recipient == actor && !records.messages[$0].isRead && visible.contains(records.messages[$0].id)
        }
        guard !unread.isEmpty else { return }
        let opened = now()
        for index in unread {
            records.messages[index].isRead = true
            records.messages[index].readAt = opened
        }
        try store.save(records)
        NotificationCenter.default.post(name: .nexusMailboxChanged, object: nil)
    }

    func setBlocked(_ blocked: Bool) throws {
        let actor = try viewer()
        let store = try storage()
        var records = try store.load()
        if blocked { records.blockedBy.insert(actor) } else { records.blockedBy.remove(actor) }
        try store.save(records)
        NotificationCenter.default.post(name: .nexusMailboxChanged, object: nil)
    }
}

extension Notification.Name {
    static let nexusMailboxChanged = Notification.Name("NEXUS.mailboxChanged")
}

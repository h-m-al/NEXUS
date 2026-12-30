import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

nonisolated struct HighlightComment: Identifiable, Codable, Equatable {
    let id: UUID
    let highlightID: String
    let author: MailPersona
    let postedAt: Date
    let body: String
}

nonisolated struct HighlightDraft: Codable, Equatable {
    var title: String
    let fileName: String
    let duration: TimeInterval
    let byteCount: Int64

    func validate() throws {
        guard (1...80).contains(title.count),
              title == title.trimmingCharacters(in: .whitespacesAndNewlines) else { throw SocialError.invalidTitle }
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard (1...255).contains(fileName.count), !fileName.contains("/"), !fileName.contains("\\"),
              fileName.rangeOfCharacter(from: .controlCharacters) == nil, ["mp4", "mov"].contains(ext),
              duration.isFinite, duration > 0, duration <= 180,
              (1...100_000_000).contains(byteCount) else { throw SocialError.invalidMedia }
    }
}

// A Cloudinary adapter must obtain a short-lived signed upload from the authenticated backend.
// Local drafts retain file metadata; the upload flow must ask for the file again.
@MainActor
protocol HighlightPublishingService {
    func publish(_ draft: HighlightDraft, selectedFile: URL) async throws -> String
}

nonisolated struct HighlightSocialArchive: Codable {
    var version = 1
    var comments: [HighlightComment] = []
    var drafts: [String: HighlightDraft] = [:]

    func validate() throws {
        guard version == 1, Set(comments.map(\.id)).count == comments.count,
              comments.allSatisfy({
                  !$0.highlightID.isEmpty && (1...500).contains($0.body.count)
                  && $0.body == $0.body.trimmingCharacters(in: .whitespacesAndNewlines)
                  && $0.postedAt.timeIntervalSinceReferenceDate.isFinite
              }), drafts.keys.allSatisfy({ MailPersona(rawValue: $0) != nil }) else {
            throw SocialError.corruptRecords
        }
        for draft in drafts.values { try draft.validate() }
    }
}

@MainActor
struct LocalHighlightDiscussion {
    let personaID: String
    var fileURL: URL?

    private func storage() throws -> NexusJSONStore<HighlightSocialArchive> {
        let url = try fileURL ?? NexusFiles.url("highlight-discussions-v1.json")
        return NexusJSONStore(fileURL: url, seed: { HighlightSocialArchive() }, validate: { try $0.validate() })
    }

    private func author() throws -> MailPersona {
        guard let author = MailPersona(rawValue: personaID) else { throw SocialError.invalidPersona }
        return author
    }

    func comments(for id: String) throws -> [HighlightComment] {
        _ = try author()
        return try storage().load().comments.filter { $0.highlightID == id }
    }

    func post(_ text: String, to id: String) throws {
        let author = try author()
        guard try LocalHighlightRepository().fetchHighlights().contains(where: { $0.id == id }) else {
            throw SocialError.unknownHighlight
        }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try SharingSafety.check(body)
        guard (1...500).contains(body.count) else { throw SocialError.commentLength }
        let store = try storage()
        var records = try store.load()
        records.comments.append(HighlightComment(id: UUID(), highlightID: id, author: author, postedAt: Date(), body: body))
        try store.save(records)
    }

    func draft() throws -> HighlightDraft? {
        _ = try author()
        return try storage().load().drafts[personaID]
    }

    func setDraft(_ draft: HighlightDraft?) throws {
        _ = try author()
        try draft?.validate()
        let store = try storage()
        var records = try store.load()
        records.drafts[personaID] = draft
        try store.save(records)
    }
}

import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

/// Keep search independent of the order of the words. Only fields a reviewer
/// can see in the queue are eligible. Never include reporter IDs or private notes.
nonisolated struct ReviewQuery {
    private struct Term {
        let original: String
        let letters: [UInt8]?
        let hasArabicLetter: Bool

        init(_ text: String, simpleLatin: Bool) {
            original = text
            hasArabicLetter = text.unicodeScalars.contains {
                (0x0627...0x063A).contains($0.value) || (0x0641...0x064A).contains($0.value)
            }
            letters = simpleLatin && text.utf8.count <= 64 && Self.printableASCII(text)
                ? Array(text.lowercased().utf8) : nil
        }

        func matches(_ field: String) -> Bool {
            // An Arabic letter can't occur in an ASCII-only field. Names
            // and words containing Arabic still use localized comparison.
            if hasArabicLetter && Self.printableASCII(field) { return false }
            // Avoid allocating a lowercase copy of every field for each keystroke.
            // All other locales, scripts and long terms retain Foundation matching.
            guard let letters, let first = letters.first, Self.printableASCII(field) else {
                return field.localizedStandardContains(original)
            }
            let hit = field.utf8.withContiguousStorageIfAvailable { bytes in
                guard bytes.count >= letters.count else { return false }
                for index in 0...(bytes.count - letters.count) where Self.fold(bytes[index]) == first {
                    var offset = 1
                    while offset < letters.count && Self.fold(bytes[index + offset]) == letters[offset] {
                        offset += 1
                    }
                    if offset == letters.count { return true }
                }
                return false
            }
            return hit ?? field.localizedStandardContains(original)
        }

        private static func fold(_ byte: UInt8) -> UInt8 {
            (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
        }

        static func printableASCII(_ text: String) -> Bool {
            text.utf8.allSatisfy { (32...126).contains($0) }
        }
    }

    private let words: [Term]

    init(_ text: String) {
        let language = Locale.current.language.languageCode?.identifier
        let simpleLatin = language == "en" || language == "ar"
        var seen = Set<String>()
        var terms = [Term]()
        for part in text.split(whereSeparator: \.isWhitespace) {
            let word = String(part.drop(while: { $0 == "@" || $0 == "#" }))
            guard !word.isEmpty, seen.insert(word).inserted else { continue }
            terms.append(Term(word, simpleLatin: simpleLatin))
        }
        words = terms
    }

    func includes(_ values: @autoclosure () -> [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let fields = values()
        return words.allSatisfy { word in
            fields.contains { word.matches($0) }
        }
    }

    static func reason(_ text: String) -> String? {
        SharingSafety.decisionReason(text)
    }
}

/// The minimum uses Swift Characters. The storage ceiling uses Unicode scalars.
/// Keep the original draft while displaying exactly what the service accepts.
nonisolated struct ReviewReason {
    let trimmed: String
    let accepted: String?

    init(_ draft: String) {
        trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        accepted = ReviewQuery.reason(draft)
    }

    var used: Int { trimmed.unicodeScalars.count }
    var counter: String { "\(used) / 500" }

    var guidance: String {
        if used > 500 {
            return "Over the limit by \(used - 500). Shorten the reason."
        }
        if trimmed.isEmpty { return "Enter 8–500 characters. Outer spaces don’t count." }
        if trimmed.count < 8 {
            let missing = 8 - trimmed.count
            return "Add \(missing) more \(missing == 1 ? "character" : "characters")."
        }
        if accepted == nil {
            return "Use at least four letters or numbers, with two different ones."
        }
        return "Reason ready."
    }
}

/// A confirmation always refers to the exact application the reviewer saw.
/// Consume it before saving, including when the repository rejects a write.
nonisolated struct CoachReviewDraft {
    struct Request: Identifiable {
        let id = UUID()
        let application: CoachApplication
        let decision: CoachVerificationStatus
        let reason: String
    }

    var text = ""
    var confirmation: Request?

    mutating func prepare(_ application: CoachApplication, decision: CoachVerificationStatus) {
        guard confirmation == nil, application.status == .pending, decision != .pending,
              decision != .approved || application.hasEvidence,
              let reason = ReviewQuery.reason(text) else { return }
        confirmation = Request(application: application, decision: decision, reason: reason)
    }

    @MainActor
    @discardableResult
    mutating func submit(_ request: Request, to model: CoachVerificationViewModel) -> Bool {
        guard confirmation?.id == request.id else { return false }
        confirmation = nil
        guard model.application(withID: request.application.id) == request.application,
              ReviewQuery.reason(text) == request.reason else {
            model.errorMessage = "The application or draft changed. Review it again."
            return false
        }
        let saved = model.reviewApplication(withID: request.application.id,
                                            decision: request.decision, note: request.reason)
        if saved { text = "" }
        return saved
    }
}

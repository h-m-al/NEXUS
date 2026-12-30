import Foundation

/// New contributions only. Reports must be able to quote abuse, and older
/// saved conversations must remain readable and reportable. The matching
/// Firestore policy also runs when a client skips local validation.
public nonisolated enum SharingSafety: LocalizedError, Sendable {
    case hiddenControl, externalLink, harmfulRequest

    public var errorDescription: String? {
        switch self {
        case .hiddenControl: "Remove invisible formatting marks, then try again."
        case .externalLink: "Remove external links. Share a NEXUS clip or a room code instead."
        case .harmfulRequest: "Keep the conversation safe. Remove threats or requests for private sign-in details."
        }
    }

    /// Require enough original explanation to distinguish a decision from
    /// empty space, punctuation or a single repeated character.
    public static func decisionReason(_ text: String, limit: Int = 500) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 8, value.unicodeScalars.count <= limit else { return nil }
        let words = value.filter { $0.isLetter || $0.isNumber }
        return words.count >= 4 && Set(words).count >= 2 ? value : nil
    }

    public static func check(_ inputs: String...) throws {
        for value in inputs {
            if value.unicodeScalars.contains(where: { scalar in
                switch scalar.value {
                case 0...8, 11, 12, 14...31, 127, 0x200B, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF: true
                default: false
                }
            }) { throw hiddenControl }
            let text = value.precomposedStringWithCompatibilityMapping.lowercased()
            if text.range(of: #"(?:https?://|www\.|discord\.gg/|t\.me/|javascript:|data:text/html)"#, options: .regularExpression) != nil {
                throw externalLink
            }
            if text.range(of: #"\b(?:(?:send|share|give)\s+(?:(?:me|us)\s+)?(?:your|the)\s+(?:password|passcode|login code|verification code)|(?:kill yourself|i will dox you))\b"#, options: .regularExpression) != nil {
                throw harmfulRequest
            }
        }
    }
}

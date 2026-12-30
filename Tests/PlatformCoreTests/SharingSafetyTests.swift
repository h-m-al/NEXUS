import Testing
@testable import NexusPlatformCore

struct SharingSafetyTests {
    @Test func keepsNaturalLanguageDirectionAndInAppReferences() throws {
        try SharingSafety.check("المنامة · فريق جديد \u{1F1E7}\u{1F1ED}", "GG! \u{1F468}\u{200D}\u{1F467}", "nexus://clip/test", "Never share passwords.", "Rotate left\nThen centre")
    }

    @Test func rejectsExternalLinksSpoofingAndCredentialRequests() {
        for sample in ["Visit\nHTTPS://example.test", "ＷＷＷ．example.test", "discord.gg/example", "javascript:alert"] {
            #expect(throws: SharingSafety.externalLink) { try SharingSafety.check(sample) }
        }
        #expect(throws: SharingSafety.hiddenControl) { try SharingSafety.check("Mixed\u{202E}names") }
        for sample in ["Give us your login code", "SEND\nme your password", "I will dox you"] {
            #expect(throws: SharingSafety.harmfulRequest) { try SharingSafety.check("Good game", sample) }
        }
    }
}

extension SharingSafetyTests {
    @Test func decisionReasonsRespectLanguageAndTheServerLimit() {
        for sample in ["     X       ", "too few", "..............", "      ok        ", "aaaaaab", "aaaaaaaa"] {
            #expect(SharingSafety.decisionReason(sample) == nil)
        }
        #expect(SharingSafety.decisionReason("  راجعت البلاغ  ") == "راجعت البلاغ")
        #expect(SharingSafety.decisionReason("Reviewed the clip") == "Reviewed the clip")
        #expect(SharingSafety.decisionReason(String(repeating: "ab", count: 150), limit: 300) != nil)
        #expect(SharingSafety.decisionReason(String(repeating: "ab", count: 151), limit: 300) == nil)
        #expect(SharingSafety.decisionReason(String(repeating: "\u{1F468}\u{200D}\u{1F467}", count: 170) + " text") == nil)
    }
}

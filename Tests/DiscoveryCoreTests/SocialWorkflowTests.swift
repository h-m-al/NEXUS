import Foundation
import Testing
@testable import NexusDiscoveryCore

@MainActor
private func withSocialArchive(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NexusSocial-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder.appendingPathComponent("records.json"))
}

@MainActor
struct MailboxWorkflowTests {
    @Test func senderSeesReadReceiptOnlyAfterRecipientOpensAndPreservesOriginalTimestamp() throws {
        try withSocialArchive { file in
            var clock = Date(timeIntervalSince1970: 1_765_500_000)
            let player = LocalMailboxService(personaID: "player", fileURL: file, now: { clock })
            let coach = LocalMailboxService(personaID: "coach", fileURL: file, now: { clock })

            try player.send("Review clip 2?")
            let beforeOpen = try #require(player.thread().messages.first)
            #expect(!beforeOpen.isRead)
            #expect(beforeOpen.readAt == nil)
            #expect(beforeOpen.receiptLabel(for: "player") == "Sent")

            clock = clock.addingTimeInterval(60)
            try player.markReceivedMessagesRead()
            #expect(try player.thread().messages.first?.readAt == nil)

            let firstOpenTime = clock.addingTimeInterval(120)
            clock = firstOpenTime
            try coach.markReceivedMessagesRead()

            let afterOpen = try #require(LocalMailboxService(personaID: "player", fileURL: file).thread().messages.first)
            #expect(afterOpen.isRead)
            #expect(afterOpen.readAt == firstOpenTime)
            #expect(afterOpen.receiptLabel(for: "player") == "Read")

            clock = firstOpenTime.addingTimeInterval(300)
            try coach.markReceivedMessagesRead()
            let afterRetry = try #require(player.thread().messages.first)
            #expect(afterRetry.readAt == firstOpenTime)
        }
    }

    @Test func thirdIdentityCannotReadOrAcknowledgeAndLegacyArchiveLoads() throws {
        try withSocialArchive { file in
            let player = LocalMailboxService(personaID: "player", fileURL: file)
            let admin = LocalMailboxService(personaID: "admin", fileURL: file)
            try player.send("Keep private")
            #expect(throws: SocialError.invalidPersona) { _ = try admin.thread() }
            #expect(throws: SocialError.invalidPersona) { try admin.markReceivedMessagesRead() }
            #expect(try player.thread().messages.first?.readAt == nil)

            let legacyJSON = #"{"version":1,"messages":[{"id":"11111111-1111-1111-1111-111111111111","sender":"player","recipient":"coach","sentAt":0,"text":"Legacy message","isRead":true}],"blockedBy":[]}"#
            try Data(legacyJSON.utf8).write(to: file)
            let loaded = try #require(player.thread().messages.first)
            #expect(loaded.text == "Legacy message")
            #expect(loaded.isRead)
            #expect(loaded.readAt == nil)
            #expect(loaded.receiptLabel(for: "player") == "Read")
        }
    }

    @Test func visibleReceiptsDoNotAcknowledgeAnOffscreenMessageOrBlockedContact() throws {
        try withSocialArchive { file in
            let a = LocalMailboxService(personaID: "player", fileURL: file)
            let b = LocalMailboxService(personaID: "coach", fileURL: file)
            try a.send("Earlier")
            try a.send("Visible")
            let rows = try b.thread().messages
            let visible = try #require(rows.last)
            try b.markReceivedMessagesRead(visible: [visible.id])
            #expect(try a.thread().messages.map(\.isRead) == [false, true])
            try a.setBlocked(true)
            try b.markReceivedMessagesRead(visible: Set(rows.map(\.id)))
            #expect(try b.thread().unreadCount == 1)
        }
    }

    @Test func secondPersonaReceivesPersistedMessageAndReadStatus() throws {
        try withSocialArchive { file in
            let player = LocalMailboxService(personaID: "player", fileURL: file)
            let coach = LocalMailboxService(personaID: "coach", fileURL: file)
            try player.send("  Review the back-post route? \n")
            #expect(try player.thread().unreadCount == 0)
            let received = try coach.thread()
            #expect(received.unreadCount == 1)
            #expect(received.messages.first?.text == "Review the back-post route?")
            #expect(received.matchesSearch("  BACK-POST "))
            #expect(!received.matchesSearch("not in the conversation"))
            try player.markReceivedMessagesRead()
            #expect(try coach.thread().unreadCount == 1)
            try coach.markReceivedMessagesRead()
            try coach.send("Yes. Watch the second touch.")
            let reopened = try LocalMailboxService(personaID: "player", fileURL: file).thread()
            #expect(reopened.messages.map(\.sender) == [.player, .coach])
            #expect(reopened.messages.map(\.isRead) == [true, false])
            #expect(reopened.unreadCount == 1)
        }
    }

    @Test func onlyTheRecipientCanAcknowledgeAndTheReceiptSurvivesRelaunch() throws {
        try withSocialArchive { file in
            let player = LocalMailboxService(personaID: "player", fileURL: file)
            let opened = Date(timeIntervalSince1970: 1800000000)
            let coach = LocalMailboxService(personaID: "coach", fileURL: file, now: { opened })
            try player.send("Ready?")
            try player.markReceivedMessagesRead()
            let sent = try #require(player.thread().messages.first)
            #expect(sent.receiptLabel(for: "player") == "Sent" && sent.readAt == nil)
            #expect(sent.receiptLabel(for: "coach") == nil)
            #expect(throws: SocialError.self) { try LocalMailboxService(personaID: "admin", fileURL: file).markReceivedMessagesRead() }
            try coach.setBlocked(true)
            try coach.markReceivedMessagesRead()
            #expect(try player.thread().messages.first?.isRead == false)
            try coach.setBlocked(false)
            try coach.markReceivedMessagesRead()
            try coach.send("Yes")
            let reopened = LocalMailboxService(personaID: "player", fileURL: file)
            let messages = try reopened.thread().messages
            #expect(messages[0].receiptLabel(for: "player") == "Read" && messages[0].readAt == opened)
            #expect(messages[1].receiptLabel(for: "player") == nil && !messages[1].isRead)
            try LocalMailboxService(personaID: "coach", fileURL: file).markReceivedMessagesRead()
            #expect(try reopened.thread().messages[0].readAt == opened)
        }
    }

    @Test func legacyReadMessagesHaveNoInventedReadTime() throws {
        try withSocialArchive { file in
            let player = LocalMailboxService(personaID: "player", fileURL: file)
            try player.send("Existing message")
            var archive = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            var entries = try #require(archive["messages"] as? [[String: Any]])
            entries[0]["isRead"] = true
            entries[0].removeValue(forKey: "readAt")
            archive["messages"] = entries
            try JSONSerialization.data(withJSONObject: archive).write(to: file)
            let preserved = try #require(player.thread().messages.first)
            #expect(preserved.readAt == nil && preserved.receiptLabel(for: "player") == "Read")
        }
    }

    @Test func reciprocalBlockingAndIndependentUnblock() throws {
        try withSocialArchive { file in
            let player = LocalMailboxService(personaID: "player", fileURL: file)
            let coach = LocalMailboxService(personaID: "coach", fileURL: file)
            try player.send("Before block")
            try coach.setBlocked(true)
            try player.setBlocked(true)
            try player.setBlocked(false)
            #expect(throws: SocialError.self) { try player.send("Ignored") }
            #expect(throws: SocialError.self) { try coach.send("Ignored") }
            #expect(try player.thread().messages.count == 1)
            #expect(try !player.thread().blockedByViewer)
            #expect(try coach.thread().blockedByViewer)
            try coach.setBlocked(false)
            try player.send("After unblock")
            #expect(try coach.thread().messages.last?.text == "After unblock")
        }
    }

    @Test func permissionIsCheckedAtSendAndDenyDoesNotEraseHistory() throws {
        try withSocialArchive { file in
            var allow = true
            let player = LocalMailboxService(personaID: "player", fileURL: file, acceptsMessages: { recipient in
                #expect(recipient == "coach")
                return allow
            })
            try player.send("Existing")
            allow = false
            let before = try Data(contentsOf: file)
            #expect(throws: SocialError.self) { try player.send("Denied") }
            let brokenPrivacy = LocalMailboxService(personaID: "player", fileURL: file, acceptsMessages: { _ in
                throw CocoaError(.fileReadUnknown)
            })
            #expect(try !brokenPrivacy.thread().sendingAvailable)
            #expect(try brokenPrivacy.thread().messages.count == 1)
            #expect(throws: (any Error).self) { try brokenPrivacy.send("Denied") }
            #expect(try Data(contentsOf: file) == before)
        }
    }

    @Test func unavailableActorAndInvalidMessageCannotWrite() throws {
        try withSocialArchive { file in
            let admin = LocalMailboxService(personaID: "admin", fileURL: file)
            #expect(throws: SocialError.self) { _ = try admin.thread() }
            #expect(throws: SocialError.self) { try admin.send("Outside this mailbox") }
            let player = LocalMailboxService(personaID: "player", fileURL: file)
            for invalid in [" \n ", String(repeating: "x", count: 2001)] {
                #expect(throws: SocialError.self) { try player.send(invalid) }
            }
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test func corruptOrUnsupportedArchiveIsPreservedOnWrite() throws {
        try withSocialArchive { file in
            let player = LocalMailboxService(personaID: "player", fileURL: file)
            try player.send("Create folder")
            for invalid in [Data("damaged".utf8), Data(#"{"version":99,"messages":[],"blockedBy":[]}"#.utf8)] {
                try invalid.write(to: file)
                #expect(throws: (any Error).self) { try player.send("Keep history") }
                #expect(try Data(contentsOf: file) == invalid)
            }
        }
    }
}

@MainActor
struct HighlightSocialTests {
    @Test func commentsAreSharedOnlyWithTheirHighlight() throws {
        try withSocialArchive { file in
            let player = LocalHighlightDiscussion(personaID: "player", fileURL: file)
            let coach = LocalHighlightDiscussion(personaID: "coach", fileURL: file)
            try player.post("  Clean pass  ", to: "rl-backboard")
            try coach.post("Agreed", to: "rl-backboard")
            let saved = try player.comments(for: "rl-backboard")
            #expect(saved.map(\.body) == ["Clean pass", "Agreed"])
            #expect(saved.map(\.author) == [.player, .coach])
            #expect(try coach.comments(for: "apex-ring").isEmpty)
            let before = try Data(contentsOf: file)
            #expect(throws: SocialError.self) { try coach.post("x", to: "missing") }
            #expect(throws: SocialError.self) { try player.post(" ", to: "rl-backboard") }
            #expect(throws: SocialError.self) { try player.post(String(repeating: "x", count: 501), to: "rl-backboard") }
            #expect(try Data(contentsOf: file) == before)
        }
    }

    @Test func draftMetadataIsPrivateValidatedAndRemovable() throws {
        try withSocialArchive { file in
            let player = LocalHighlightDiscussion(personaID: "player", fileURL: file)
            let coach = LocalHighlightDiscussion(personaID: "coach", fileURL: file)
            let draft = HighlightDraft(title: "Retake", fileName: "round.mov", duration: 180, byteCount: 100_000_000)
            try player.setDraft(draft)
            try coach.post("One more angle", to: "val-retake")
            #expect(try coach.draft() == nil)
            #expect(try player.draft() == draft)
            let before = try Data(contentsOf: file)
            for invalid in [
                HighlightDraft(title: " ", fileName: "clip.mov", duration: 4, byteCount: 120),
                HighlightDraft(title: "x", fileName: "../clip.mov", duration: 4, byteCount: 120),
                HighlightDraft(title: "x", fileName: "clip.txt", duration: 4, byteCount: 120),
                HighlightDraft(title: "x", fileName: "clip.mov", duration: .infinity, byteCount: 120),
                HighlightDraft(title: "x", fileName: "clip.mov", duration: 181, byteCount: 120),
                HighlightDraft(title: "x", fileName: "clip.mp4", duration: 5, byteCount: 100_000_001)
            ] { #expect(throws: SocialError.self) { try player.setDraft(invalid) } }
            #expect(try Data(contentsOf: file) == before)
            try player.setDraft(nil)
            #expect(try player.draft() == nil)
            #expect(try coach.comments(for: "val-retake").count == 1)
        }
    }

    @Test func explainableRankingRespondsToReactionsAndOptOut() throws {
        let suite = "NexusRank-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = HighlightFeedViewModel(personaID: "player", store: LocalHighlightInteractionStore(defaults: defaults))
        model.load()
        model.toggle(.save, id: "apex-ring")
        let policy = model.ranked(preferences: .init(games: ["VALORANT"]), savedOnly: false)
        #expect(policy.map(\.entry.id) == ["val-retake", "apex-ring", "rl-backboard", "ow-peel"])
        #expect(policy[0].match.score == 4)
        #expect(policy[1].match.reasons == ["Liked or bookmarked game"])
        let off = model.ranked(preferences: .init(enabled: false, games: ["VALORANT"]), savedOnly: false)
        #expect(off.map(\.entry.id) == model.highlights.map(\.id))
        #expect(off.allSatisfy { $0.match.reasons.isEmpty })
        #expect(model.ranked(preferences: .init(), savedOnly: true).map(\.entry.id) == ["apex-ring"])
    }
}

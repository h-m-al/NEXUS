import Foundation
import Testing
@testable import NEXUSModerationCore

@MainActor
private final class ApplicationStore: CoachVerificationRepository {
    enum Failure: Error { case write }
    var records = CoachVerificationSampleData.applications()
    var rejectWrites = false
    var writes = 0
    func loadApplications() throws -> [CoachApplication] { records }
    func saveApplications(_ applications: [CoachApplication]) throws {
        if rejectWrites { throw Failure.write }
        records = applications
        writes += 1
    }
}

@MainActor
struct F08ReviewTests {
    @Test func phantomRejectionSurvivesConfirmationCancelAndReload() throws {
        let store = ApplicationStore()
        let model = CoachVerificationViewModel(repository: store)
        model.loadIfNeeded()
        let item = try #require(model.application(withID: "NXC-1001"))
        #expect(item.displayName == "Phantom" && item.status == .pending)
        var draft = CoachReviewDraft(text: "Bad")
        draft.prepare(item, decision: .rejected)
        #expect(draft.confirmation == nil && store.writes == 0)
        let explanation = "Describe how you teach the skills in your coaching plan."
        draft.text = explanation
        draft.prepare(item, decision: .rejected)
        let first = try #require(draft.confirmation)
        #expect(first.reason == explanation && first.application.id == item.id)
        draft.confirmation = nil
        #expect(draft.text == explanation && store.writes == 0)
        draft.prepare(item, decision: .rejected)
        let next = try #require(draft.confirmation)
        #expect(first.id != next.id && next.reason == explanation)
        let saved = draft.submit(next, to: model)
        #expect(saved && store.writes == 1)
        let reopened = CoachVerificationViewModel(repository: store)
        reopened.loadIfNeeded()
        let recorded = try #require(reopened.application(withID: item.id))
        #expect(recorded.reviewNote == explanation && recorded.status == .rejected)
    }

    @Test func trimmedReasonMatchesSubmissionAndLimits() {
        let full = String(repeating: "ab", count: 250)
        for value in ["", " \n\t ", "Bad", "abcdefg", " 1234567 ", full + "x", "........", "aaaaaaaa",
                      "ab......", String(repeating: "👍🏽", count: 247) + "abcd1234"] {
            #expect(ReviewReason(value).accepted == nil)
        }
        for value in ["abcd1234", "  abcd1234\n", "نقص الخبرة", "Thanks!🌟", full, "  " + full + "\n"] {
            #expect(ReviewReason(value).accepted == value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        #expect(ReviewReason(" Bad  ").guidance == "Add 5 more characters.")
        #expect(ReviewReason("abcdefg").guidance == "Add 1 more character.")
        #expect(ReviewReason("abcd123👍🏽").used == 9)
        #expect(ReviewReason("abcd123👍🏽").accepted != nil)
        #expect(ReviewReason("abcd12👍🏽").accepted == nil)
        #expect(ReviewReason(full + "a").used == 501)
    }

    @Test func cancelFailureRetryAndRepeatedConfirmationRetainTheSameCase() throws {
        for outcome in [CoachVerificationStatus.approved, .rejected] {
            let store = ApplicationStore()
            let before = store.records
            let instant = Date()
            let model = CoachVerificationViewModel(repository: store, now: { instant })
            model.loadIfNeeded()
            let item = try #require(before.first { $0.status == .pending && $0.hasEvidence })
            let waiting = before.filter { $0.status == .pending }.count
            model.filter = .pending
            var draft = CoachReviewDraft()
            draft.text = String(repeating: "ab", count: 250) + "c"
            draft.prepare(item, decision: outcome)
            #expect(draft.confirmation == nil && store.writes == 0)
            let text = "  Explain the competitive coaching experience.  "
            draft.text = text
            draft.prepare(item, decision: outcome)
            let cancelled = try #require(draft.confirmation)
            draft.confirmation = nil
            let afterCancel = draft.submit(cancelled, to: model)
            #expect(!afterCancel && draft.text == text && store.records == before)
            #expect(model.visibleApplications.count == waiting)
            store.rejectWrites = true
            draft.prepare(item, decision: outcome)
            let failed = try #require(draft.confirmation)
            let first = draft.submit(failed, to: model)
            #expect(!first && model.errorMessage != nil && draft.text == text)
            #expect(model.visibleApplications.count == waiting && store.records == before)
            store.rejectWrites = false
            draft.prepare(item, decision: outcome)
            let request = try #require(draft.confirmation)
            draft.prepare(item, decision: outcome)
            #expect(draft.confirmation?.id == request.id)
            let saved = draft.submit(request, to: model)
            let duplicate = draft.submit(request, to: model)
            #expect(saved && !duplicate && store.writes == 1 && draft.text.isEmpty)
            #expect(model.visibleApplications.count == waiting - 1)
            #expect(!model.visibleApplications.contains { $0.id == item.id })
            let reread = CoachVerificationViewModel(repository: store)
            reread.loadIfNeeded()
            let recorded = try #require(reread.application(withID: item.id))
            #expect(recorded.status == outcome && recorded.reviewedAt == instant)
            #expect(recorded.reviewedBy == "admin" && recorded.reviewNote == request.reason)
            #expect(store.records.filter { $0.id != item.id } == before.filter { $0.id != item.id })
        }
    }

    @Test func revokedAccessAndStaleConfirmationDoNotWrite() throws {
        let store = ApplicationStore()
        var access = true
        let model = CoachVerificationViewModel(repository: store, allowsReview: { access })
        model.loadIfNeeded()
        let item = try #require(model.visibleApplications.first { $0.status == .pending })
        var draft = CoachReviewDraft(text: "Missing details about teaching.")
        draft.prepare(item, decision: .rejected)
        let first = try #require(draft.confirmation)
        draft.text = "Changed explanation."
        let obsolete = draft.submit(first, to: model)
        #expect(!obsolete && store.writes == 0)
        draft.prepare(item, decision: .rejected)
        let second = try #require(draft.confirmation)
        access = false
        let refused = draft.submit(second, to: model)
        #expect(!refused && store.writes == 0 && model.visibleApplications.isEmpty)
    }

    @Test func filtersAreDistinctFromSortAndLastRecordRemainsReachable() throws {
        let store = ApplicationStore()
        let model = CoachVerificationViewModel(repository: store)
        model.loadIfNeeded()
        let original = model.visibleApplications
        let last = try #require(original.last)
        model.oldestFirst = true
        #expect(!model.hasFilters && model.visibleApplications.first == last)
        model.filter = last.status == .approved ? .approved : .pending
        model.searchText = last.id + " " + last.game
        #expect(model.hasFilters && model.visibleApplications == [last])
        model.searchText = "not-a-real-application"
        #expect(model.visibleApplications.isEmpty)
        model.clearFilters()
        #expect(model.visibleApplications == original && !model.hasFilters)
    }

    @Test func onlySubmittedClipsCarryACatalogReference() throws {
        let samples = ModerationSampleData.reports()
        var clip = try #require(samples.first { $0.kind == .clip })
        var message = try #require(samples.first { $0.kind == .comment })
        #expect(clip.catalogSubject == nil)
        clip.subjectID = "rl-backboard"
        #expect(clip.catalogSubject == nil)
        clip.submittedBy = "player"
        message.submittedBy = "coach"
        message.subjectID = clip.subjectID
        #expect(clip.catalogSubject == "rl-backboard" && message.catalogSubject == nil)
    }
}

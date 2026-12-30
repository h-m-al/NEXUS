import Foundation
import Testing
@testable import NEXUSModerationCore

@MainActor struct StudioReviewTests {
    @Test func searchMatchesStandardLocalizedResultsAcrossRealisticFieldBoundaries() {
        let samples = [
            ["NXR-1043", "Voice lounge", "Pilot 7", "Pending"],
            ["NXC-2207", "Café", "Élodie", "New application"],
            ["NXR-5544", "قناة الفريق", "لاعب", "بلاغ"],
            ["NXC-0001", "İpek", "Gamer_01", "Can’t load"],
            ["NXR_3001", "Play #1", "Bahrain", "Needs review"]
        ]
        let queries = ["", "#", "PENDING", "@pilot #1043", "lounge @7 7", "7 VoIcE", "لاعب بلاغ",
                       "بلاغ قناة", "Cafe", "Elodie", "#nxc-000", "ipek", "play #1", "No match",
                       "_30", "##004", "cafe\u{301}", "AHR", "@NXC", "é", "00-1", "1 @gamer_01", "1Player",
                       Array(repeating: "PENDING", count: 150).joined(separator: " ")]
        for query in queries {
            let matcher = ReviewQuery(query)
            let words = query.split(whereSeparator: \.isWhitespace)
                .map { String($0.drop(while: { $0 == "@" || $0 == "#" })) }.filter { !$0.isEmpty }
            for row in samples {
                let reference = words.allSatisfy { token in row.contains { $0.localizedStandardContains(token) } }
                #expect(matcher.includes(row) == reference)
            }
        }
    }

    @Test func matchAtTheLastByteAndLongTermsPreserveExactBoundaries() {
        for count in [1, 2, 7, 15, 16, 63, 64, 65, 250] {
            let token = String(repeating: "a", count: count - 1) + "Z"
            let lower = token.lowercased()
            let query = ReviewQuery(token)
            let fields = ["", "x", lower, "case-" + lower, lower + "9", String(lower.dropLast()),
                          "نادي " + lower, "١٠", "b" + lower + "x", "a-z", "Équipe", "محادثة"]
            for value in fields {
                let expected = value.localizedStandardContains(token)
                #expect(query.includes([value]) == expected)
            }
        }
    }

    @Test func unfilteredQueriesDoNotAccessRowDetails() {
        var calls = 0
        func fields() -> [String] { calls += 1; return ["voice", "pending"] }
        let unfiltered = ReviewQuery(" @ ## ").includes(fields())
        #expect(unfiltered && calls == 0)
        let filtered = ReviewQuery("pending voice voice").includes(fields())
        #expect(filtered && calls == 1)
        #expect(!ReviewQuery("voicepending").includes(fields()))
    }

    @Test func firstPositionTokenSearchPriorityHistoryAndClear() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repo = LocalModerationRepository(fileURL: url)
        let model = ModerationViewModel(repository: repo)
        model.loadIfNeeded()
        #expect(ReportFilter.allCases.first == .all && ModerationCategory.allCases.first == .all)
        #expect(!model.hasFilters && model.visibleReports.count == model.totalCount)
        let initial = model.visibleReports.map(\.id)
        model.oldestFirst = true
        #expect(model.visibleReports.map(\.id) == Array(initial.reversed()))
        model.category = .clips
        model.searchText = "#1043 @demo_PLAYER02 spam"
        #expect(model.visibleReports.map(\.id) == ["NXR-1043"])
        model.priorityOnly = true
        #expect(model.visibleReports.isEmpty)
        model.clearFilters()
        #expect(!model.hasFilters && model.visibleReports.map(\.id) == initial)
        model.priorityOnly = true
        #expect(model.visibleReports.count == model.highPriorityCount && model.highPriorityCount > 0)
        model.searchText = "Repeated personal remarks"
        #expect(model.visibleReports.isEmpty)
        model.endReviewSession()
        #expect(!model.hasFilters && model.visibleReports.isEmpty)
    }

    @Test func changedPendingCaseRequiresAnotherReviewAndAnExplanation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repo = LocalModerationRepository(fileURL: url)
        let model = ModerationViewModel(repository: repo)
        model.loadIfNeeded()
        let id = "NXR-1042"
        for reason in ["", " x ", "........", "eeeeeeeee", String(repeating: "ab", count: 251)] {
            #expect(!model.dismissReport(withID: id, reason: reason))
        }
        var fresh = try repo.loadReports()
        let i = try #require(fresh.firstIndex { $0.id == id })
        #expect(fresh[i].status == .pending && fresh[i].decisionReason == nil)
        fresh[i].subjectID = "changed"
        try repo.saveReports(fresh)
        let reason = "Evidence was incomplete"
        #expect(!model.dismissReport(withID: id, reason: reason))
        #expect(model.report(withID: id)?.subjectID == "changed")
        #expect(try repo.loadReports()[i].status == .pending)
        #expect(model.dismissReport(withID: id, reason: " \(reason) "))
        #expect(try repo.loadReports()[i].decisionReason == reason)
        #expect(!model.banPlayer(withID: id, reason: "Another decision"))
    }

    @Test func verificationCannotApproveMissingProofOrStaleCredential() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repo = LocalCoachVerificationRepository(fileURL: url)
        let model = CoachVerificationViewModel(repository: repo)
        model.loadIfNeeded()
        #expect(CoachVerificationFilter.allCases.first == .all && !model.hasFilters)
        model.searchText = "@demo_phantom Valorant"
        model.oldestFirst = true
        #expect(model.visibleApplications.map(\.id) == ["NXC-1001"])
        let entry = try #require(model.visibleApplications.first)
        let note = "Missing tournament records"
        #expect(!model.approveApplication(withID: entry.id, note: ""))
        let updated = CoachApplication(id: entry.id, displayName: entry.displayName, username: entry.username,
                                       game: entry.game, rank: entry.rank, yearsOfExperience: entry.yearsOfExperience,
                                       biography: entry.biography, credentials: " \n ", submittedAt: entry.submittedAt,
                                       status: .pending)
        try repo.saveApplications([updated])
        #expect(!model.rejectApplication(withID: entry.id, reason: note))
        #expect(!model.approveApplication(withID: entry.id, note: "Checked submitted record"))
        #expect(!model.rejectApplication(withID: entry.id, reason: "  ?  "))
        #expect(try repo.loadApplications() == [updated])
        #expect(model.rejectApplication(withID: entry.id, reason: note))
        #expect(try repo.loadApplications()[0].reviewNote == note)
        model.clearFilters()
        #expect(!model.hasFilters && model.visibleApplications.count == 1)
    }
}

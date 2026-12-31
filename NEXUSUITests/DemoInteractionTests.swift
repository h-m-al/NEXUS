import CoreGraphics
import UIKit
import XCTest

final class DemoInteractionTests: XCTestCase {
    // Do not dump the view tree. A mistaken Run configuration could contain account data.
    @MainActor
    private func demoEntry(in app: XCUIApplication, file: StaticString = #filePath,
                           line: UInt = #line) -> XCUIElement {
        let button = app.buttons["demo.explore"]
        guard button.waitForExistence(timeout: 6) else {
            let refusal = app.descendants(matching: .any)
                .matching(identifier: "launch.configurationUnavailable").firstMatch
            let reason = refusal.exists ? "configuration refused" :
                (app.buttons["auth.submit"].exists ? "connected login" : "offline landing absent")
            XCTFail("Demo setup failed (\(reason)). Use the NEXUS scheme Test action on a simulator.", file: file, line: line)
            return button
        }
        XCTAssertEqual(button.label, "Explore the local demo", file: file, line: line)
        XCTAssertFalse(app.buttons["auth.submit"].exists, "Unexpected connected sign-in", file: file, line: line)
        return button
    }

    @MainActor
    func testDemoRolesAndModerationNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NEXUS_DEMO_TEST_RUN"] = UUID().uuidString
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // The local entry must never be offered by the hosted sign-in screen.
        let demo = demoEntry(in: app)
        tap(demo, in: app)
        let entryHeading = app.staticTexts["Try NEXUS offline"]
        reveal(entryHeading, in: app)
        XCTAssertTrue(app.navigationBars.firstMatch.exists)
        capture("demo-access", in: app)
        let player = app.buttons["demo.role.player"]
        let coach = app.buttons["demo.role.coach"]
        let admin = app.buttons["demo.role.admin"]
        selected(player)
        tap(coach, in: app)
        selected(coach)
        tap(player, in: app, searchingUp: true)
        selected(player)
        tap(admin, in: app)
        selected(admin)
        tap(player, in: app, searchingUp: true)
        selected(player)
        tap(app.buttons["demo.fill"], in: app)
        tap(app.buttons["demo.enter"], in: app)

        let tabs = app.tabBars
        XCTAssertTrue(tabs.buttons["Reels"].waitForExistence(timeout: 10))
        selected(tabs.buttons["Reels"])
        tap(tabs.buttons["Profile"], in: app)
        tap(app.buttons["demo.switchRole"], in: app)
        selected(player)
        tap(admin, in: app)
        XCTAssertTrue(tabs.buttons["Reports"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Reports"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs.buttons["Reports"].isSelected)
        let all = app.buttons["moderation.category.All"]
        let clips = app.buttons["moderation.category.Clips"]
        reveal(all, in: app)
        selected(all)
        XCTAssertTrue(clips.waitForExistence(timeout: 5))
        XCTAssertLessThan(all.frame.minX, clips.frame.minX, "All must lead the English queue")
        capture("admin-all", in: app)

        // Compare the position of a real list element to catch a drag intercepted by a row.
        let initialY = all.frame.midY
        let reportX = paneX(in: app, near: all)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: reportX, dy: 0.78))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: reportX, dy: 0.27))
        start.press(forDuration: 0.08, thenDragTo: end)
        XCTAssertTrue(!all.exists || all.frame.midY < initialY - 20, "The report list did not scroll")
        tap(clips, in: app, searchingUp: true)
        selected(clips)
        let clipReport = app.descendants(matching: .any).matching(identifier: "report.NXR-1043").firstMatch
        reveal(clipReport, in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "report.NXR-1042").firstMatch.exists, "A comment remained in the clips filter")
        clipReport.tap()
        XCTAssertTrue(app.navigationBars["Review report"].waitForExistence(timeout: 5))
        capture("admin-review", in: app)

        let reason = app.descendants(matching: .any).matching(identifier: "moderation.reason").firstMatch
        let dismiss = app.buttons["moderation.dismissButton"]
        reveal(dismiss, in: app, needsHit: false)
        XCTAssertFalse(dismiss.isEnabled, "A decision needs a reason")
        tap(reason, in: app, searchingUp: true)
        reason.typeText("The supplied sample does not establish a duplicate.")
        if app.buttons["moderation.keyboardDone"].isHittable { app.buttons["moderation.keyboardDone"].tap() }
        reveal(dismiss, in: app)
        XCTAssertTrue(dismiss.wait(for: \.isEnabled, toEqual: true, timeout: 5))

        tap(dismiss, in: app)
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        // UIKit may expose an alert action by its title instead of its identifier.
        let confirmation = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "moderation.confirmDismissal", "Dismiss report"
        ))
        XCTAssertTrue(confirmation.allElementsBoundByIndex.contains { $0.isHittable })
        capture("admin-confirmation", in: app)
        tap(cancel, in: app)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(dismiss.exists && dismiss.isEnabled, "Cancel must leave the pending report actionable")

        tabs.buttons["Verify"].tap()
        XCTAssertTrue(app.navigationBars["Verification"].waitForExistence(timeout: 5))
        tap(app.descendants(matching: .any).matching(identifier: "coach.application.NXC-1001").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Review coach"].waitForExistence(timeout: 5))
        let approve = app.buttons["coach.approve"]
        let reject = app.buttons["coach.reject"]
        reveal(approve, in: app, needsHit: false)
        XCTAssertFalse(approve.isEnabled, "Approval needs a reason")
        reveal(reject, in: app, needsHit: false)
        XCTAssertFalse(reject.isEnabled, "Reject requires an explanation")
        let field = app.descendants(matching: .any).matching(identifier: "coach.rejectionReason").firstMatch
        tap(field, in: app, searchingUp: true)
        field.typeText("Please provide dated evidence of your current rank.")
        if app.buttons["coach.keyboardDone"].isHittable { app.buttons["coach.keyboardDone"].tap() }
        reveal(approve, in: app)
        XCTAssertTrue(approve.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        reveal(reject, in: app)
        XCTAssertTrue(reject.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        capture("admin-verification", in: app)
        tap(tabs.buttons["Reports"], in: app)
        selected(tabs.buttons["Reports"])
        XCTAssertTrue(app.navigationBars["Review report"].waitForExistence(timeout: 6))
        reveal(dismiss, in: app)
        XCTAssertTrue(dismiss.isEnabled, "The pending reason was lost when returning from Verify")
        if app.navigationBars["Reports"].exists && clips.exists { selected(clips) }
        tabs.buttons["Profile"].tap()
        XCTAssertTrue(app.navigationBars["Admin profile"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["demo.profile.myReports"].exists)
        XCTAssertFalse(tabs.buttons["Play"].exists)
        XCTAssertFalse(tabs.buttons["Inbox"].exists)
        app.buttons["demo.switchRole"].tap()
        selected(admin)
        tap(coach, in: app)
        let studio = tabs.buttons["Studio"]
        XCTAssertTrue(studio.waitForExistence(timeout: 5))
        selected(studio)
        capture("coach-studio", in: app)
        XCTAssertFalse(tabs.buttons["Reports"].exists)
        XCTAssertFalse(tabs.buttons["Verify"].exists)
        tap(tabs.buttons["Profile"], in: app)
        XCTAssertTrue(app.navigationBars["Coach profile"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["demo.profile.myReports"].waitForExistence(timeout: 5))
        tap(app.buttons["demo.switchRole"], in: app)
        tap(player, in: app)
        selected(tabs.buttons["Reels"])
        tap(tabs.buttons["Profile"], in: app)
        XCTAssertTrue(app.navigationBars["Player profile"].waitForExistence(timeout: 5))
        XCTAssertFalse(tabs.buttons["Studio"].exists)
        XCTAssertFalse(tabs.buttons["Reports"].exists)
        XCTAssertFalse(app.buttons["demo.enter"].exists)
    }

    @MainActor
    func testAccessibleDemoEntryAndRoleTargets() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NEXUS_DEMO_TEST_RUN"] = UUID().uuidString
        let settings = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-UIPreferredContentSizeCategoryName"]
        app.launchArguments = settings + [UIContentSizeCategory.large.rawValue]
        app.launch()
        let welcome = app.staticTexts["Welcome back"]
        reveal(welcome, in: app)
        let standardHeight = welcome.frame.height
        XCTAssertGreaterThan(standardHeight, 0)
        capture("launch-offline", in: app)
        app.terminate()

        app.launchArguments = settings + [UIContentSizeCategory.accessibilityExtraExtraLarge.rawValue]
        app.launch()
        reveal(welcome, in: app)
        XCTAssertGreaterThan(welcome.frame.height, standardHeight + 8,
                             "The accessibility size must actually reach the app")
        let explore = demoEntry(in: app)
        tap(explore, in: app)
        let back = app.navigationBars.firstMatch.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(back.isHittable)
        let wordmark = app.staticTexts["NEXUS"]
        XCTAssertTrue(wordmark.waitForExistence(timeout: 6))
        XCTAssertGreaterThanOrEqual(wordmark.frame.minY, back.frame.maxY)
        capture("large-entry", in: app)
        tap(back, in: app)
        XCTAssertTrue(welcome.waitForExistence(timeout: 6))
        tap(explore, in: app)
        let player = app.buttons["demo.role.player"]
        let coach = app.buttons["demo.role.coach"]
        selected(player)
        // Tap the visible centre, then both edges of the actual button label.
        // Only the selected trait on the intended row counts as a successful tap.
        for x: CGFloat in [0.5, 0.06, 0.94] {
            for target in [coach, player] {
                reveal(target, in: app, searchingUp: target.identifier == "demo.role.player")
                let frame = target.frame
                XCTAssertGreaterThanOrEqual(frame.height, 44)
                XCTAssertGreaterThanOrEqual(frame.width, 44)
                XCTAssertTrue(target.isHittable)
                let point = target.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5))
                XCTAssertTrue(app.frame.contains(point.screenPoint))
                XCTAssertGreaterThan(point.screenPoint.y, back.frame.maxY)
                point.tap()
                selected(target)
            }
        }
        tap(app.buttons["demo.fill"], in: app)
        tap(app.buttons["demo.enter"], in: app)
        selected(app.tabBars.buttons["Reels"])
    }

    #if NEXUS_AUDIT_QA
    /// Separate Mac audit run. Fail on every reported issue, including those
    /// produced by a native control. Never turn unreviewed results into passes.
    @MainActor
    func testAccessibilityAcrossEntryReelsEmptySavedAndAdmin() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NEXUS_DEMO_TEST_RUN"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        // A partial, synthetic setting must not take a private rehearsal
        // into a hosted service or silently display a saved local role.
        app.launchEnvironment["NEXUS_FIREBASE_PROJECT_ID"] = "invalid-rehearsal"
        let baseArguments = app.launchArguments
        app.launchArguments = baseArguments + ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue]
        app.launch()
        let refusal = app.descendants(matching: .any)
            .matching(identifier: "launch.configurationUnavailable").firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8))
        XCTAssertTrue(refusal.frame.intersects(app.frame))
        XCTAssertTrue(refusal.label.contains("Account setup unavailable"))
        XCTAssertFalse(app.buttons["demo.explore"].exists)
        XCTAssertFalse(app.buttons["Explore the local demo"].exists)
        XCTAssertFalse(app.buttons["auth.submit"].exists)
        print("NEXUS_STAGE AUDIT_SETUP")
        try app.performAccessibilityAudit()
        let guidance = app.staticTexts["launch.configurationGuidance"]
        XCTAssertTrue(guidance.waitForExistence(timeout: 5))
        XCTAssertTrue(guidance.label.contains("Hosted.xcconfig"))
        let standardTitleHeight = refusal.frame.height
        let standardBodyHeight = guidance.frame.height
        XCTAssertGreaterThan(standardTitleHeight, 0)
        XCTAssertGreaterThan(standardBodyHeight, 0)
        app.terminate()
        app.launchArguments = baseArguments + ["-UIPreferredContentSizeCategoryName",
                                               UIContentSizeCategory.accessibilityExtraExtraLarge.rawValue]
        app.launch()
        XCTAssertTrue(refusal.waitForExistence(timeout: 8))
        XCTAssertTrue(guidance.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(refusal.frame.height, standardTitleHeight)
        XCTAssertGreaterThan(guidance.frame.height, standardBodyHeight)
        XCTAssertTrue(guidance.label.contains("NEXUS-Class.xcodeproj"))
        XCTAssertFalse(app.buttons["auth.submit"].exists)
        XCTAssertFalse(app.buttons["demo.explore"].exists)
        app.terminate()
        app.launchArguments = baseArguments
        app.launchEnvironment.removeValue(forKey: "NEXUS_FIREBASE_PROJECT_ID")

        app.launch()
        let demo = demoEntry(in: app)
        reveal(demo, in: app)
        print("NEXUS_STAGE AUDIT_ENTRY")
        try app.performAccessibilityAudit()
        tap(demo, in: app)
        selected(app.buttons["demo.role.player"])
        print("NEXUS_STAGE AUDIT_ROLES")
        try app.performAccessibilityAudit()
        tap(app.buttons["demo.fill"], in: app)
        tap(app.buttons["demo.enter"], in: app)
        selected(app.tabBars.buttons["Reels"])
        reveal(app.buttons["clip.play.rl-backboard"], in: app)
        print("NEXUS_STAGE AUDIT_FEED")
        try app.performAccessibilityAudit()
        tap(app.segmentedControls.buttons["Saved"], in: app, searchingUp: true)
        reveal(app.buttons["Browse highlights"], in: app)
        XCTAssertFalse(app.buttons["clip.play.rl-backboard"].exists)
        print("NEXUS_STAGE AUDIT_SAVED")
        try app.performAccessibilityAudit()
        tap(app.tabBars.buttons["Profile"], in: app)
        tap(app.buttons["demo.switchRole"], in: app)
        tap(app.buttons["demo.role.admin"], in: app)
        selected(app.tabBars.buttons["Reports"])
        selected(app.buttons["moderation.category.All"])
        print("NEXUS_STAGE AUDIT_REPORTS")
        try app.performAccessibilityAudit()
        tap(app.tabBars.buttons["Verify"], in: app)
        let application = app.descendants(matching: .any).matching(identifier: "coach.application.NXC-1001").firstMatch
        reveal(application, in: app)
        print("NEXUS_STAGE AUDIT_VERIFY")
        try app.performAccessibilityAudit()
        tap(application, in: app)
        XCTAssertTrue(app.navigationBars["Review coach"].waitForExistence(timeout: 8))
        reveal(app.buttons["coach.reject"], in: app, needsHit: false)
        XCTAssertFalse(app.buttons["coach.reject"].isEnabled)
        print("NEXUS_STAGE AUDIT_DECISION")
        try app.performAccessibilityAudit()
    }

    /// Run only with disposable demo storage. These attachments come from the
    /// simulator and are kept separate from the original Studio 25 captures.
    @MainActor
    func testF08CoachReviewCancelAndReject() {
        let app = openIsolatedAuditPlayer()
        func node(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        tap(app.tabBars.buttons["Profile"], in: app)
        tap(app.buttons["demo.switchRole"], in: app)
        tap(app.buttons["demo.role.admin"], in: app)
        selected(app.buttons["moderation.category.All"])
        capture("f08-reports-all", in: app)
        tap(app.tabBars.buttons["Verify"], in: app)
        selected(app.buttons["coach.status.All"])
        capture("f08-verify-all", in: app)
        let last = node("coach.application.NXC-1004")
        reveal(last, in: app)
        XCTAssertTrue(last.isHittable)
        tap(node("coach.application.NXC-1001"), in: app, searchingUp: true)
        let field = node("coach.rejectionReason")
        let reject = app.buttons["coach.reject"]
        let done = app.buttons["coach.keyboardDone"]
        tap(field, in: app)
        field.typeText("Bad")
        if done.isHittable { done.tap() }
        reveal(reject, in: app, needsHit: false)
        XCTAssertFalse(reject.isEnabled)
        XCTAssertFalse(app.buttons["coach.approve"].isEnabled)
        XCTAssertTrue(node("review.reasonHelp").label.contains("5 more characters"))
        capture("f08-short-reason", in: app)
        // A centre tap after dismissing the keyboard placed the cursor
        // before "Bad" on iPad. Tap past the short word on its first line.
        reveal(field, in: app, searchingUp: true)
        XCTAssertTrue(field.isHittable)
        XCTAssertEqual(field.value as? String, "Bad")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.28)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Bad".count))
        // An empty native text field may expose its placeholder as its value.
        // The guidance independently verifies the bound model is empty.
        let cleared = field.value as? String ?? ""
        XCTAssertTrue(cleared.isEmpty || cleared == "Reason for the decision")
        XCTAssertTrue(node("review.reasonHelp").label.contains("Outer spaces"))
        let explanation = "Describe how you teach the skills in your coaching plan."
        field.typeText(explanation)
        if done.isHittable { done.tap() }
        XCTAssertEqual(field.value as? String, explanation, "Check the typed draft before confirmation")
        tap(reject, in: app)
        let cancel = app.buttons["coach.cancelDecision"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Phantom"].exists && app.staticTexts["NXC-1001"].exists)
        let displayed = app.staticTexts[explanation]
        XCTAssertTrue(displayed.waitForExistence(timeout: 5), "Expected the exact rejection reason as static text")
        XCTAssertTrue(app.staticTexts[explanation].exists)
        XCTAssertEqual(displayed.label, explanation)
        XCTAssertFalse(displayed.frame.isEmpty)
        XCTAssertTrue(displayed.frame.intersects(app.frame))
        capture("f08-confirmation", in: app)
        tap(cancel, in: app)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        reveal(field, in: app, searchingUp: true)
        XCTAssertEqual(field.value as? String, explanation)
        tap(reject, in: app)
        XCTAssertTrue(displayed.waitForExistence(timeout: 5))
        XCTAssertEqual(displayed.label, explanation)
        tap(app.buttons["coach.confirmDecision"], in: app)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        reveal(node("coach.recordedReason"), in: app)
        XCTAssertEqual(node("coach.recordedReason").label, explanation)
        XCTAssertFalse(reject.exists)
        capture("f08-decision-recorded", in: app)
    }

    @MainActor
    func testOfflineReportReceiptAcrossRolesAndRelaunch() {
        let app = openIsolatedAuditPlayer()
        let tabs = app.tabBars.buttons
        func node(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func switchRole(_ role: String) {
            if !tabs["Profile"].isSelected { tap(tabs["Profile"], in: app) }
            tap(app.buttons["demo.switchRole"], in: app)
            tap(app.buttons["demo.role." + role], in: app)
        }
        func openHistory() {
            tap(tabs["Profile"], in: app)
            tap(node("demo.profile.myReports"), in: app)
            XCTAssertTrue(app.navigationBars["My Reports"].waitForExistence(timeout: 6))
        }
        func verifyReceipt(_ reference: String, status: String) {
            XCTAssertTrue(app.navigationBars["Report receipt"].waitForExistence(timeout: 6))
            let identifier = node("local.receipt.reference")
            XCTAssertTrue(identifier.waitForExistence(timeout: 6))
            XCTAssertEqual(identifier.label, reference)
            XCTAssertEqual(node("local.receipt.status").label, status)
        }

        tap(node("clip.more.rl-backboard"), in: app)
        tap(node("clip.reportExpanded.rl-backboard"), in: app)
        tap(node("local.report.send"), in: app)
        let submitted = node("local.report.reference")
        XCTAssertTrue(submitted.waitForExistence(timeout: 6))
        let reference = submitted.label
        XCTAssertTrue(reference.hasPrefix("NXR-"))
        XCTAssertNotNil(UUID(uuidString: String(reference.dropFirst(4))))
        tap(node("local.report.view"), in: app)
        verifyReceipt(reference, status: "Pending")
        capture("f08-pending-receipt", in: app)

        // Preserve the disposable test storage identity across a real process restart.
        app.terminate()
        app.launch()
        selected(tabs["Reels"])
        openHistory()
        let ownRow = node("local.reports.item." + reference)
        XCTAssertTrue(ownRow.waitForExistence(timeout: 6))
        capture("f08-player-history", in: app)
        tap(app.buttons["demo.profile.done"], in: app)
        switchRole("coach")
        selected(tabs["Studio"])
        openHistory()
        XCTAssertTrue(node("local.reports.empty").waitForExistence(timeout: 6))
        XCTAssertFalse(ownRow.exists)
        tap(app.buttons["demo.profile.done"], in: app)

        switchRole("admin")
        selected(tabs["Reports"])
        tap(node("report." + reference), in: app)
        let field = node("moderation.reason")
        let internalReason = "Private review of the second touch."
        tap(field, in: app)
        field.typeText(internalReason)
        if app.buttons["moderation.keyboardDone"].isHittable { app.buttons["moderation.keyboardDone"].tap() }
        tap(node("moderation.dismissButton"), in: app)
        let confirm = node("moderation.confirmDismissal")
        reveal(confirm, in: app, needsHit: false)
        XCTAssertFalse(confirm.isEnabled)
        tap(node("moderation.reporterExplanation"), in: app, searchingUp: true)
        tap(app.buttons["No rule violation"], in: app)
        let preview = node("moderation.receiptPreview")
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        let sharedText = preview.label
        XCTAssertTrue(sharedText.contains("no rule violation"))
        tap(confirm, in: app)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 6))
        reveal(node("moderation.sharedExplanation"), in: app)
        XCTAssertEqual(node("moderation.sharedExplanation").label, sharedText)

        switchRole("player")
        selected(tabs["Reels"])
        openHistory()
        tap(ownRow, in: app)
        verifyReceipt(reference, status: "Dismissed")
        let message = node("local.receipt.explanation")
        reveal(message, in: app)
        XCTAssertEqual(message.label, sharedText)
        XCTAssertFalse(app.staticTexts[internalReason].exists)
        capture("f08-player-decision", in: app)
    }

    @MainActor
    private func openIsolatedAuditPlayer() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NEXUS_DEMO_TEST_RUN"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(demoEntry(in: app), in: app)
        selected(app.buttons["demo.role.player"])
        tap(app.buttons["demo.fill"], in: app)
        tap(app.buttons["demo.enter"], in: app)
        selected(app.tabBars.buttons["Reels"])
        return app
    }

    @MainActor
    func testAccessibilityOfDiscoveryOfferAndCoachDashboard() throws {
        let app = openIsolatedAuditPlayer()
        tap(app.tabBars.buttons["Coaches"], in: app)
        let offer = app.descendants(matching: .any).matching(identifier: "coach.profile.orbit-coach").firstMatch
        reveal(offer, in: app)
        print("NEXUS_STAGE AUDIT_COACHES")
        try app.performAccessibilityAudit()
        tap(offer, in: app)
        XCTAssertTrue(app.navigationBars["Coach Faisal"].waitForExistence(timeout: 8))
        reveal(app.buttons["coach.choose"], in: app)
        print("NEXUS_STAGE AUDIT_OFFER")
        try app.performAccessibilityAudit()
        tap(app.tabBars.buttons["Profile"], in: app)
        tap(app.buttons["demo.switchRole"], in: app)
        tap(app.buttons["demo.role.coach"], in: app)
        selected(app.tabBars.buttons["Studio"])
        XCTAssertTrue(app.navigationBars["Coach dashboard"].waitForExistence(timeout: 8))
        print("NEXUS_STAGE AUDIT_STUDIO")
        try app.performAccessibilityAudit()
    }

    @MainActor
    func testAccessibilityOfProfileInboxSquadAndMutedRoom() throws {
        let app = openIsolatedAuditPlayer()
        let tabs = app.tabBars.buttons
        tap(tabs["Profile"], in: app)
        reveal(app.buttons["demo.profile.edit"], in: app)
        print("NEXUS_STAGE AUDIT_PROFILE")
        try app.performAccessibilityAudit()
        tap(tabs["Inbox"], in: app)
        XCTAssertTrue(app.navigationBars["Messages"].waitForExistence(timeout: 8))
        print("NEXUS_STAGE AUDIT_INBOX")
        try app.performAccessibilityAudit()
        tap(tabs["Reels"], in: app)
        tap(app.buttons["clip.find.Rocket League"], in: app)
        selected(tabs["Play"])
        XCTAssertTrue(app.buttons["squad.filter.remove.Rocket League"].waitForExistence(timeout: 8))
        let join = app.buttons["squad.join.rl-doubles"]
        reveal(join, in: app)
        print("NEXUS_STAGE AUDIT_SQUADS")
        try app.performAccessibilityAudit()
        tap(join, in: app)
        tap(app.buttons["squad.open.rl-doubles"], in: app)
        tap(app.buttons["lounge.join.voice-rl-doubles"], in: app)
        let state = app.descendants(matching: .any).matching(identifier: "lounge.audio.voice-rl-doubles").firstMatch
        reveal(state, in: app)
        XCTAssertEqual(state.value as? String, "Muted")
        reveal(app.buttons["lounge.deafen"], in: app)
        print("NEXUS_STAGE AUDIT_LOUNGE")
        try app.performAccessibilityAudit()


        // Resolve each symbol on the actual OS. Static source inspection on a
        // development computer cannot confirm that an image exists at runtime.
        let symbols = """
        archivebox arrow.clockwise arrow.down arrow.down.right.and.arrow.up.left arrow.forward
        arrow.right arrow.up arrow.up.circle.fill book book.closed bookmark bookmark.fill
        bubble.left bubble.left.and.bubble.right calendar calendar.badge.clock
        calendar.badge.exclamationmark calendar.badge.plus chart.bar checklist checkmark
        checkmark.circle checkmark.circle.fill checkmark.seal checkmark.seal.fill checkmark.shield
        checkmark.shield.fill chevron.backward chevron.down chevron.forward chevron.right
        chevron.up circle circle.fill circle.lefthalf.filled clock clock.arrow.circlepath
        clock.badge.checkmark clock.badge.exclamationmark doc doc.badge.ellipsis doc.on.doc
        desktopcomputer doc.questionmark doc.text doc.text.magnifyingglass ellipsis.circle envelope
        envelope.open exclamationmark.bubble exclamationmark.circle exclamationmark.circle.fill
        exclamationmark.shield exclamationmark.triangle exclamationmark.triangle.fill
        externaldrive.badge.exclamationmark film film.stack flag flag.fill gamecontroller
        gamecontroller.fill gearshape globe hand.raised hand.raised.fill headphones heart
        heart.fill info.circle iphone line.3.horizontal.decrease.circle
        line.3.horizontal.decrease.circle.fill list.number lock lock.fill lock.open lock.shield
        lock.shield.fill magnifyingglass medal mic.fill mic.slash mic.slash.fill mountain.2.fill
        pause.circle pause.fill pencil person person.2 person.2.fill person.2.slash person.3
        person.3.fill person.badge.plus person.badge.shield.checkmark person.crop.circle
        person.crop.circle.badge.minus person.crop.circle.badge.plus
        person.crop.circle.badge.questionmark person.fill.checkmark person.fill.xmark
        phone.down.fill photo play.circle.fill play.fill play.rectangle play.rectangle.on.rectangle
        plus plus.circle repeat scope shield shield.lefthalf.filled slider.horizontal.3 soccerball
        speaker.slash.fill speaker.wave.2.fill sportscourt square.and.arrow.up star.circle
        star.fill text.badge.plus text.bubble trash tray tray.and.arrow.down tray.full trophy
        trophy.fill waveform whistle wifi.exclamationmark xmark.circle xmark.circle.fill
        xmark.shield
        """.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        let unavailable = symbols.filter { UIImage(systemName: $0) == nil }
        XCTAssertTrue(unavailable.isEmpty, "Missing system symbols: \(unavailable.joined(separator: ", "))")
    }
    #endif

    @MainActor
    func testPracticeCommonsBeforeAndAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NEXUS_DEMO_TEST_RUN"] = UUID().uuidString
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(demoEntry(in: app), in: app)
        selected(app.buttons["demo.role.player"])
        tap(app.buttons["demo.fill"], in: app)
        tap(app.buttons["demo.enter"], in: app)

        let tabs = app.tabBars.buttons
        func item(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        for attempt in 1...2 {
            if attempt == 2 {
                app.terminate()
                app.launch()
            }
            selected(tabs["Reels"])
            XCTAssertFalse(tabs["Reports"].exists)
            tap(tabs["Play"], in: app)
            let directory = item("lounge.directory")
            reveal(directory, in: app)
            XCTAssertGreaterThanOrEqual(directory.frame.height, 44)
            tap(directory, in: app)
            let commons = item("lounge.preview.commons")
            reveal(commons, in: app)
            XCTAssertGreaterThanOrEqual(commons.frame.height, 44)
            // Cover taps on the text and on the open area at the far end.
            let x: CGFloat = attempt == 1 ? 0.28 : 0.86
            commons.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
            let title = item("lounge.title.commons")
            XCTAssertTrue(title.waitForExistence(timeout: 6))
            XCTAssertEqual(title.label, "Practice commons")
            let join = app.buttons["lounge.join.commons"]
            let status = item("lounge.audio.commons")
            reveal(join, in: app)
            XCTAssertEqual(join.label, "Join local room")
            XCTAssertFalse(status.exists)
            tap(join, in: app)
            XCTAssertTrue(status.waitForExistence(timeout: 6))
            XCTAssertEqual(status.value as? String, "Muted")
            capture("commons-muted-\(attempt)", in: app)
            XCTAssertFalse(join.exists)
            if attempt == 1 {
                // A minimised seat should reopen with one tap and no second Join.
                tap(app.buttons["lounge.minimize"], in: app)
                let resume = app.buttons["lounge.resume"]
                XCTAssertTrue(resume.waitForExistence(timeout: 6))
                XCTAssertTrue(resume.label.contains("Practice commons"))
                XCTAssertEqual(resume.value as? String, "Local · Mic off")
                // Regression check for the call bar covering the main navigation.
                for name in ["Reels", "Play", "Coaches", "Inbox", "Profile"] {
                    let tab = tabs[name]
                    XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 5))
                    XCTAssertFalse(resume.frame.contains(CGPoint(x: tab.frame.midX, y: tab.frame.midY)))
                }
                tap(tabs["Inbox"], in: app)
                selected(tabs["Inbox"])
                XCTAssertTrue(resume.exists)
                tap(tabs["Play"], in: app)
                selected(tabs["Play"])
                XCTAssertTrue(resume.exists)
                tap(commons, in: app)
                XCTAssertTrue(status.waitForExistence(timeout: 6))
                XCTAssertTrue(resume.waitForNonExistence(timeout: 5))
                XCTAssertFalse(join.exists)
                XCTAssertEqual(status.value as? String, "Muted")
            }
            let deafen = app.buttons["lounge.deafen"]
            tap(deafen, in: app)
            XCTAssertEqual(status.value as? String, "Deafened")
            XCTAssertFalse(app.buttons["Unmute local seat"].isEnabled)
            tap(deafen, in: app)
            XCTAssertEqual(status.value as? String, "Muted")
            tap(app.buttons["Leave lounge"], in: app)
            tap(app.alerts.firstMatch.buttons["Stay"], in: app)
            XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertEqual(status.value as? String, "Muted")
            tap(app.buttons["Leave lounge"], in: app)
            tap(app.alerts.firstMatch.buttons["Leave lounge"], in: app)
            XCTAssertTrue(status.waitForNonExistence(timeout: 5))
            XCTAssertTrue(join.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["lounge.resume"].exists)
            // A second join on the same screen must also start muted.
            tap(join, in: app)
            XCTAssertTrue(status.waitForExistence(timeout: 6))
            XCTAssertEqual(status.value as? String, "Muted")
            XCTAssertFalse(join.exists)
            tap(app.buttons["Leave lounge"], in: app)
            tap(app.alerts.firstMatch.buttons["Leave lounge"], in: app)
            XCTAssertTrue(status.waitForNonExistence(timeout: 5))
            XCTAssertTrue(join.waitForExistence(timeout: 5))
        }
    }

    // Run on a fresh, disposable simulator. Relaunch the same installation
    // inside this test to prove that a returning player keeps both records.
    @MainActor
    private func checkHighlightReportControls(in app: XCUIApplication, returning: Bool) {
        let more = app.buttons["clip.more.rl-backboard"]
        let expanded = app.buttons["clip.reportExpanded.rl-backboard"]
        let submit = app.buttons["local.report.send"]
        let share = app.descendants(matching: .any).matching(identifier: "clip.shareSummary.rl-backboard").firstMatch
        reveal(more, in: app)
        XCTAssertFalse(app.buttons["clip.report.rl-backboard"].exists)
        XCTAssertFalse(expanded.exists)
        XCTAssertGreaterThanOrEqual(more.frame.width, 60)
        XCTAssertGreaterThanOrEqual(more.frame.height, 52)
        XCTAssertTrue(more.isHittable)
        let x: CGFloat = returning ? 0.84 : 0.16
        more.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
        XCTAssertTrue(expanded.waitForExistence(timeout: 6))
        XCTAssertEqual(app.buttons.matching(identifier: "clip.reportExpanded.rl-backboard").count, 1)
        XCTAssertTrue(share.waitForExistence(timeout: 6))
        tap(more, in: app)
        XCTAssertTrue(expanded.waitForNonExistence(timeout: 5))
        tap(more, in: app)
        tap(expanded, in: app)
        XCTAssertTrue(app.navigationBars["Report content"].waitForExistence(timeout: 6))
        XCTAssertTrue(submit.waitForExistence(timeout: 6))
        tap(app.buttons["Cancel"], in: app)
        XCTAssertTrue(submit.waitForNonExistence(timeout: 6))
        XCTAssertFalse(expanded.exists)
        XCTAssertFalse(app.buttons["local.report.view"].exists)
    }

    @MainActor
    func testPlayerSavesHighlightAndJoinsMutedSquad() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NEXUS_DEMO_TEST_RUN"] = UUID().uuidString
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(demoEntry(in: app), in: app)
        selected(app.buttons["demo.role.player"])
        tap(app.buttons["demo.fill"], in: app)
        tap(app.buttons["demo.enter"], in: app)

        let tabs = app.tabBars.buttons
        let bookmark = app.buttons["clip.save.rl-backboard"]
        let saved = app.segmentedControls.buttons["Saved"]
        let title = app.staticTexts["clip.title.rl-backboard"]
        let join = app.buttons["squad.join.rl-doubles"]
        let open = app.buttons["squad.open.rl-doubles"]
        let seat = app.descendants(matching: .any).matching(identifier: "squad.seat.rl-doubles").firstMatch
        let mic = app.descendants(matching: .any).matching(identifier: "lounge.audio.voice-rl-doubles").firstMatch
        let shortcut = app.buttons["clip.find.Rocket League"]
        let filter = app.buttons["squad.filter.remove.Rocket League"]
        let localJoin = app.buttons["lounge.join.voice-rl-doubles"]
        let entry = app.descendants(matching: .any).matching(identifier: "lounge.entry.voice-rl-doubles").firstMatch
        for returning in [false, true] {
            if returning {
                app.terminate()
                app.launch()
            }
            selected(tabs["Reels"])
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.label, "The second touch")
            checkHighlightReportControls(in: app, returning: returning)
            if !returning {
                tap(app.buttons["clip.play.rl-backboard"], in: app)
                let playing = app.descendants(matching: .any).matching(identifier: "clip.playing.rl-backboard").firstMatch
                XCTAssertTrue(playing.waitForExistence(timeout: 12), "AVPlayer did not begin playback")
                capture("player-playback", in: app)
                reveal(bookmark, in: app)
                XCTAssertEqual(bookmark.value as? String, "Not saved")
                bookmark.tap()
            }
            selected(bookmark)
            XCTAssertEqual(bookmark.value as? String, "Saved")
            tap(saved, in: app, searchingUp: true)
            selected(saved)
            selected(bookmark)
            if !returning { capture("player-saved", in: app) }
            XCTAssertEqual(app.staticTexts.matching(identifier: "clip.title.rl-backboard").count, 1)
            XCTAssertEqual(app.buttons.matching(identifier: "clip.save.rl-backboard").count, 1)

            if returning {
                // Dismissing Saved normally must leave Profile selected. Then
                // use that same sheet to hand the saved clip back to Play.
                tap(tabs["Profile"], in: app)
                let collection = app.buttons["demo.profile.saved"]
                let done = app.buttons["demo.profile.done"]
                tap(collection, in: app)
                selected(saved)
                selected(bookmark)
                tap(done, in: app)
                XCTAssertTrue(done.waitForNonExistence(timeout: 5))
                selected(tabs["Profile"])
                tap(collection, in: app)
                selected(saved)
                selected(bookmark)
                XCTAssertEqual(app.staticTexts.matching(identifier: "clip.title.rl-backboard").count, 1)
            }
            reveal(shortcut, in: app)
            XCTAssertEqual(shortcut.label, "Find Rocket League teammates")
            shortcut.tap()
            selected(tabs["Play"])
            XCTAssertTrue(app.buttons["demo.profile.done"].waitForNonExistence(timeout: 5))
            XCTAssertTrue(filter.waitForExistence(timeout: 8))
            XCTAssertTrue(filter.isEnabled)
            capture(returning ? "return-shortcut" : "first-shortcut", in: app)
            let search = app.searchFields.firstMatch
            if !search.waitForExistence(timeout: 3), app.buttons["Search"].isHittable {
                app.buttons["Search"].tap()
            }
            XCTAssertTrue(search.waitForExistence(timeout: 8))
            search.tap()
            search.typeText("Bahrain Arabic\n")
            let squad = app.staticTexts["squad.title.rl-doubles"]
            reveal(squad, in: app)
            XCTAssertEqual(squad.label, "Bahrain doubles")
            XCTAssertTrue(app.staticTexts["Gold · Arabic · Casual"].waitForExistence(timeout: 5))
            if !returning {
                reveal(join, in: app)
                XCTAssertTrue(join.isEnabled)
                XCTAssertEqual(app.buttons.matching(identifier: "squad.join.rl-doubles").count, 1)
                XCTAssertFalse(seat.exists)
                XCTAssertFalse(open.exists)
                join.tap()
            }
            reveal(seat, in: app)
            XCTAssertTrue(seat.wait(for: \.label, toEqual: "You have a seat", timeout: 5))
            XCTAssertEqual(seat.elementType, .staticText)
            XCTAssertFalse(app.images["squad.seat.rl-doubles"].exists)
            XCTAssertTrue(seat.label.contains("You have a seat"))
            capture(returning ? "return-seat" : "first-seat", in: app)
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "squad.seat.rl-doubles").count, 1)
            XCTAssertTrue(join.waitForNonExistence(timeout: 5))
            reveal(open, in: app)
            XCTAssertEqual(app.buttons.matching(identifier: "squad.open.rl-doubles").count, 1)
            tap(open, in: app)
            let room = app.staticTexts["lounge.title.voice-rl-doubles"]
            XCTAssertTrue(room.waitForExistence(timeout: 5))
            XCTAssertEqual(room.label, "Bahrain doubles")
            reveal(entry, in: app)
            XCTAssertTrue(entry.label.contains("Join muted"))
            reveal(localJoin, in: app)
            XCTAssertEqual(localJoin.label, "Join local room")
            localJoin.tap()
            XCTAssertTrue(mic.waitForExistence(timeout: 5))
            XCTAssertTrue(mic.label.contains("Mic off"))
            XCTAssertEqual(mic.value as? String, "Muted")
            XCTAssertTrue(app.buttons["Unmute local seat"].exists)
            capture(returning ? "return-local-muted" : "first-local-muted", in: app)
            let deafen = app.buttons["lounge.deafen"]
            tap(deafen, in: app)
            XCTAssertEqual(mic.value as? String, "Deafened")
            XCTAssertFalse(app.buttons["Unmute local seat"].isEnabled)
            if !returning { capture("local-deafened", in: app) }
            tap(deafen, in: app)
            XCTAssertEqual(mic.value as? String, "Muted")
            tap(app.buttons["Leave lounge"], in: app)
            let stay = app.alerts.firstMatch.buttons["Stay"]
            if !returning {
                XCTAssertTrue(stay.waitForExistence(timeout: 5))
                capture("local-leave", in: app)
            }
            tap(stay, in: app)
            XCTAssertTrue(stay.waitForNonExistence(timeout: 5))
            reveal(mic, in: app, searchingUp: true)
            XCTAssertEqual(mic.value as? String, "Muted")
            let minimize = app.buttons["lounge.minimize"]
            let resume = app.buttons["lounge.resume"]
            if !returning {
                tap(minimize, in: app)
                XCTAssertTrue(room.waitForNonExistence(timeout: 6))
                reveal(resume, in: app)
            }
            // Also try leaving the detail stacked under a different tab.
            tap(tabs["Inbox"], in: app)
            selected(tabs["Inbox"])
            reveal(resume, in: app)
            XCTAssertEqual(resume.value as? String, "Local · Mic off")
            XCTAssertTrue(resume.label.contains("Bahrain doubles"))
            if !returning {
                capture("local-dock", in: app)
                tap(resume, in: app)
                XCTAssertTrue(resume.waitForNonExistence(timeout: 5))
                reveal(mic, in: app)
                XCTAssertEqual(mic.value as? String, "Muted")
                tap(minimize, in: app)
                reveal(resume, in: app)
            }
            tap(tabs["Play"], in: app)
            selected(tabs["Play"])
            if !returning { tap(open, in: app) }
            XCTAssertTrue(room.waitForExistence(timeout: 5))
            XCTAssertTrue(resume.waitForNonExistence(timeout: 5))
            reveal(mic, in: app, searchingUp: true)
            XCTAssertEqual(mic.value as? String, "Muted")
            tap(app.buttons["Leave lounge"], in: app)
            tap(app.alerts.firstMatch.buttons["Leave lounge"], in: app)
            XCTAssertTrue(mic.waitForNonExistence(timeout: 5))
            XCTAssertTrue(localJoin.waitForExistence(timeout: 5))
            tap(app.buttons["lounge.back.voice-rl-doubles"], in: app)
            XCTAssertTrue(room.waitForNonExistence(timeout: 5))
            reveal(seat, in: app, searchingUp: true)
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "squad.seat.rl-doubles").count, 1)
            XCTAssertTrue(seat.wait(for: \.label, toEqual: "You have a seat", timeout: 5))
            XCTAssertEqual(seat.elementType, .staticText)
            XCTAssertFalse(app.images["squad.seat.rl-doubles"].exists)
            XCTAssertTrue(seat.label.contains("You have a seat"))
            reveal(open, in: app)
            XCTAssertTrue(open.isEnabled)
            XCTAssertFalse(join.exists)

            // Direct tab navigation is independent of both saved-clip routes.
            tap(tabs["Reels"], in: app)
            selected(tabs["Reels"])
            tap(tabs["Play"], in: app)
            selected(tabs["Play"])
            tap(filter, in: app, searchingUp: true)
            XCTAssertTrue(filter.waitForNonExistence(timeout: 5))
            reveal(squad, in: app)
            XCTAssertEqual(squad.label, "Bahrain doubles")
        }
    }

    @MainActor
    func testSharedCoachingRequestSurvivesRoleChanges() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NEXUS_DEMO_TEST_RUN"] = UUID().uuidString
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        func node(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func switchDemo(_ role: String) {
            tap(app.tabBars.buttons["Profile"], in: app)
            tap(app.buttons["demo.switchRole"], in: app)
            tap(app.buttons["demo.role." + role], in: app)
        }
        tap(demoEntry(in: app), in: app)
        selected(app.buttons["demo.role.player"])
        tap(app.buttons["demo.fill"], in: app)
        tap(app.buttons["demo.enter"], in: app)
        selected(app.tabBars.buttons["Reels"])
        tap(app.tabBars.buttons["Coaches"], in: app)
        reveal(node("coach.profile.pearl-boost"), in: app)
        XCTAssertTrue(node("coach.profile.pearl-boost").label.contains("PearlBoost"))
        tap(node("coach.profile.orbit-coach"), in: app, searchingUp: true)
        XCTAssertTrue(app.navigationBars["Coach Faisal"].waitForExistence(timeout: 5))
        reveal(node("coach.choose"), in: app)
        capture("coach-offer", in: app)
        tap(node("coach.choose"), in: app)
        XCTAssertTrue(app.navigationBars["Book a session"].waitForExistence(timeout: 5))
        reveal(app.staticTexts["BD 8.000"], in: app)
        reveal(app.staticTexts["BD 6.000"], in: app)
        tap(node("booking.earliest"), in: app)
        let training = "Retake a site with crossfire"
        tap(node("booking.focus"), in: app)
        node("booking.focus").typeText(training)
        if app.buttons["booking.keyboardDone"].isHittable { app.buttons["booking.keyboardDone"].tap() }
        tap(node("booking.review"), in: app)
        let confirm = app.buttons["Confirm"]
        tap(confirm, in: app)
        let requested = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Request reserved locally")).firstMatch
        XCTAssertTrue(requested.waitForExistence(timeout: 10))
        let receipt = node("booking.receipt")
        reveal(receipt, in: app)
        let booking = try XCTUnwrap(receipt.value as? String)
        XCTAssertNotNil(UUID(uuidString: booking))
        capture("booking-requested", in: app)
        switchDemo("coach")
        selected(app.tabBars.buttons["Studio"])
        tap(node("studio.session." + booking), in: app)
        XCTAssertTrue(app.navigationBars["Session details"].waitForExistence(timeout: 5))
        XCTAssertEqual(node("booking.detailFocus").label, training)
        XCTAssertEqual(node("booking.status").label, "Requested")
        let accept = node("booking.accept")
        tap(accept, in: app)
        let approved = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR (label == %@ AND identifier != %@)",
            "booking.decision.confirm", "Accept request", "booking.accept"
        )).firstMatch
        tap(approved, in: app)
        XCTAssertTrue(accept.waitForNonExistence(timeout: 8))
        let status = node("booking.status")
        reveal(status, in: app, searchingUp: true)
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Confirmed", timeout: 5))
        XCTAssertEqual(node("booking.detailFocus").label, training)
        capture("booking-confirmed", in: app)
        switchDemo("player")
        selected(app.tabBars.buttons["Reels"])
        tap(app.tabBars.buttons["Coaches"], in: app)
        tap(node("coach.sessions"), in: app)
        tap(node("calendar.session." + booking), in: app)
        reveal(status, in: app)
        XCTAssertEqual(status.label, "Confirmed")
        XCTAssertEqual(node("booking.detailFocus").label, training)
        reveal(node("booking.detailID"), in: app)
        XCTAssertEqual(node("booking.detailID").value as? String, booking)
        capture("player-confirmed", in: app)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        guard app.keyboards.firstMatch.waitForNonExistence(timeout: 4) else {
            XCTFail("Keyboard obscures the evidence")
            return
        }
        let image = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                  uniformTypeIdentifier: "public.png")
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor
    private func selected(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isSelected, toEqual: true, timeout: 5),
                      "Expected selected control: \(element)", file: file, line: line)
    }

    // Prefer the active navigation column, even if its destination is off-screen.
    // A drag at screen centre can hit the empty detail pane on an iPad.
    @MainActor
    private func paneX(in app: XCUIApplication, near item: XCUIElement) -> CGFloat {
        let bounds = app.frame
        guard bounds.width > 0 else { return 0.5 }
        let x: CGFloat? = item.exists && !item.frame.isEmpty ? item.frame.midX : nil
        for title in ["Review report", "Review coach", "Reports", "Verification"] {
            let bar = app.navigationBars[title]
            guard bar.exists, !bar.frame.isEmpty else { continue }
            if let x, !(bar.frame.minX...bar.frame.maxX).contains(x) { continue }
            let offset = (bar.frame.midX - bounds.minX) / bounds.width
            if (0.06...0.94).contains(offset) { return offset }
        }
        return 0.43
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, searchingUp: Bool = false,
                        needsHit: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        func reachable() -> Bool {
            guard element.exists else { return false }
            if needsHit { return element.isHittable }
            // An intentionally disabled action may have no hittable point.
            return !element.frame.isEmpty && app.frame.contains(element.frame)
        }
        if element.waitForExistence(timeout: 2), reachable() { return }
        for attempt in 0..<12 {
            if reachable() { return }
            let bounds = app.frame
            guard bounds.height > 0 else { break }
            var end: CGFloat = 0.80
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists && !keyboard.frame.isEmpty {
                end = min(end, (keyboard.frame.minY - bounds.minY) / bounds.height - 0.03)
            }
            let start = max(0.17, end * 0.41)
            guard end > start else { break }
            let backwards = element.exists && !element.frame.isEmpty
                ? element.frame.midY < bounds.minY + bounds.height * 0.26
                : (attempt < 7 ? searchingUp : !searchingUp)
            let dx = paneX(in: app, near: element)
            let first = app.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: backwards ? start : end))
            let last = app.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: backwards ? end : start))
            first.press(forDuration: 0.07, thenDragTo: last)
        }
        XCTAssertTrue(reachable(), "Control did not become visible", file: file, line: line)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication, searchingUp: Bool = false,
                     file: StaticString = #filePath, line: UInt = #line) {
        reveal(element, in: app, searchingUp: searchingUp, file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isEnabled, toEqual: true, timeout: 8), file: file, line: line)
        XCTAssertTrue(element.isHittable, file: file, line: line)
        element.tap()
    }
}

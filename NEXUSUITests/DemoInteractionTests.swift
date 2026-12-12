import XCTest

final class DemoInteractionTests: XCTestCase {
    @MainActor
    func testDemoRolesAndModerationNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // Exercise the same local entry a person sees on the hosted and offline landing screens.
        let demo = app.buttons["Explore the local demo"]
        tap(demo, in: app)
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

        // Compare the position of a real list element to catch a drag intercepted by a row.
        let initialY = all.frame.midY
        app.swipeUp()
        XCTAssertTrue(!all.exists || all.frame.midY < initialY - 20, "The report list did not scroll")
        tap(clips, in: app, searchingUp: true)
        selected(clips)
        let clipReport = app.descendants(matching: .any).matching(identifier: "report.NXR-1043").firstMatch
        reveal(clipReport, in: app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "report.NXR-1042").firstMatch.exists, "A comment remained in the clips filter")
        clipReport.tap()
        XCTAssertTrue(app.navigationBars["Review report"].waitForExistence(timeout: 5))

        let dismiss = app.buttons["moderation.dismissButton"]
        tap(dismiss, in: app)
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        // UIKit can expose a confirmation-dialog action by its title instead of the SwiftUI identifier.
        let confirmation = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "moderation.confirmDismissal", "Dismiss report"
        ))
        XCTAssertTrue(confirmation.allElementsBoundByIndex.contains { $0.isHittable })
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(dismiss.exists && dismiss.isEnabled, "Cancel must leave the pending report actionable")

        tabs.buttons["Verify"].tap()
        XCTAssertTrue(app.navigationBars["Verification"].waitForExistence(timeout: 5))
        tap(app.descendants(matching: .any).matching(identifier: "coach.application.NXC-1001").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Review coach"].waitForExistence(timeout: 5))
        reveal(app.buttons["coach.approve"], in: app)

        tabs.buttons["Profile"].tap()
        XCTAssertTrue(app.navigationBars["Gamer profile"].waitForExistence(timeout: 5))
        app.buttons["demo.switchRole"].tap()
        selected(admin)
        tap(coach, in: app)
        let studio = tabs.buttons["Studio"]
        XCTAssertTrue(studio.waitForExistence(timeout: 5))
        selected(studio)
        XCTAssertFalse(tabs.buttons["Reports"].exists)
        XCTAssertFalse(app.buttons["demo.enter"].exists)
    }

    @MainActor
    private func selected(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isSelected, toEqual: true, timeout: 5),
                      "Expected selected control: \(element)", file: file, line: line)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, searchingUp: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<7 {
            if element.exists && element.isHittable { return }
            if searchingUp { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.exists && element.isHittable, "Could not reach \(element)", file: file, line: line)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication, searchingUp: Bool = false,
                     file: StaticString = #filePath, line: UInt = #line) {
        reveal(element, in: app, searchingUp: searchingUp, file: file, line: line)
        element.tap()
    }
}

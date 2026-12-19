import Foundation
import XCTest

// Compiled into the isolated UI-test target only. No app hooks or injected app state.
final class Sprint3EvidenceTests: XCTestCase {
    private struct Login: Decodable { let email: String; let password: String }
    private struct Scenario: Decodable {
        let player, moderator: Login
        let room, peerID, reason, detail, note: String
    }

    @MainActor private lazy var app = XCUIApplication()

    @MainActor
    func testConnectedLoungeReport() throws {
        continueAfterFailure = false
        let data = try XCTUnwrap(Data(base64Encoded: EvidenceSession.encoded))
        let s = try JSONDecoder().decode(Scenario.self, from: data)
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        print("NEXUS_STAGE_PLAYER_LOGIN")
        // Fail before typing even disposable credentials if we landed in a different mode.
        reveal(app.staticTexts["Local Firebase emulator"])
        login(s.player, tab: "Play")
        print("NEXUS_STAGE_LOUNGE")
        tap(app.tabBars.buttons["Play"])
        choose("Lounges", current: "Squad finder", field: "Play")
        enter(s.room, in: app.textFields["Room ID"])
        dismissKeyboard()
        tap(app.buttons["Preview lounge"])
        tap(app.buttons["Join lounge"])
        let peer = app.buttons["Options for @OrbitLine"]
        reveal(peer)
        print("NEXUS_STAGE_LEAVE")
        tap(app.buttons["Leave lounge"])
        let stay = app.buttons["Stay in lounge"]
        visible(stay)
        visible(app.staticTexts["Leave this lounge?"])
        capture("01-leave-confirmation")
        stay.tap()
        XCTAssertTrue(stay.waitForNonExistence(timeout: 5))

        print("NEXUS_STAGE_REPORT")
        tap(peer)
        tap(app.buttons["Report @OrbitLine"])
        reveal(app.buttons["Choose another item"])
        enter(s.reason, in: app.textFields["Reason"])
        enter(s.detail, in: try multiline("What happened?"))
        dismissKeyboard()
        let submit = app.buttons["Submit report"]
        reveal(submit)
        XCTAssertTrue(submit.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        visible(textContaining("@OrbitLine"))
        visible(textContaining(s.detail))
        visible(textContaining(s.reason))
        capture("02-report-participant")
        submit.tap()

        // Follow the actual submission receipt, then open its private, server-loaded detail.
        print("NEXUS_STAGE_RECEIPT")
        tap(app.buttons["Check this report"])
        let reportID = app.textFields["Report ID"]
        reveal(reportID)
        let receipt = try XCTUnwrap(reportID.value as? String)
        XCTAssertNotNil(UUID(uuidString: receipt))
        attach(Data(receipt.utf8), name: "native-report-id.txt", type: "public.plain-text")
        tapReport(s.reason)
        visible(app.navigationBars["Report receipt"])
        visible(textContaining(s.reason))
        visible(textContaining(s.detail))
        visible(textContaining(s.peerID))
        visible(textContaining("Pending"))
        capture("03-private-receipt")
        tap(app.buttons["Done"])
        print("NEXUS_STAGE_SWITCH")
        tap(app.buttons["Sign out"])

        login(s.moderator, tab: "Reports")
        print("NEXUS_STAGE_MODERATOR")
        tapReport(s.reason)
        visible(app.navigationBars["Review report"])
        visible(textContaining(s.peerID))
        visible(textContaining(s.detail))
        let outcome = "Lounge suspension (7 days)"
        print("NEXUS_STAGE_PROPOSAL")
        choose(outcome, current: "Action taken", field: "Outcome")
        let note = try multiline("Reason for the decision")
        enter(s.note, in: note)
        dismissKeyboard()
        let review = app.buttons["Review decision"]
        reveal(review)
        XCTAssertTrue(review.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        visible(textContaining(outcome))
        visible(textContaining(s.note))
        capture("04-proposed-suspension")

        // Confirm the selected outcome via the real confirmation prompt, then cancel.
        print("NEXUS_STAGE_CANCEL")
        review.tap()
        visible(app.staticTexts["Confirm the seven-day lounge suspension for this reported account?"])
        visible(app.buttons["Confirm decision"])
        tap(app.buttons["Cancel"])
        XCTAssertTrue(app.buttons["Confirm decision"].waitForNonExistence(timeout: 5))
    }

    @MainActor private func login(_ login: Login, tab: String) {
        let email = app.textFields["Email"]
        enter(login.email, in: email)
        enter(login.password, in: app.secureTextFields["Password"])
        dismissKeyboard()
        // The segmented account picker has a second control named Log in.
        let submit = app.buttons.matching(NSPredicate(format: "label == %@", "Log in"))
            .allElementsBoundByIndex.max { $0.frame.midY < $1.frame.midY }
        guard let submit else { XCTFail("Missing login submit button"); return }
        tap(submit)
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Not Now"]
        if prompt.waitForExistence(timeout: 2) && prompt.isHittable { prompt.tap() }
        visible(app.tabBars.buttons[tab])
    }

    @MainActor private func choose(_ choice: String, current: String, field: String) {
        // SwiftUI may put the selected option in either the label or value of the menu.
        let picker = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ OR value == %@", current, current)).firstMatch
        if picker.waitForExistence(timeout: 3) { tap(picker) }
        else if app.collectionViews.buttons[field].exists { tap(app.collectionViews.buttons[field]) }
        else { tap(app.buttons.matching(identifier: field).firstMatch) }
        let option = app.buttons.matching(identifier: choice).firstMatch
        if option.waitForExistence(timeout: 3) { tap(option) }
        else { tap(app.staticTexts[choice]) }
    }

    @MainActor private func tapReport(_ reason: String) {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", reason)).firstMatch
        if row.waitForExistence(timeout: 8) { tap(row) }
        else { tap(app.staticTexts[reason]) }
    }

    @MainActor private func textContaining(_ text: String) -> XCUIElement {
        // A sheet can have identical text to the receipt underneath it.
        let matches = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value == %@", text, text))
        return matches.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? matches.firstMatch
    }

    @MainActor private func multiline(_ title: String) throws -> XCUIElement {
        let field = app.textFields[title]
        if field.waitForExistence(timeout: 2) { return field }
        // SwiftUI can expose a vertical field as a text view. The same sheet also
        // contains selectable account IDs, so never choose an arbitrary text view.
        let views = app.textViews.matching(NSPredicate(
            format: "identifier == %@ OR label == %@ OR placeholderValue == %@", title, title, title))
        if views.firstMatch.waitForExistence(timeout: 2) { return views.firstMatch }
        let container = app.textViews.containing(.staticText, identifier: title)
        return try XCTUnwrap(container.allElementsBoundByIndex.first, "Missing multiline field: \(title)")
    }

    @MainActor private func enter(_ text: String, in field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        tap(field, file: file, line: line)
        field.typeText(text)
    }

    @MainActor private func dismissKeyboard() {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        // The signed-in forms use interactive keyboard dismissal.
        let start = keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.12))
        start.press(forDuration: 0.05, thenDragTo: keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    }

    @MainActor private func visible(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 15), "Expected screen did not load", file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 5), "Expected visible content", file: file, line: line)
    }

    @MainActor private func reveal(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        if element.waitForExistence(timeout: 10), element.isHittable { return }
        for _ in 0..<5 {
            if element.exists && element.isHittable { return }
            if element.exists && !element.frame.isEmpty && element.frame.midY < app.frame.midY { app.swipeDown() }
            else { app.swipeUp() }
        }
        visible(element, file: file, line: line)
    }

    @MainActor private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        reveal(element, file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isEnabled, toEqual: true, timeout: 5), file: file, line: line)
        element.tap()
    }

    @MainActor private func capture(_ name: String) {
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Keyboard obscures screenshot")
        XCTAssertFalse(app.secureTextFields.firstMatch.exists, "Login UI must never be captured")
        XCTAssertFalse(app.textFields["Email"].exists, "Login UI must never be captured")
        let png = XCUIScreen.main.screenshot().pngRepresentation
        attach(png, name: name + ".png", type: "public.png")
    }

    private func attach(_ data: Data, name: String, type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

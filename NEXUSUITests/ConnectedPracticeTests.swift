#if NEXUS_CONNECTED_QA && targetEnvironment(simulator)
import Foundation
import XCTest

/// Only the private, disposable Mac test target receives PrivateRehearsalInput.
/// No credential, role or token is injected into the application under test.
final class ConnectedPracticeTests: XCTestCase {
    private struct Person: Decodable { let email, password, uid: String }
    private struct Practice: Decodable {
        let player, teammate, moderator, coach: Person
        let room, reason, details, note, caption: String
    }

    @MainActor private lazy var app = XCUIApplication()

    @MainActor
    private func begin(persistSession: Bool = false) throws -> Practice {
        continueAfterFailure = false
        let data = try XCTUnwrap(Data(base64Encoded: PrivateRehearsalInput.encoded))
        let scenario = try JSONDecoder().decode(Practice.self, from: data)
        let actors = [scenario.player, scenario.teammate, scenario.moderator, scenario.coach]
        XCTAssertTrue(actors.allSatisfy { $0.email.hasSuffix("@example.test") && !$0.password.isEmpty && !$0.uid.isEmpty })
        XCTAssertEqual(Set(actors.map(\.uid)).count, 4)
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        // This isolates saved sessions. The app still signs in using the real Auth emulator.
        if !persistSession {
            app.launchEnvironment["NEXUS_DEMO_TEST_RUN"] = UUID().uuidString
        }
        app.launch()
        return scenario
    }

    @MainActor
    func testRestoreSessionAndSignOutOnFreshDevice() throws {
        print("NEXUS_STAGE SESSION")
        // The Mac helper creates an empty simulator. Exercise the actual Keychain
        // path in this case only, without the isolated demo namespace.
        let scenario = try begin(persistSession: true)
        try login(scenario.player, destination: "Reels")
        app.terminate()
        app.launch()
        let reels = app.tabBars.buttons["Reels"]
        XCTAssertTrue(reels.waitForExistence(timeout: 30))
        XCTAssertTrue(reels.isSelected)
        tab("Profile")
        let identity = element("account.identity")
        reveal(identity)
        XCTAssertTrue((identity.value as? String) == scenario.player.uid, "Restored identity mismatch")
        tap(element("account.logout"))
        XCTAssertTrue(app.secureTextFields["auth.password"].waitForExistence(timeout: 12))
        XCTAssertFalse(reels.exists)
        app.terminate()
        app.launch()
        let email = app.textFields["auth.email"]
        XCTAssertTrue(email.waitForExistence(timeout: 12))
        XCTAssertTrue(email.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertFalse(reels.waitForExistence(timeout: 4), "Signed-out account reopened on launch")
        XCTAssertTrue(email.exists && !element("account.identity").exists)
    }

    @MainActor
    func testParticipantReportAndModeratorProposal() throws {
        let scenario = try begin()
        print("NEXUS_STAGE REPORT_LOGIN")
        try login(scenario.player, destination: "Reels")
        tab("Play")
        tap(app.segmentedControls.buttons["Lounges"])
        XCTAssertEqual(scenario.room, "commons")
        tap(element("lounge.commons"))
        tap(element("lounge.join"))
        print("NEXUS_STAGE ROOM")
        let options = element("lounge.options.1")
        reveal(options)
        XCTAssertTrue(options.wait(for: \.label, toEqual: "Options for @OrbitLine", timeout: 15))
        tap(element("lounge.leave"))
        let leave = app.alerts["Leave this lounge?"]
        visible(leave)
        let stay = leave.buttons["Stay in lounge"]
        visible(stay)
        XCTAssertTrue(leave.buttons["Leave lounge"].isEnabled)
        capture("01-leave-confirmation")
        stay.tap()
        XCTAssertTrue(leave.waitForNonExistence(timeout: 8))
        XCTAssertTrue(stay.waitForNonExistence(timeout: 8))
        XCTAssertTrue(element("lounge.leave").exists, "Cancellation must preserve membership")

        print("NEXUS_STAGE REPORT")
        tap(options)
        let report = app.buttons["lounge.report"]
        if report.waitForExistence(timeout: 2) { tap(report) }
        else { tap(app.buttons["Report @OrbitLine"]) }
        reveal(element("report.participant"))
        enter(scenario.reason, into: "report.reason")
        enter(scenario.details, into: "report.evidence")
        finishEditing("report.dismissKeyboard")
        let submit = element("report.submit")
        reveal(submit)
        XCTAssertTrue(submit.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        onScreen(text: "@OrbitLine")
        onScreen(text: scenario.reason)
        onScreen(text: scenario.details)
        capture("02-report-participant")
        submit.tap()

        print("NEXUS_STAGE RECEIPT")
        let receipt = element("report.id")
        reveal(receipt)
        let identifier = receipt.label
        XCTAssertNotNil(UUID(uuidString: identifier))
        tap(element("report.check"))
        tap(element("receipt." + identifier))
        visible(app.navigationBars["Report receipt"])
        let reference = element("receipt.reference")
        onScreen(reference, timeout: 6)
        XCTAssertEqual(reference.label, identifier)
        onScreen(text: scenario.reason)
        onScreen(text: scenario.details)
        onScreen(text: scenario.teammate.uid)
        onScreen(text: "Pending")
        attach(Data(identifier.utf8), name: "native-report-id", type: "public.plain-text")
        capture("03-private-receipt")
        tap(app.buttons["Done"])
        logout()

        print("NEXUS_STAGE MODERATOR")
        try login(scenario.moderator, destination: "Reports")
        let item = element("review.item." + identifier)
        reveal(item)
        XCTAssertTrue(item.label.contains(scenario.reason))
        tap(item)
        visible(app.navigationBars["Review report"])
        onScreen(text: scenario.teammate.uid)
        onScreen(text: scenario.details)
        let outcome = "Lounge suspension (7 days)"
        choose("review.outcome", value: outcome)
        choose("review.playerReason", value: "Disruptive conduct")
        enter(scenario.note, into: "review.reason")
        finishEditing("review.dismissKeyboard")
        let confirm = element("review.decision")
        reveal(confirm)
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        onScreen(text: outcome)
        onScreen(text: "Disruptive conduct")
        onScreen(text: scenario.note)
        capture("04-proposed-suspension")
        confirm.tap()
        let alert = app.alerts.firstMatch
        visible(alert)
        XCTAssertTrue(alert.staticTexts["Confirm the seven-day lounge suspension for this reported account?"].exists)
        XCTAssertTrue(alert.buttons["Confirm decision"].isEnabled)
        tap(alert.buttons["Cancel"])
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
        XCTAssertTrue(confirm.exists && confirm.isEnabled)
        let close = element("review.close")
        tap(close)
        let discard = app.alerts["Discard this decision draft?"]
        visible(discard)
        tap(discard.buttons["Keep editing"])
        XCTAssertTrue(discard.waitForNonExistence(timeout: 5))
        reveal(element("review.reason"), reverse: true)
        onScreen(text: scenario.note)
        reveal(confirm)
        XCTAssertTrue(confirm.isEnabled)
        tap(close)
        visible(discard)
        tap(discard.buttons["Discard draft"])
        XCTAssertTrue(app.navigationBars["Review report"].waitForNonExistence(timeout: 8))
        reveal(item)
        XCTAssertTrue(item.label.contains(scenario.reason))
        tap(item)
        visible(app.navigationBars["Review report"])
        reveal(element("review.reason"))
        XCTAssertNotEqual(element("review.reason").value as? String, scenario.note)
        reveal(confirm, needsHit: false)
        XCTAssertFalse(confirm.isEnabled, "Discard must clear the proposed action")
    }

    #if NEXUS_ENFORCEMENT_QA
    /// Only the isolated enforcement plan compiles this method. The Mac helper
    /// checks the unmodified pending receipt before it runs this second stage.
    @MainActor
    func testSuspensionBlocksReportedPlayerAndAllowsAnother() throws {
        let scenario = try begin()
        print("NEXUS_STAGE ENFORCE")
        try login(scenario.moderator, destination: "Reports")
        let pending = prefixed("review.item.")
        reveal(pending)
        let id = String(pending.identifier.dropFirst("review.item.".count))
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertTrue(pending.label.contains(scenario.reason) && pending.label.contains("Pending"))
        tap(pending)
        visible(app.navigationBars["Review report"])
        onScreen(text: scenario.teammate.uid)
        onScreen(text: scenario.details)
        let outcome = "Lounge suspension (7 days)"
        choose("review.outcome", value: outcome)
        choose("review.playerReason", value: "Disruptive conduct")
        enter(scenario.note, into: "review.reason")
        finishEditing("review.dismissKeyboard")
        tap(element("review.decision"))
        let prompt = app.alerts.firstMatch
        visible(prompt)
        XCTAssertTrue(prompt.staticTexts["Confirm the seven-day lounge suspension for this reported account?"].exists)
        tap(prompt.buttons["Confirm decision"])
        XCTAssertTrue(app.navigationBars["Review report"].waitForNonExistence(timeout: 25))
        let resolved = element("review.item." + id)
        reveal(resolved)
        XCTAssertTrue(resolved.label.contains(scenario.reason) && resolved.label.contains(outcome))
        logout()

        print("NEXUS_STAGE DENIAL")
        let secondRoom = "new-practice-space"
        XCTAssertNotEqual(secondRoom, scenario.room)
        try login(scenario.teammate, destination: "Reels")
        tryJoinPublicRoom(secondRoom)
        let deadline = element("lounge.restricted")
        reveal(deadline)
        XCTAssertTrue(deadline.label.contains("suspended from lounges"))
        XCTAssertTrue(deadline.label.contains("join again after"))
        XCTAssertFalse(element("lounge.leave").exists || element("lounge.personalState").exists)
        XCTAssertTrue(element("lounge.join").exists)
        onScreen(text: secondRoom)
        capture("05-lounge-denied")
        tap(element("lounge.notices"))
        visible(app.navigationBars["Account notices"])
        let notice = element("warning.notice." + id)
        reveal(notice)
        XCTAssertTrue(notice.label.contains(outcome) && notice.label.contains("Disruptive conduct"))
        XCTAssertFalse(notice.label.contains(scenario.player.uid) || notice.label.contains(scenario.details))
        XCTAssertFalse(element("warning.appeal." + id).exists)
        capture("06-private-reason")
        logout()

        print("NEXUS_STAGE ELIGIBLE")
        try login(scenario.player, destination: "Reels")
        tryJoinPublicRoom(secondRoom)
        reveal(element("lounge.leave"))
        let ownState = element("lounge.personalState")
        reveal(ownState)
        XCTAssertTrue(ownState.label.contains("Mic off"))
        XCTAssertFalse(element("lounge.restricted").exists || element("lounge.join").exists)
        onScreen(text: secondRoom)
        attach(Data(id.utf8), name: "enforced-report-id", type: "public.plain-text")
        capture("07-eligible-member")
    }

    @MainActor
    private func tryJoinPublicRoom(_ id: String) {
        tab("Play")
        tap(app.segmentedControls.buttons["Lounges"])
        enter(id, into: "lounge.code")
        tap(element("lounge.preview"))
        let join = element("lounge.join")
        reveal(join)
        onScreen(text: id)
        XCTAssertFalse(element("lounge.restricted").exists)
        tap(join)
    }
    #endif

    @MainActor
    func testPlayerSubmitsOriginalClip() throws {
        let scenario = try begin()
        print("NEXUS_STAGE UPLOAD")
        try login(scenario.player, destination: "Reels")
        tap(element("reels.upload"))
        visible(app.navigationBars["New highlight"])
        enter(scenario.caption, into: "upload.caption")
        finishEditing("upload.dismissKeyboard")
        tap(element("upload.sample"), reverse: true)
        tap(app.buttons["The second touch"])
        tap(element("upload.submit"))
        XCTAssertTrue(app.navigationBars["New highlight"].waitForNonExistence(timeout: 40))
        tap(element("reels.uploads"))
        let status = prefixed("upload.status.")
        reveal(status)
        let clip = String(status.identifier.dropFirst("upload.status.".count))
        XCTAssertEqual(UUID(uuidString: clip)?.uuidString.lowercased(), clip)
        XCTAssertTrue(status.label.contains("Awaiting review"))
        onScreen(text: scenario.caption)
        attach(Data(clip.utf8), name: "submitted-clip-id", type: "public.plain-text")
        capture("05-awaiting-review")
    }

    @MainActor
    func testReviewerApprovesAndSecondPlayerWatches() throws {
        let scenario = try begin()
        print("NEXUS_STAGE CLIP_REVIEW")
        try login(scenario.moderator, destination: "Reports")
        tap(element("review.clips"))
        visible(app.navigationBars["Review clips"])
        let preview = prefixed("review.preview.")
        reveal(preview)
        let clip = String(preview.identifier.dropFirst("review.preview.".count))
        XCTAssertEqual(UUID(uuidString: clip)?.uuidString.lowercased(), clip)
        onScreen(text: scenario.caption)
        let approve = element("review.approve." + clip)
        XCTAssertTrue(approve.waitForExistence(timeout: 8))
        XCTAssertFalse(approve.isEnabled, "Approval must wait for a successful preview")
        preview.tap()
        let playback = element("media.playing." + clip)
        onScreen(playback, timeout: 25)
        capture("06-review-playback")
        tap(approve)
        let confirmation = app.alerts.firstMatch
        visible(confirmation)
        XCTAssertTrue(confirmation.staticTexts["Publish this clip?"].exists)
        tap(confirmation.buttons["Publish clip"])
        XCTAssertTrue(app.staticTexts["Clip published."].waitForExistence(timeout: 25))
        XCTAssertTrue(approve.waitForNonExistence(timeout: 8))
        logout()

        print("NEXUS_STAGE VIEWER")
        try login(scenario.teammate, destination: "Reels")
        let play = element("media.play." + clip)
        reveal(play)
        XCTAssertEqual(play.label, "Play highlight " + scenario.caption)
        play.tap()
        onScreen(element("media.playing." + clip), timeout: 25)
        attach(Data(clip.utf8), name: "played-clip-id", type: "public.plain-text")
        capture("07-second-player-playback")
    }

    @MainActor
    private func checkParticipant(_ id: String, expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let person = element("sessions.person." + id)
        reveal(person, reverse: true, needsHit: false, file: file, line: line)
        XCTAssertTrue(person.wait(for: \.label, toEqual: expected, timeout: 15),
                      "This session did not resolve the correct participant", file: file, line: line)
        XCTAssertTrue(!person.frame.isEmpty && app.frame.contains(person.frame),
                      "The session participant is outside the screen", file: file, line: line)
    }

    @MainActor
    func testPlayerChecksQuoteReturnsFromCoachChatAndRequestsSession() throws {
        let scenario = try begin()
        print("NEXUS_STAGE SESSION_REQUEST")
        try login(scenario.player, destination: "Reels")
        tab("Coaches")
        let profile = element("coaches.profile." + scenario.coach.uid)
        reveal(profile)
        XCTAssertTrue(profile.label.contains("Dune Coach"))
        tap(profile)
        let first = prefixed("booking.slot.")
        reveal(first)
        let slot = first.identifier
        XCTAssertNotNil(Int(slot.dropFirst("booking.slot.".count)))
        tap(first)
        let focus = element("booking.focus")
        enter("Retake timing", into: "booking.focus")
        finishEditing("booking.keyboardDone")
        let review = element("booking.review")
        reveal(review)
        XCTAssertTrue(review.isEnabled)
        onScreen(text: "BD 6.000")
        onScreen(text: "BD 3.000")
        capture("08-session-quote")
        tap(element("coach.message"), reverse: true)
        visible(element("conversation.options." + scenario.coach.uid))
        visible(element("conversation.draft"))
        tap(element("conversation.close"))
        XCTAssertTrue(element("conversation.close").waitForNonExistence(timeout: 8))
        tab("Coaches")
        let restored = element(slot)
        reveal(restored)
        XCTAssertTrue(restored.wait(for: \.isSelected, toEqual: true, timeout: 8))
        reveal(focus)
        XCTAssertEqual(focus.value as? String, "Retake timing")
        tap(review)
        let submit = app.buttons["Send booking request"]
        visible(submit)
        onScreen(text: "BD 3.000")
        tap(submit)
        XCTAssertTrue(submit.waitForNonExistence(timeout: 8))
        let row = prefixed("sessions.status.")
        reveal(row)
        let request = String(row.identifier.dropFirst("sessions.status.".count))
        XCTAssertNotNil(UUID(uuidString: request))
        XCTAssertEqual(row.label, "Status: Pending coach confirmation")
        checkParticipant(request, expected: "Coach · Dune Coach")
        onScreen(text: "Retake timing")
        attach(Data(request.utf8), name: "requested-booking-id", type: "public.plain-text")
        capture("09-session-request")
    }

    @MainActor
    func testCoachConfirmsAndPlayerReopensTheSameSession() throws {
        let scenario = try begin()
        print("NEXUS_STAGE SESSION_CONFIRM")
        try login(scenario.coach, destination: "Studio")
        let pending = prefixed("sessions.status.")
        reveal(pending)
        let id = String(pending.identifier.dropFirst("sessions.status.".count))
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(pending.label, "Status: Pending coach confirmation")
        checkParticipant(id, expected: "Player · @DunePilot")
        onScreen(text: "Retake timing")
        let accept = element("sessions.accept." + id)
        tap(accept)
        let prompt = app.alerts["Accept this request?"]
        visible(prompt)
        tap(prompt.buttons["Cancel"])
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
        reveal(pending, reverse: true)
        XCTAssertEqual(pending.label, "Status: Pending coach confirmation")
        tap(accept)
        visible(prompt)
        tap(prompt.buttons["Confirm session"])
        let status = element("sessions.status." + id)
        XCTAssertTrue(accept.waitForNonExistence(timeout: 20))
        reveal(status, reverse: true)
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Status: Confirmed", timeout: 15))
        checkParticipant(id, expected: "Player · @DunePilot")
        capture("10-coach-confirmed")
        logout()
        try login(scenario.player, destination: "Reels")
        tab("Coaches")
        choose("sessions.page", value: "My sessions")
        reveal(status)
        XCTAssertEqual(status.label, "Status: Confirmed")
        checkParticipant(id, expected: "Coach · Dune Coach")
        onScreen(text: "Retake timing")
        onScreen(text: "BD 3.000")
        attach(Data(id.utf8), name: "confirmed-booking-id", type: "public.plain-text")
        capture("11-player-confirmed")
    }

    @MainActor
    private func login(_ person: Person, destination: String) throws {
        // Stop before entering any fixture if the local-service marker is absent.
        let service = element("auth.service")
        reveal(service)
        guard service.label == "Local Firebase emulator" else {
            XCTFail("Local service marker was absent")
            throw PracticeIssue.configuration
        }
        let email = app.textFields["auth.email"]
        let password = app.secureTextFields["auth.password"]
        tap(email, reverse: true)
        email.typeText(person.email)
        tap(password)
        password.typeText(person.password)
        let submit = app.buttons["auth.submit"]
        if !submit.isHittable { finishEditing("auth.dismissKeyboard") }
        reveal(submit)
        XCTAssertTrue(submit.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertEqual(submit.label, "Log in")
        print(app.keyboards.firstMatch.exists ? "NEXUS_LOGIN KEYBOARD_VISIBLE" : "NEXUS_LOGIN KEYBOARD_HIDDEN")
        XCTAssertTrue(submit.isHittable, "Log in must be reachable before tapping")
        submit.tap()
        let initial = app.tabBars.buttons[destination]
        XCTAssertTrue(initial.waitForExistence(timeout: 30))
        XCTAssertTrue(initial.wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertTrue(password.waitForNonExistence(timeout: 5))
        tab("Profile")
        let identity = element("account.identity")
        reveal(identity)
        guard (identity.value as? String) == person.uid else {
            XCTFail("Signed-in user did not match the intended disposable account")
            throw PracticeIssue.identity
        }
        tab(destination)
    }

    private enum PracticeIssue: Error { case configuration, identity }

    @MainActor
    private func logout() {
        tab("Profile")
        tap(element("account.logout"))
        XCTAssertTrue(app.secureTextFields["auth.password"].waitForExistence(timeout: 15))
    }

    @MainActor
    private func tab(_ title: String) {
        let button = app.tabBars.buttons[title]
        tap(button)
        XCTAssertTrue(button.wait(for: \.isSelected, toEqual: true, timeout: 8))
    }

    @MainActor
    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func prefixed(_ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    @MainActor
    private func choose(_ id: String, value: String) {
        tap(element(id))
        let option = app.buttons.matching(NSPredicate(format: "label == %@", value)).firstMatch
        if option.waitForExistence(timeout: 3) { tap(option) }
        else { tap(app.menuItems[value]) }
        onScreen(text: value)
    }

    @MainActor
    private func enter(_ value: String, into id: String) {
        let field = element(id)
        tap(field)
        field.typeText(value)
    }

    @MainActor
    private func finishEditing(_ id: String) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        let done = app.buttons[id]
        if done.waitForExistence(timeout: 1), done.isHittable {
            done.tap()
        } else if keyboard.buttons["Hide keyboard"].isHittable {
            keyboard.buttons["Hide keyboard"].tap()
        } else {
            scroll(reverse: true)
        }
        // Visibility of the next target gates interaction. Captures enforce an unobscured UI.
        _ = keyboard.waitForNonExistence(timeout: 2)
    }

    @MainActor
    private func scroll(reverse: Bool) {
        let keyboard = app.keyboards.firstMatch
        let frame = app.frame
        var end: CGFloat = 0.84
        if keyboard.exists, !keyboard.frame.isEmpty, frame.height > 0 {
            end = min(end, (keyboard.frame.minY - frame.minY) / frame.height - 0.035)
        }
        let start = max(0.18, end * 0.49)
        guard start < end else { return }
        // Begin inside the iPad reading column and outside the keyboard.
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: reverse ? start : end))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: reverse ? end : start))
        a.press(forDuration: 0.07, thenDragTo: b)
    }

    @MainActor
    private func reveal(_ control: XCUIElement, reverse: Bool = false, needsHit: Bool = true,
                        file: StaticString = #filePath, line: UInt = #line) {
        func reached() -> Bool {
            guard control.exists else { return false }
            if needsHit { return control.isHittable }
            return !control.frame.isEmpty && app.frame.contains(control.frame)
        }
        if control.waitForExistence(timeout: 4), reached() { return }
        for attempt in 0..<9 {
            if reached() { return }
            if control.exists && !control.frame.isEmpty {
                let bounds = app.frame
                scroll(reverse: control.frame.midY < bounds.minY + bounds.height * 0.28)
            } else {
                scroll(reverse: attempt < 6 ? reverse : !reverse)
            }
        }
        if needsHit { visible(control, file: file, line: line) }
        else { XCTAssertTrue(reached(), "Decision control is missing", file: file, line: line) }
    }

    @MainActor
    private func tap(_ control: XCUIElement, reverse: Bool = false,
                     file: StaticString = #filePath, line: UInt = #line) {
        reveal(control, reverse: reverse, file: file, line: line)
        XCTAssertTrue(control.wait(for: \.isEnabled, toEqual: true, timeout: 12),
                      "Action did not become enabled", file: file, line: line)
        XCTAssertTrue(control.isHittable, "Action is obscured", file: file, line: line)
        control.tap()
    }

    @MainActor
    private func visible(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(control.waitForExistence(timeout: 10), "Screen did not load", file: file, line: line)
        XCTAssertTrue(control.wait(for: \.isHittable, toEqual: true, timeout: 6), "Screen is obscured", file: file, line: line)
    }

    @MainActor
    private func onScreen(text: String, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let matches = app.descendants(matching: .any).matching(predicate)
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 6), "Expected screen text missing", file: file, line: line)
        XCTAssertTrue(matches.allElementsBoundByIndex.contains { !$0.frame.isEmpty && $0.frame.intersects(app.frame) },
                      "Expected text outside visible area", file: file, line: line)
    }

    @MainActor
    private func onScreen(_ item: XCUIElement, timeout: TimeInterval,
                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(item.waitForExistence(timeout: timeout), "Player never started advancing", file: file, line: line)
        XCTAssertTrue(!item.frame.isEmpty && app.frame.contains(item.frame), "Player status outside screen", file: file, line: line)
    }

    @MainActor
    private func capture(_ name: String) {
        guard app.keyboards.firstMatch.waitForNonExistence(timeout: 3),
              !app.secureTextFields.firstMatch.exists, !app.textFields["auth.email"].exists else {
            XCTFail("Input or authentication UI obscures the screen")
            return
        }
        attach(XCUIScreen.main.screenshot().pngRepresentation, name: name, type: "public.png")
    }

    private func attach(_ data: Data, name: String, type: String) {
        let item = XCTAttachment(data: data, uniformTypeIdentifier: type)
        item.name = name
        item.lifetime = .keepAlways
        add(item)
    }
}
#endif

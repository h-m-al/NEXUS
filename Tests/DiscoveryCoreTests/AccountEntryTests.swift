import Foundation
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor struct AccountEntryTests {
    @Test func recoveryChecksTheMailboxBeforeRequestingMail() {
        for address in ["p@no-domain", "p@domain.", "a@bad..test", "a@-invalid.test", ".p@example.test"] {
            let draft = AccountEntryDraft(action: .reset, email: address)
            #expect(!draft.validAddress && draft.issue != nil)
        }
        #expect(AccountEntryDraft(action: .reset, email: " team+test@example.test ").issue == nil)
    }

    @Test func resetErrorsAreActionableWithoutRequestingAPassword() async {
        let responses: [(Int, String, IdentityIssue)] = [
            (400, "INVALID_EMAIL", .invalidEmail), (429, "INVALID_EMAIL", .throttled),
            (400, "TOO_MANY_ATTEMPTS_TRY_LATER", .throttled), (400, "OPERATION_NOT_ALLOWED", .unavailable)
        ]
        for (status, code, expected) in responses {
            let service = FirebaseIdentityService(configuration: .emulator) { _ in
                (Data("{\"error\":{\"message\":\"\(code)\"}}".utf8), status)
            }
            await #expect(throws: expected) {
                try await FirebaseWorkspaceModel(account: service).requestReset(email: "visitor@example.test")
            }
            #expect(service.identity == nil)
            #expect(expected.errorDescription?.lowercased().contains("password") == false)
        }
    }

    @Test func switchingModesPreservesOnlyTheAddressAndNeverTrimsSecrets() {
        var form = AccountEntryDraft()
        form.email = "  visitor@example.test \n"
        form.password = " x "
        #expect(form.address == "visitor@example.test")
        #expect(form.issue == nil && form.password == " x ")
        form.select(.register)
        #expect(form.password.isEmpty && form.confirmation.isEmpty)
        form.password = "abcde"
        form.confirmation = "abcde"
        #expect(form.issue != nil)
        form.password = " abcde"
        #expect(form.issue != nil)
        form.confirmation = form.password
        #expect(form.issue == nil)
        form.select(.reset)
        #expect(form.password.isEmpty && form.confirmation.isEmpty)
        #expect(form.address == "visitor@example.test" && form.issue == nil)
        form.select(.login)
        #expect(form.issue != nil)
    }

    @Test func registrationCatchesMalformedDomainsWithoutChangingExistingLoginRules() {
        var draft = AccountEntryDraft(action: .register, password: "123456", confirmation: "123456")
        for bad in ["p@incomplete", ".pilot@example.test", "p..x@example.test", "p@.invalid", "p@domain.",
                    "p@ex..test", "p@-invalid.test", "p@invalid-.test", "p@example.test/path", "p\u{0}@example.test"] {
            draft.email = bad
            #expect(!draft.validAddress && draft.issue != nil)
        }
        draft.email = " pilot+team@game-lab.example.test "
        #expect(draft.issue == nil)
        draft.email = "p@incomplete"
        draft.select(.login)
        #expect(draft.validAddress && draft.password.isEmpty)
    }

    @Test func commonAddressMistakesCannotSubmitInAnyMode() {
        for email in ["", " ", "someone", "abc@", "@domain", "a@@test", "a b@test.com", "a@b\nc"] {
            for action in AccountEntryDraft.Action.allCases {
                let form = AccountEntryDraft(action: action, email: email, password: "123456", confirmation: "123456")
                #expect(!form.validAddress && form.issue != nil)
            }
        }
    }

    @Test func resetDoesNotDiscloseMissingOrDisabledAccountsAndDoesReportOutages() async throws {
        var notices = Set<String>()
        for code in ["OK", "EMAIL_NOT_FOUND", "USER_DISABLED"] {
            var requested = false
            let service = FirebaseIdentityService(configuration: .emulator) { request in
                requested = true
                #expect(request.url?.path.hasSuffix("accounts:sendOobCode") == true)
                let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
                #expect(body == ["requestType": "PASSWORD_RESET", "email": "visitor@example.test"])
                return (Data("{\"error\":{\"message\":\"\(code)\"}}".utf8), code == "OK" ? 200 : 400)
            }
            let model = FirebaseWorkspaceModel(account: service)
            notices.insert(try await model.requestReset(email: "visitor@example.test"))
            #expect(requested && service.identity == nil && model.identity == nil)
        }
        #expect(notices.count == 1)
        let down = FirebaseIdentityService(configuration: .emulator) { _ in (Data(), 503) }
        await #expect(throws: IdentityIssue.unavailable) {
            try await FirebaseWorkspaceModel(account: down).requestReset(email: "visitor@example.test")
        }
        let limited = FirebaseIdentityService(configuration: .emulator) { _ in (Data(), 429) }
        await #expect(throws: IdentityIssue.throttled) {
            try await FirebaseWorkspaceModel(account: limited).requestReset(email: "visitor@example.test")
        }
    }
}

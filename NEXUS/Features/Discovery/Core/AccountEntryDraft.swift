import Foundation

/// One validation path for toolbar, button and keyboard submission.
/// Do not trim a password or apply new-account rules to existing credentials.
nonisolated struct AccountEntryDraft: Equatable {
    enum Action: String, CaseIterable {
        case login = "Log in", register = "Create account", reset = "Reset"
        var title: String {
            switch self {
            case .login: "Welcome back"
            case .register: "Create account"
            case .reset: "Reset password"
            }
        }
    }

    var action: Action = .login
    var email = ""
    var password = ""
    var confirmation = ""

    var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    var validAddress: Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
              !address.contains(where: \.isWhitespace),
              address.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        // Keep login compatible with existing credentials. Both mail flows need
        // a deliverable address, even when recovery does not ask for a password.
        guard action != .login else { return true }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return !parts[0].hasPrefix(".") && !parts[0].hasSuffix(".") && !parts[0].contains("..")
            && labels.count >= 2 && labels.allSatisfy {
                !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasSuffix("-")
                    && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            }
    }

    var issue: String? {
        guard validAddress else { return action != .login ? "Enter a complete email address, such as player@example.com." : "Enter your email address, including the @ sign." }
        switch action {
        case .reset: return nil
        case .login: return password.isEmpty ? "Enter your password." : nil
        case .register:
            if password.count < 6 { return "Use at least 6 characters for your password." }
            if confirmation.isEmpty { return "Enter your password again to confirm it." }
            return password == confirmation ? nil : "The passwords differ."
        }
    }

    mutating func clearSecret() {
        password = ""
        confirmation = ""
    }

    mutating func select(_ next: Action) {
        guard action != next else { return }
        clearSecret()
        action = next
    }
}

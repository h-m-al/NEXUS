import Foundation
import Testing

/// Scope only tests that share one local Auth, Firestore and Realtime project.
/// Keep the competing requests *inside* each journey concurrent.
public struct LocalFirebase: TestTrait, TestScoping {
    public init() {}

    public func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? self : nil
    }

    public func provideScope(for test: Test, testCase: Test.Case?,
                             performing body: @Sendable () async throws -> Void) async throws {
        try await FirebaseCapacity.shared.run(body)
    }
}

private actor FirebaseCapacity {
    static let shared = FirebaseCapacity()
    private let limit = 3
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let diagnostic = ProcessInfo.processInfo.environment["NEXUS_QA_LOAD_LOG"] == "1"

    func run(_ work: @Sendable () async throws -> Void) async throws {
        if active < limit {
            active += 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
        // Transfer the permit directly to the oldest waiter. A cancelled waiter
        // returns its permit without making any requests.
        defer {
            if waiting.isEmpty { active -= 1 }
            else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        if diagnostic { print("Local Firebase journey started | permits in use \(active)") }
        try await work()
    }
}

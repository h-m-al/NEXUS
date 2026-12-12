import Foundation

@main
struct FirebaseLoungeStreamSmoke {
    enum Failure: Error { case unexpectedRoster, streamEnded, listenerFailedToStop }

    @MainActor
    static func watch(_ account: FirebaseIdentityService, room: String)
    -> (AsyncThrowingStream<LoungeRoster, Error>, Task<Void, Never>) {
        let updates = AsyncThrowingStream<LoungeRoster, Error>.makeStream(bufferingPolicy: .bufferingNewest(5))
        let task = Task { @MainActor in
            do {
                try await FirebaseLoungeService(account: account).observe(room: room) { state in
                    if case .live(let roster) = state { updates.continuation.yield(roster) }
                }
                updates.continuation.finish()
            } catch is CancellationError {
                updates.continuation.finish()
            } catch {
                updates.continuation.finish(throwing: error)
            }
        }
        return (updates.stream, task)
    }

    @MainActor
    static func expect(_ iterator: inout AsyncThrowingStream<LoungeRoster, Error>.Iterator, members: Set<String>, joined: Bool) async throws {
        guard let next = try await iterator.next() else { throw Failure.streamEnded }
        guard next.members == members && next.joined == joined else { throw Failure.unexpectedRoster }
    }

    @MainActor
    static func main() async throws {
        let suffix = UUID().uuidString
        let password = "A1" + UUID().uuidString
        let first = FirebaseIdentityService(configuration: .emulator)
        let second = FirebaseIdentityService(configuration: .emulator)
        let a = try await first.register(email: "lounge-a-\(suffix)@example.test", password: password)
        let b = try await second.register(email: "lounge-b-\(suffix)@example.test", password: password)
        let room = "lounge-\(suffix)"
        let (updatesA, listenA) = watch(first, room: room)
        let (updatesB, listenB) = watch(second, room: room)
        defer { listenA.cancel(); listenB.cancel() }
        var valuesA = updatesA.makeAsyncIterator()
        var valuesB = updatesB.makeAsyncIterator()
        try await expect(&valuesA, members: [], joined: false)
        try await expect(&valuesB, members: [], joined: false)
        print("PASS both authenticated subscriptions received the empty initial snapshot")
        let serviceA = FirebaseLoungeService(account: first)
        let serviceB = FirebaseLoungeService(account: second)
        try await serviceA.setJoined(true, room: room)
        try await expect(&valuesA, members: [a.userID], joined: true)
        try await expect(&valuesB, members: [a.userID], joined: false)
        print("PASS both connected observers received the first member joining without a snapshot GET")
        try await serviceB.setJoined(true, room: room)
        try await expect(&valuesA, members: [a.userID, b.userID], joined: true)
        try await expect(&valuesB, members: [a.userID, b.userID], joined: true)
        print("PASS both connected observers received the second member joining")
        try await serviceA.setJoined(false, room: room)
        try await expect(&valuesA, members: [b.userID], joined: false)
        try await expect(&valuesB, members: [b.userID], joined: true)
        print("PASS both connected observers received the first member leaving")
        first.signOut()
        await listenA.value
        guard try await valuesA.next() == nil else { throw Failure.listenerFailedToStop }
        print("PASS signing out terminated the first subscription before another write")
        try await serviceB.setJoined(false, room: room)
        try await expect(&valuesB, members: [], joined: false)
        listenB.cancel()
        await listenB.value
        print("PASS second observer received the empty room, and cancellation ended its stream")
    }
}

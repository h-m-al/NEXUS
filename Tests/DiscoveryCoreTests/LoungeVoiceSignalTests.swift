import Foundation
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor
struct LoungeVoiceSignalTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func joinedPlayersExchangeSetupAndLeavingRevokesAccess() async throws {
        let room = "voice-" + UUID().uuidString
        let alice = FirebaseIdentityService(configuration: .emulator)
        let bob = FirebaseIdentityService(configuration: .emulator)
        let a = try await alice.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let b = try await bob.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let first = FirebaseLoungeService(account: alice)
        let second = FirebaseLoungeService(account: bob)
        let id = UUID().uuidString.lowercased()
        let ready = ["session": id, "state": "ready"]
        await #expect(throws: CaseServiceIssue.denied) {
            _ = try await first.voiceSignal(room: room, peer: b.userID, writing: ready)
        }
        try await first.setJoined(true, room: room)
        try await second.setJoined(true, room: room)
        _ = try await first.voiceSignal(room: room, peer: b.userID, writing: ready)
        let received = try await second.voiceSignal(room: room, peer: a.userID) as? [String: Any]
        #expect(received?["session"] as? String == id)
        #expect(received?["stamp"] is NSNumber)
        try await second.setJoined(false, room: room)
        await #expect(throws: CaseServiceIssue.denied) { _ = try await first.voiceSignal(room: room, peer: b.userID) }
        _ = try await first.voiceSignal(room: room, peer: b.userID, writing: ["session":id,"state":"ended"])
    }
}

@Suite
struct VoiceControlTests {
    @Test func acknowledgedMuteCannotExpireDuringLaterUnmute() throws {
        let token = UUID()
        var call = VoiceControlState(token: token)
        let started = call.receive(.sending, revision: 1, token: token)
        #expect(started)
        let requestID = call.requestMute()
        let request = try #require(requestID)
        let duplicate = call.requestMute()
        #expect(duplicate == nil)
        #expect(call.needsShutdown(token: token, request: request))
        let muted = call.receive(.muted, revision: 2, token: token)
        #expect(muted)
        let reopened = call.receive(.sending, revision: 3, token: token)
        #expect(reopened)
        #expect(!call.needsShutdown(token: token, request: request))
        let nextID = call.requestMute()
        let next = try #require(nextID)
        #expect(!call.needsShutdown(token: token, request: request))
        #expect(call.needsShutdown(token: token, request: next))
        let deafened = call.receive(.deafened, revision: 4, token: token)
        #expect(deafened)
        #expect(!call.needsShutdown(token: token, request: next))
    }

    @Test func anotherCallCannotAcknowledgeAMuteOrStopANewCall() throws {
        let first = UUID(), next = UUID()
        var call = VoiceControlState(token: next)
        let enabling = call.receive(.requesting, revision: 2, token: next)
        #expect(enabling)
        #expect(!call.state.connected)
        let requestID = call.requestMute()
        let request = try #require(requestID)
        let otherCall = call.receive(.muted, revision: 3, token: first)
        #expect(!otherCall)
        let olderUpdate = call.receive(.muted, revision: 1, token: next)
        #expect(!olderUpdate)
        let duplicateUpdate = call.receive(.muted, revision: 2, token: next)
        #expect(!duplicateUpdate)
        #expect(!call.needsShutdown(token: first, request: request))
        #expect(call.needsShutdown(token: next, request: request))
        let listening = call.receive(.listener, revision: 4, token: next)
        #expect(listening)
        #expect(!call.needsShutdown(token: next, request: request))
        let alreadySilent = call.requestMute()
        #expect(alreadySilent == nil)
    }

    @Test func roomAndMinimizedBarShowOnlyConfirmedAudioState() throws {
        for state in [StudioCallState.ready, .muted, .requesting, .stopped] {
            #expect(state.symbol == "mic.slash.fill")
        }
        #expect(StudioCallState.listener.symbol == "headphones")
        #expect(StudioCallState.deafened.symbol == "speaker.slash.fill")
        let token = UUID()
        var state = VoiceControlState(token: token)
        let active = state.receive(.sending, revision: 1, token: token)
        #expect(active && state.state.symbol == "mic.fill")
        let request = state.requestMute()
        #expect(request != nil && state.pending && state.state.symbol == "mic.fill")
        let stale = state.receive(.muted, revision: 1, token: token)
        #expect(!stale && state.pending)
        let confirmed = state.receive(.muted, revision: 2, token: token)
        #expect(confirmed && !state.pending && state.state.symbol == "mic.slash.fill")
    }

    @Test func stoppedVoiceRejectsEvenAHigherRevision() {
        let token = UUID()
        var call = VoiceControlState(token: token)
        #expect(!call.state.connected)
        let alreadySilent = call.requestMute()
        #expect(alreadySilent == nil)
        let joined = call.receive(.muted, revision: 1, token: token)
        #expect(joined)
        #expect(call.state.connected)
        let closed = call.receive(.stopped, revision: 2, token: token)
        #expect(closed)
        let lateUpdate = call.receive(.sending, revision: 3, token: token)
        #expect(!lateUpdate)
        #expect(call.state == .stopped)
        let unnecessaryMute = call.requestMute()
        #expect(unnecessaryMute == nil)
    }
}

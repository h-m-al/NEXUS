import Foundation

/// Only the bundled voice client reports a running microphone. The native bar
/// can ask for silence but never convert a tap into permission to transmit.
nonisolated enum StudioCallState: String {
    case ready = "Connecting", requesting = "Starting mic", muted = "Muted", sending = "Mic on"
    case deafened = "Deafened", listener = "Listen-only", stopped = "Stopped"

    /// A live mic is never an optimistic icon. Only an acknowledged sending
    /// state may show it. Local voice labels remain explicitly local.
    var symbol: String {
        switch self {
        case .sending: "mic.fill"
        case .listener: "headphones"
        case .deafened: "speaker.slash.fill"
        case .ready, .requesting, .muted, .stopped: "mic.slash.fill"
        }
    }

    var connected: Bool {
        switch self {
        case .muted, .sending, .deafened, .listener: true
        case .ready, .requesting, .stopped: false
        }
    }
}

nonisolated struct VoiceControlState {
    let token: UUID
    private(set) var state = StudioCallState.ready
    private(set) var revision = 0
    private(set) var muteRequest = 0
    private(set) var pending = false

    mutating func receive(_ next: StudioCallState, revision: Int, token: UUID) -> Bool {
        guard self.token == token, self.revision < revision, state != .stopped else { return false }
        self.revision = revision
        state = next
        if next != .sending && next != .requesting { pending = false }
        return true
    }

    mutating func requestMute() -> Int? {
        guard !pending, state == .sending || state == .requesting else { return nil }
        muteRequest += 1
        pending = true
        return muteRequest
    }

    /// An acknowledgement ends exactly one deadline. Immediately unmuting in
    /// the foreground or starting a new call must not revive an expired timer.
    func needsShutdown(token: UUID, request: Int) -> Bool {
        pending && self.token == token && muteRequest == request
    }
}

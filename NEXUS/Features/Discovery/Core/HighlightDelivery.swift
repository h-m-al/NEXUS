import Foundation

/// Only the four team-owned catalogue assets may be resolved through the public video CDN.
nonisolated enum HighlightDelivery {
    static func cloudURL(assetID: String, cloud: String?) -> URL? {
        guard let cloud, (1...63).contains(cloud.utf8.count),
              cloud.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              ["val-retake", "ow-peel", "apex-ring", "rl-backboard"].contains(assetID) else { return nil }
        return URL(string: "https://res.cloudinary.com/\(cloud)/video/upload/nexus/sprint2/\(assetID).mp4")
    }
}

/// In-memory only. A feed keeps its place through a squad detour, never across
/// users. Completed clips start over. Withdrawn clips lose their position.
@MainActor
final class ReelPositions {
    private var seconds: [String: Double] = [:]
    private var available: Set<String>?

    func remember(_ key: String, time: Double, duration: Double) {
        // A player can release after a refresh has already withdrawn this
        // ID. Teardown may record time only for a still-available clip.
        guard available?.contains(key) != false,
              time.isFinite, time > 0, duration.isFinite, duration > 0, time < duration - 0.4 else {
            seconds.removeValue(forKey: key)
            return
        }
        seconds[key] = time
    }

    func resume(_ key: String) -> Double { seconds[key] ?? 0 }
    func retain(_ keys: Set<String>) {
        available = keys
        seconds = seconds.filter { keys.contains($0.key) }
    }
}

/// AVPlayer can enter .playing before the item advances. Require two finite
/// positions within the same play interval. A seek starts a new observation.
nonisolated struct PlaybackProgress {
    private var last: Double?

    mutating func advanced(to seconds: Double) -> Bool {
        guard seconds.isFinite, seconds >= 0 else { last = nil; return false }
        defer { last = seconds }
        guard let last else { return false }
        let step = seconds - last
        return step > 0 && step <= 1
    }
}

/// Issue a ticket before starting an asynchronous media request. A late result
/// cannot reclaim the output after a newer selection or a voice interruption.
nonisolated struct PlaybackArbiter {
    private(set) var owner: UUID?
    private var conversations = Set<UUID>()
    var voiceActive: Bool { !conversations.isEmpty }

    mutating func enterVoice(_ token: UUID) {
        conversations.insert(token)
        owner = nil
    }
    mutating func leaveVoice(_ token: UUID) { conversations.remove(token) }
    mutating func reserve() -> UUID? {
        guard !voiceActive else { return nil }
        let value = UUID()
        owner = value
        return value
    }
    func permits(_ token: UUID) -> Bool { owner == token && !voiceActive }
    mutating func release(_ token: UUID) {
        if owner == token { owner = nil }
    }
}

/// Elapsed playback is derived from the item clock. Live, loading or corrupt
/// durations have no determinate progress. Clamp the display after a seek.
nonisolated struct PlaybackClock: Equatable {
    let elapsed: Int
    let duration: Int
    let fraction: Double

    init?(time: Double, duration: Double) {
        guard duration.isFinite, duration > 0, duration < Double(Int32.max),
              time.isFinite, time >= 0 else { return nil }
        self.duration = Int(duration.rounded(.up))
        elapsed = time >= duration ? self.duration : Int(time)
        fraction = min(1, time / duration)
    }

    private func stamp(_ seconds: Int) -> String {
        let part = seconds % 60
        return "\(seconds / 60):" + (part < 10 ? "0" : "") + String(part)
    }

    var text: String { stamp(elapsed) + " / " + stamp(duration) }
}

/// The narrow row uses five 44pt targets separated by four 8pt gaps.
/// Each action is instantiated exactly once, so changing width or a bookmark
/// never substitutes a second copy of the button under a finger.
nonisolated enum ReelActions: Equatable {
    case compact, regular, roomy, stacked
    init(width: Double, large: Bool) {
        if !width.isFinite || large || width < 252 { self = .stacked }
        else if width < 308 { self = .compact }
        else if width < 460 { self = .regular }
        else { self = .roomy }
    }
    var namesVisible: Bool { self == .roomy || self == .stacked }
}

/// Decide once from the available reading width, then defer to the actual
/// card height. A long caption or expanded play must always be scrollable.
nonisolated struct ReelLayout: Equatable {
    let actions: ReelActions
    // A short card can show a glimpse of the next one. Only a card taller
    // than the available viewport should switch the deck to free scrolling.
    let pageHeight: Double?
    let cardHeight: Double?

    init(width: Double, height: Double, largeType: Bool, naturalScrolling: Bool) {
        let card = max(0, min(width - 32, 680))
        actions = ReelActions(width: card - 32, large: largeType)
        guard width.isFinite, height.isFinite, actions != .stacked, !naturalScrolling,
              height >= card / 1.6 + 384 else {
            pageHeight = nil
            cardHeight = nil
            return
        }
        let page = height - 16
        pageHeight = page
        cardHeight = min(page, card * 9 / 16 + 382)
    }

    static func overflows(_ measured: Double, page: Double) -> Bool {
        !measured.isFinite || measured > page + 0.5
    }
}

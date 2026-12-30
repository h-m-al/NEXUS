import Foundation
import CoreMedia
import AVFoundation
import AVFAudio
import AVKit
import Combine
import Observation
import SwiftUI

/// Own the output route once across all feed cells, previews and sheets. Losing
/// ownership releases the old decoder synchronously, before another can start.
@MainActor @Observable
final class StudioMediaFocus {
    static let shared = StudioMediaFocus()
    private var arbiter = PlaybackArbiter()
    var owner: UUID? { arbiter.owner }
    @ObservationIgnored private weak var current: AVPlayer?
    @ObservationIgnored private var positions: ReelPositions?
    @ObservationIgnored private var clipID = ""

    var voiceActive: Bool { arbiter.voiceActive }

    func enterVoice(_ token: UUID) {
        release(owner)
        arbiter.enterVoice(token)
    }

    func leaveVoice(_ token: UUID) { arbiter.leaveVoice(token) }

    func reserve() -> UUID? {
        guard !voiceActive else { return nil }
        release(owner)
        return arbiter.reserve()
    }

    func attach(_ player: AVPlayer, ticket: UUID, id: String, positions: ReelPositions?) -> Bool {
        guard arbiter.permits(ticket), current == nil else { return false }
        clipID = id
        current = player
        self.positions = positions
        return true
    }

    func release(_ token: UUID?) {
        guard let token, token == owner else { return }
        if let current {
            current.pause()
            if let item = current.currentItem, item.status == .readyToPlay {
                positions?.remember(clipID, time: current.currentTime().seconds, duration: item.duration.seconds)
            }
            current.replaceCurrentItem(with: nil)
        }
        current = nil
        arbiter.release(token)
        positions = nil
        clipID = ""
    }
}

enum StudioTrack: Equatable {
    case checking, available, silent, unknown
}

/// The video stays muted until its own track list resolves. An interruption or
/// disconnected headset always returns control to the user with audio muted.
@MainActor
struct StudioVideo: View {
    let player: AVPlayer
    let item: AVPlayerItem
    let clipID: String
    let initialTime: Double
    let advancing: Bool
    let playingID: String
    let videoLabel: String
    @Binding var muted: Bool
    let failed: () -> Void
    @State private var track = StudioTrack.checking
    @State private var waiting = false
    @State private var interrupted = false
    @State private var completed = false

    var body: some View {
        VStack(spacing: 0) {
            VideoPlayer(player: player)
                .aspectRatio(1.6, contentMode: .fit)
                .accessibilityLabel(videoLabel)
            // Keep transport, captions and the native full-screen affordance
            // independently reachable. Nothing is drawn across the gameplay.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    playbackState.fixedSize()
                    Spacer(minLength: 0)
                    clock
                    soundControl.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    playbackState
                    clock
                    soundControl
                }
            }
            .font(.caption.weight(.medium))
            .padding(.leading, 12).padding(.trailing, 6)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .foregroundStyle(.white)
        }
            .background(.black)
            .task(id: ObjectIdentifier(item)) {
                guard player.currentItem === item else { return }
                player.isMuted = true
                if initialTime.isFinite && initialTime > 0 {
                    _ = await player.seek(to: CMTime(seconds: initialTime, preferredTimescale: 600))
                }
                guard !Task.isCancelled, player.currentItem === item, !interrupted else { return }
                player.play()
                do {
                    let channels = try await item.asset.loadTracks(withMediaType: .audio)
                    guard !Task.isCancelled, player.currentItem === item else { return }
                    if track == .unknown { muted = true }
                    track = channels.isEmpty ? .silent : .available
                    player.isMuted = muted || channels.isEmpty || interrupted
                } catch {
                    guard !Task.isCancelled, player.currentItem === item else { return }
                    track = .unknown
                    player.isMuted = true
                }
            }
            .onChange(of: muted) { _, value in
                if player.currentItem === item { player.isMuted = value || interrupted || track != .available }
            }
            .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { state in
                guard player.currentItem === item else { return }
                waiting = state == .waitingToPlayAtSpecifiedRate
                if state == .playing { interrupted = false; completed = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
                .receive(on: RunLoop.main)) { _ in
                if player.currentItem === item { completed = true }
            }
            .task(id: track) {
                guard track == .checking else { return }
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                if !Task.isCancelled, player.currentItem === item, track == .checking { track = .unknown }
            }
            .task(id: waiting) {
                guard waiting else { return }
                do { try await Task.sleep(for: .seconds(18)) } catch { return }
                guard !Task.isCancelled, player.currentItem === item, player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
                failed()
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                .receive(on: RunLoop.main)) { notice in
                if let code = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                   code == AVAudioSession.InterruptionType.began.rawValue { interrupt() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                .receive(on: RunLoop.main)) { notice in
                if let code = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                   code == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { interrupt() }
            }
    }

    private func interrupt() {
        guard player.currentItem === item else { return }
        interrupted = true
        muted = true
        player.isMuted = true
        player.pause()
    }

    @ViewBuilder private var playbackState: some View {
        if advancing {
            Label("Playing", systemImage: "play.fill")
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(playingID)
        } else if waiting {
            Label("Loading", systemImage: "clock")
        } else if completed {
            Label("Finished", systemImage: "checkmark")
        } else if interrupted {
            Label("Interrupted", systemImage: "pause.fill")
        } else {
            Label("Paused", systemImage: "pause.fill")
        }
    }

    private var clock: some View {
        StudioPlayhead(player: player, item: item, advancing: advancing)
    }

    @ViewBuilder private var soundControl: some View {
        Group {
            switch track {
            case .checking:
                ProgressView().tint(.white).frame(width: 44, height: 44).accessibilityLabel("Checking audio")
            case .available:
                Button {
                    muted.toggle()
                } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 44, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(interrupted)
            .accessibilityLabel(muted ? "Turn sound on" : "Mute clip")
                .accessibilityIdentifier("clip.sound." + clipID)
            case .silent, .unknown:
                Text(track == .silent ? "No audio track" : "Audio unavailable")
                    .font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 7)
                    .accessibilityIdentifier("clip.track." + clipID)
            }
        }
        .foregroundStyle(.white)
        .background(.white.opacity(0.10), in: Capsule())
    }
}

/// Only this small readout refreshes while playing. No decoder, observer
/// token or timer is retained by the scrolling feed when a cell disappears.
@MainActor
private struct StudioPlayhead: View {
    let player: AVPlayer
    let item: AVPlayerItem
    let advancing: Bool
    @State private var seek = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: !advancing)) { _ in
            if player.currentItem === item, item.status == .readyToPlay,
               let time = PlaybackClock(time: player.currentTime().seconds, duration: item.duration.seconds) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        ProgressView(value: time.fraction)
                            .tint(.white).frame(minWidth: 46, maxWidth: 172).accessibilityHidden(true)
                        Text(time.text).monospacedDigit().fixedSize()
                    }
                    Text(time.text).monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Playback time")
                .accessibilityValue("\(time.elapsed) of \(time.duration) seconds")
            }
        }
        .id(seek)
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemTimeJumped, object: item)
            .receive(on: RunLoop.main)) { _ in
            if !advancing { seek += 1 }
        }
    }
}

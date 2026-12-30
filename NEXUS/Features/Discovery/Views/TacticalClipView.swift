import AVFoundation
import CoreMedia
import AVKit
import Combine
import Foundation
import SwiftUI
import UIKit

// Playback is opt-in. Losing focus, covering the feed or backgrounding releases the player.
struct TacticalClipView: View {
    let assetID: String
    let title: String
    let active: Bool
    let selected: Bool
    @Binding var muted: Bool
    let activate: () -> Void
    var bundledPlaybackOnly = false
    var positions: ReelPositions? = nil
    @State private var lease: UUID?
    @Environment(\.scenePhase) private var phase
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var advancing = false
    @State private var usingCloud = false

    private var remoteURL: URL? {
        let cloud = ProcessInfo.processInfo.environment["NEXUS_CLOUDINARY_CLOUD"]
            ?? (Bundle.main.object(forInfoDictionaryKey: "NexusCloudinaryCloud") as? String)
        return HighlightDelivery.cloudURL(assetID: assetID, cloud: cloud)
    }

    private func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: ext)
            ?? Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Media")
    }

    var body: some View {
        Group {
            if active, selected, let player, let item = player.currentItem {
                StudioVideo(player: player, item: item, clipID: assetID,
                            initialTime: positions?.resume(assetID) ?? 0, advancing: advancing,
                            playingID: "clip.playing." + assetID, videoLabel: "Tactical animation: \(title)",
                            muted: $muted) { fail(item) }
                    .observePlayback(player, item: item) { playing in
                        guard self.player === player, self.player?.currentItem === item else { return }
                        advancing = playing
                    }
                    .onReceive(item.publisher(for: \.status).receive(on: RunLoop.main)) { status in
                        if status == .failed { fail(item) }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
                        .receive(on: RunLoop.main)) { _ in fail(item) }
            } else {
                ZStack {
                    Color.black
                    if let poster = UIImage(named: assetID + "-poster.jpg") ?? UIImage(named: "Media/" + assetID + "-poster.jpg") {
                        Image(uiImage: poster).resizable().scaledToFit().accessibilityHidden(true)
                    }
                    if StudioMediaFocus.shared.voiceActive {
                        Label("Paused for voice", systemImage: "headphones")
                            .foregroundStyle(.white).padding(12).background(.black.opacity(0.82), in: Capsule())
                    } else if active && failed {
                        VStack(spacing: 8) {
                            Text("Playback interrupted").font(.callout.bold())
                                .foregroundStyle(.white).multilineTextAlignment(.center)
                            Button("Retry clip") { start() }
                            if usingCloud { Button("Play bundled copy") { start(offline: true) } }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(NexusTheme.accent)
                        .foregroundStyle(NexusTheme.onAccent)
                        .padding(12).background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 14))
                    } else if active {
                        Button { start() } label: {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 48)).symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.black.opacity(0.75)).padding(8)
                        }
                        .accessibilityLabel("Play tactical animation for \(title)")
                        .accessibilityIdentifier("clip.play." + assetID)
                    }
                }
                .aspectRatio(1.6, contentMode: .fit)
            }
        }
        .onChange(of: active) { _, focused in if !focused { stop() } }
        .onChange(of: selected) { _, selected in if !selected { stop() } }
        .onScrollVisibilityChange(threshold: 0.45) { visible in if !visible { stop() } }
        .onChange(of: StudioMediaFocus.shared.owner) { _, owner in
            if let lease, lease != owner { stop() }
        }
        .onChange(of: phase) { _, phase in if phase != .active { stop() } }
        .onDisappear { stop() }
    }

    private func start(offline: Bool = false) {
        let remote = (offline || bundledPlaybackOnly) ? nil : remoteURL
        usingCloud = remote != nil
        guard active, phase == .active, !StudioMediaFocus.shared.voiceActive,
              let url = remote ?? resource(assetID, "mp4") else { failed = true; return }
        if !bundledPlaybackOnly { UsageAnalytics.shared.clipPlaybackRequested() }
        failed = false
        activate()
        let focus = StudioMediaFocus.shared
        guard let token = focus.reserve() else { return }
        let next = AVPlayer(url: url)
        next.isMuted = true
        guard focus.attach(next, ticket: token, id: assetID, positions: positions) else {
            focus.release(token)
            return
        }
        lease = token
        player = next
    }

    private func fail(_ item: AVPlayerItem) {
        guard player?.currentItem === item else { return }
        stop()
        failed = true
    }

    private func stop() {
        advancing = false
        StudioMediaFocus.shared.release(lease)
        lease = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

/// Stop sampling as soon as the player's clock advances. A pause, stall or
/// replacement invalidates the old observation before it can report success.
@MainActor
private struct PlaybackMonitor: ViewModifier {
    let player: AVPlayer
    let item: AVPlayerItem
    let update: (Bool) -> Void
    @State private var interval: UUID?

    func body(content: Content) -> some View {
        content
            .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
                guard player.currentItem === item else { return }
                if status == .playing {
                    if interval == nil { interval = UUID() }
                } else {
                    interval = nil
                    update(false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemTimeJumped, object: item)
                .receive(on: RunLoop.main)) { _ in
                guard player.currentItem === item else { return }
                interval = player.timeControlStatus == .playing ? UUID() : nil
                update(false)
            }
            .task(id: interval) {
                guard let run = interval else { return }
                var clock = PlaybackProgress()
                while !Task.isCancelled, run == interval, player.currentItem === item,
                      player.timeControlStatus == .playing, item.status != .failed {
                    if item.status == .readyToPlay, clock.advanced(to: player.currentTime().seconds) {
                        update(true)
                        return
                    }
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                }
            }
    }
}

extension View {
    func observePlayback(_ player: AVPlayer, item: AVPlayerItem,
                         update: @escaping (Bool) -> Void) -> some View {
        modifier(PlaybackMonitor(player: player, item: item, update: update))
            .id(ObjectIdentifier(player))
    }
}

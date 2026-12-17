import AVFoundation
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
    @State private var player: AVPlayer?
    @State private var failed = false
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
        ZStack {
            Color.black
            if active, selected, let player, let item = player.currentItem {
                VideoPlayer(player: player)
                    .accessibilityLabel("Tactical animation: \(title)")
                    .onReceive(item.publisher(for: \.status).receive(on: RunLoop.main)) { status in
                        if status == .failed, self.player?.currentItem === item {
                            stop()
                            failed = true
                        }
                    }
            } else {
                if let poster = UIImage(named: assetID + "-poster.jpg") ?? UIImage(named: "Media/" + assetID + "-poster.jpg") {
                    Image(uiImage: poster).resizable().scaledToFit().accessibilityHidden(true)
                }
                if active && failed {
                    VStack {
                        Button("Retry clip") { start() }
                        if usingCloud { Button("Play bundled copy") { start(offline: true) } }
                    }.buttonStyle(.borderedProminent)
                } else if active {
                    Button { start() } label: {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 48)).symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.75)).padding(8)
                    }
                    .accessibilityLabel("Play tactical animation for \(title)")
                }
            }
        }
        .aspectRatio(1.6, contentMode: .fit)
        .overlay(alignment: .topTrailing) {
            if player != nil {
                Button {
                    muted.toggle()
                    player?.isMuted = muted
                } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(.white).padding(10).background(.black.opacity(0.75), in: Circle())
                }
                .accessibilityLabel(muted ? "Unmute clip" : "Mute clip")
                .frame(minWidth: 44, minHeight: 44).padding(4)
            }
        }
        .onChange(of: active) { _, focused in if !focused { stop() } }
        .onChange(of: selected) { _, selected in if !selected { stop() } }
        .onScrollVisibilityChange(threshold: 0.45) { visible in if !visible { stop() } }
        .onChange(of: muted) { _, value in player?.isMuted = value }
        .onDisappear { stop() }
    }

    private func start(offline: Bool = false) {
        let remote = (offline || bundledPlaybackOnly) ? nil : remoteURL
        usingCloud = remote != nil
        guard active, let url = remote ?? resource(assetID, "mp4") else { failed = true; return }
        if !bundledPlaybackOnly { UsageAnalytics.shared.clipPlaybackRequested() }
        failed = false
        activate()
        let next = AVPlayer(url: url)
        next.isMuted = muted
        player = next
        next.play()
    }

    private func stop() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

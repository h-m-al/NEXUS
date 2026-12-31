import AVFAudio
import Combine
import Foundation
import SwiftUI

@MainActor
struct LoungeDetailView: View {
    let model: CommunityViewModel
    let room: LoungeRoom
    @Environment(StudioLocalVoice.self) private var desk
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dismiss) private var dismiss
    @State private var input = RoomInputMonitor()
    @State private var inputTask: Task<Void, Never>?
    @State private var problem: String?
    @State private var confirmingLeave = false
    @State private var interrupted = false

    private var session: LoungeSession? {
        guard desk.room?.id == room.id else { return nil }
        return desk.session
    }

    private var inline: Bool { type >= .xxLarge || height == .compact }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StudioRoomHeading(name: room.title,
                                  details: [room.game.rawValue, room.language.rawValue, room.access.rawValue].joined(separator: " · "),
                                  bay: room.id == "voice-rl-doubles", local: true, identifier: "lounge.title." + room.id)
                if let session, let seat = session.seat {
                    joined(session, seat: seat)
                    if inline { controls(session, seat: seat) }
                } else if let active = desk.room, active.id != room.id, desk.session?.seat != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Already in a room", systemImage: "headphones").font(.headline)
                        Text("Leave your current room before joining this one.")
                            .foregroundStyle(NexusTheme.secondary)
                        Button("Return to " + active.title) { desk.resume() }
                            .buttonStyle(StudioAction())
                            .accessibilityIdentifier("lounge.returnToActive")
                    }
                    .padding(16).nexusSurface()
                } else {
                    entry
                }
                if let problem { NexusFeedback(message: problem, problem: true) }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .nexusReadingColumn()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !inline, let session, let seat = session.seat {
                controls(session, seat: seat)
                    .padding(.horizontal, 12).padding(.bottom, 6)
                    .frame(maxWidth: 720).background(NexusTheme.background)
            }
        }
        .navigationTitle("Lounge")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if session != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Minimise", systemImage: "arrow.down.right.and.arrow.up.left") {
                        stopInput()
                        let inSheet = desk.presenting
                        desk.minimize()
                        if !inSheet { dismiss() }
                    }.accessibilityIdentifier("lounge.minimize")
                }
            }
        }
        .alert("Leave " + room.title + "?", isPresented: $confirmingLeave) {
            Button("Leave lounge", role: .destructive) { leave() }
            Button("Stay", role: .cancel) {}
        } message: {
            Text(room.squadID == nil ? "The local microphone check will stop." : "Voice will stop. You’ll keep your squad seat.")
        }
        .onAppear { if session != nil { desk.minimized = false } }
        .onChange(of: phase) { _, next in
            if next == .background { interrupt() }
            else if next == .inactive && input.running { stopInput() }
        }
        .onChange(of: session?.participants.isEmpty) { _, empty in
            if empty == true { interrupt() }
            if empty == nil { stopInput() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)) { note in
            if let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: raw) == .began { interrupt() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: RunLoop.main)) { _ in
            input.mediaServicesDidReset()
            interrupt()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)) { note in
            if input.running, let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable { interrupt() }
        }
        .onDisappear {
            stopInput()
            // Back and tab changes hide this view. Only a confirmed Leave,
            // interruption, revoked seat or session teardown ends membership.
            if !desk.minimized && session != nil { desk.minimize() }
        }
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 12) {
            if interrupted {
                Label(LocalMicGuide.text(interrupted: true), systemImage: "pause.circle")
                    .foregroundStyle(NexusTheme.gold)
            }
            StudioPair {
                HStack(spacing: 8) {
                    Image(systemName: "mic.slash.fill").accessibilityHidden(true)
                    Text("Join muted").accessibilityIdentifier("lounge.entry." + room.id)
                }
                .font(.headline)
            } second: {
                Text("Capacity \(room.capacity)").font(.subheadline).foregroundStyle(NexusTheme.secondary)
            }
            Text("You’ll join muted. Unmute to test your mic locally. No audio is sent to other players.")
                .font(.subheadline).foregroundStyle(NexusTheme.secondary)
            Button(interrupted ? "Reconnect locally" : "Join local room") {
                do {
                    try desk.join(room, model: model)
                    interrupted = false
                    problem = nil
                } catch { problem = error.localizedDescription }
            }
            .buttonStyle(StudioAction()).accessibilityIdentifier("lounge.join." + room.id)
            if room.squadID != nil {
                Button("Back to squad") { dismiss() }.frame(minHeight: 44)
                    .accessibilityIdentifier("lounge.back." + room.id)
            }
        }
        .padding(16).nexusSurface()
    }

    @ViewBuilder private func joined(_ current: LoungeSession, seat: LoungeSeat) -> some View {
        let members = current.participants
        let muted = seat.muted || !input.running
        let status = seat.deafened ? "You · Deafened" : muted ? "You · Mic off" : "You · Mic on"
        StudioPair {
            HStack(spacing: 8) {
                Image(systemName: seat.deafened ? "speaker.slash.fill" : muted ? "mic.slash.fill" : "mic.fill")
                    .accessibilityHidden(true)
                Text(verbatim: status)
                    .accessibilityIdentifier("lounge.audio." + room.id)
                    .accessibilityValue(seat.deafened ? "Deafened" : muted ? "Muted" : "Unmuted")
            }
            .font(.headline).foregroundStyle(NexusTheme.accent)
        } second: {
            Text("\(members.count) / \(room.capacity) in voice").font(.subheadline).monospacedDigit()
        }
        LazyVGrid(columns: type.isAccessibilitySize ? [GridItem(.flexible())] :
                    [GridItem(.adaptive(minimum: 124), spacing: 12)], spacing: 12) {
            ForEach(members) { member in
                let mine = member.persona == current.persona
                let name = model.directory.snapshot(for: member.persona).profile.username
                let off = member.muted || (mine && !input.running)
                VStack(spacing: 10) {
                    Image(member.persona == "player" ? "BayPilot" : "BayFox")
                        .resizable().scaledToFit().frame(width: 76, height: 76).clipShape(Circle())
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: member.deafened ? "speaker.slash.fill" : off ? "mic.slash.fill" : "mic.fill")
                                .font(.body.bold()).padding(6).background(NexusTheme.raised, in: Circle())
                        }.accessibilityHidden(true)
                    Text(mine ? "You" : "@" + name).font(.headline)
                    Text(member.deafened ? "Deafened" : off ? "Muted" : "Local input")
                        .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 154).padding(10).nexusSurface()
                .accessibilityElement(children: .combine)
            }
            if room.capacity == 2 && members.count == 1 {
                Label("Open voice seat", systemImage: "person.crop.circle.badge.plus")
                    .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 154).padding(10).nexusSurface()
            }
        }
        Text(LocalMicGuide.text(deafened: seat.deafened, requesting: input.requesting,
                                unavailable: input.message != nil, active: !muted))
            .accessibilityIdentifier("lounge.audioHelp")
            .font(.footnote).foregroundStyle(NexusTheme.secondary)
        if input.running {
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let level = input.peak.level()
                ProgressView(value: level) { Text("Local input level") }
                    .accessibilityValue(level > 0.2 ? "Input detected" : "Quiet")
            }
        }
        if !seat.deafened, let message = input.message { NexusFeedback(message: message, problem: true) }
    }

    private func controls(_ current: LoungeSession, seat: LoungeSeat) -> some View {
        StudioVoiceControls(muted: seat.muted || !input.running, deafened: seat.deafened,
                            requesting: input.requesting) {
            if !seat.muted { stopInput(); return }
            guard !seat.deafened, inputTask == nil else { return }
            inputTask = Task { @MainActor in
                await input.start()
                guard !Task.isCancelled else { return }
                inputTask = nil
                guard current.seat?.id == seat.id, current.seat?.deafened == false, !desk.minimized,
                      !current.participants.isEmpty, input.running, phase != .background else {
                    stopInput()
                    return
                }
                current.setAudio(muted: false, deafened: false)
            }
        } deafen: {
            stopInput()
            current.setAudio(muted: true, deafened: !seat.deafened)
        } leave: { confirmingLeave = true }
    }

    private func stopInput() {
        inputTask?.cancel()
        inputTask = nil
        input.stop()
        if let session, let seat = session.seat {
            session.setAudio(muted: true, deafened: seat.deafened)
        }
    }

    private func interrupt() {
        guard session != nil else { return }
        interrupted = true
        leave()
    }

    private func leave() {
        stopInput()
        input.clearFeedback()
        if session != nil { desk.close() }
    }
}

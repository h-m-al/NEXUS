import AVFAudio
import Combine
import Foundation
import SwiftUI

struct LoungeDetailView: View {
    let model: CommunityViewModel
    let room: LoungeRoom
    let startMuted: Bool
    @State private var session: LoungeSession
    @State private var input = RoomInputMonitor()
    @State private var inputTask: Task<Void, Never>?
    @State private var problem: String?
    @Environment(\.scenePhase) private var scenePhase

    init(model: CommunityViewModel, room: LoungeRoom, startMuted: Bool = true) {
        self.model = model
        self.room = room
        self.startMuted = startMuted
        _session = State(initialValue: LoungeSession(persona: model.personaID, roomID: room.id,
                                                      service: LocalLoungeService.shared, state: model.readDirectory))
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    NexusBadge("Device-local lounge")
                    Text(room.title).font(.title.bold())
                    Text([room.game.rawValue, room.language.rawValue, room.access.rawValue].joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }.padding(.vertical, 6)
            } footer: {
                Text("Attendance and controls are local. Microphone checks use this device. Audio is never sent to another participant.")
            }
            if session.phase == .joined, let seat = session.seat {
                Section("Room controls") {
                    Button {
                        if !seat.muted { stopInput() }
                        session.setAudio(muted: !seat.muted, deafened: false)
                    } label: { Label(seat.muted ? "Unmute local seat" : "Mute local seat",
                                     systemImage: seat.muted ? "mic.slash" : "mic") }
                    .disabled(seat.deafened)
                    Toggle("Deafen local seat", isOn: Binding(
                        get: { seat.deafened },
                        set: { enabled in
                            if enabled { stopInput() }
                            session.setAudio(muted: seat.muted || enabled, deafened: enabled)
                        }
                    ))
                }
                Section("Microphone self-check") {
                    if input.running {
                        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                            let level = input.peak.level()
                            ProgressView(value: level) { Text("Input level") }
                                .accessibilityValue(level > 0.2 ? "Input detected" : "Quiet")
                        }
                        Button("Stop microphone check") { stopInput() }
                    } else {
                        Button(input.requesting ? "Requesting access…" : "Check my microphone") {
                            inputTask = Task { await input.start() }
                        }
                        .disabled(input.requesting || seat.muted || seat.deafened)
                        if seat.muted { Text("Unmute your local seat to check input.").font(.footnote) }
                    }
                    if let message = input.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
                Section {
                    Button("Leave lounge", role: .destructive) { leave() }
                }
            } else {
                Section {
                    if session.phase == .interrupted {
                        Label("Local connection paused", systemImage: "pause.circle")
                            .foregroundStyle(NexusTheme.gold)
                    }
                    Button(session.phase == .interrupted ? "Reconnect locally" : "Join local room") {
                        do {
                            try session.join(muted: startMuted)
                            problem = nil
                        } catch { problem = error.localizedDescription }
                    }
                }
            }
            if let problem { Text(problem).foregroundStyle(NexusTheme.danger) }
            if session.phase == .joined {
                let members = session.participants
                Section("Local seats · \(members.count)/\(room.capacity)") {
                    ForEach(members) { member in
                        let name = model.directory.snapshot(for: member.persona).profile.username
                        LabeledContent {
                            Text(member.deafened ? "Deafened" : (member.muted ? "Muted" : "Unmuted"))
                                .foregroundStyle(.secondary)
                        } label: {
                            Label("@" + name, systemImage: "person.crop.circle")
                        }
                    }
                }
            } else {
                Section("Participants") {
                    LabeledContent("Room capacity", value: "\(room.capacity)")
                    Text("Join to see local participants.").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Lounge")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { interrupt() }
        }
        .onChange(of: session.participants.isEmpty) { _, empty in
            if empty, session.phase == .joined { interrupt() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: raw) == .began { interrupt() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in
            inputTask?.cancel()
            inputTask = nil
            input.mediaServicesDidReset()
            session.interrupt()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if input.running, let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable { interrupt() }
        }
        .onDisappear { leave() }
    }

    private func stopInput() {
        inputTask?.cancel()
        inputTask = nil
        input.stop()
    }

    private func interrupt() {
        stopInput()
        session.interrupt()
    }

    private func leave() {
        stopInput()
        session.leave()
    }
}

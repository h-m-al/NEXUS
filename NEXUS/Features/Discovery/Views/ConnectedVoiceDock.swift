import AVFAudio
import Combine
import Foundation
import Observation
import SwiftUI

@MainActor @Observable
final class StudioCall {
    struct Member: Identifiable {
        let id: String
        let label: String
        let room: String
    }

    struct Connection {
        let token = UUID()
        let person: Member
        let title: String
        let owner: String
    }

    private(set) var connection: Connection?
    private var controls: VoiceControlState?
    private(set) var confirmedMutes = 0
    var state: StudioCallState { controls?.state ?? .stopped }
    var muteRequest: Int { controls?.muteRequest ?? 0 }
    var muting: Bool { controls?.pending == true }
    var minimized = false
    var notice: String?
    var suspensionEnd: Date?

    func start(person: Member, title: String, owner: String) {
        guard connection == nil, person.id != owner else { return }
        let next = Connection(person: person, title: title, owner: owner)
        notice = nil
        suspensionEnd = nil
        controls = VoiceControlState(token: next.token)
        minimized = false
        connection = next
        StudioMediaFocus.shared.enterVoice(next.token)
    }

    func update(_ next: StudioCallState, revision: Int, token: UUID) {
        let wasLive = state == .sending
        guard controls?.receive(next, revision: revision, token: token) == true else { return }
        if wasLive, next == .muted || next == .deafened { confirmedMutes += 1 }
        if next == .stopped { minimized = false }
    }

    func mute() {
        guard let token = connection?.token, let request = controls?.requestMute() else { return }
        // No acknowledgement is unsafe. Dismantle WebKit, which forces capture off.
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if self?.controls?.needsShutdown(token: token, request: request) == true {
                self?.stop("Mute could not be confirmed. Voice stopped.")
            }
        }
    }

    func stop(_ message: String? = nil) {
        if let connection { StudioMediaFocus.shared.leaveVoice(connection.token) }
        connection = nil
        controls = nil
        minimized = false
        notice = message
    }
}

/// Keep one WKWebView mounted in the account workspace. Moving among tabs must
/// not request capture again or create a second WebRTC connection.
@MainActor
struct ConnectedVoiceDock: ViewModifier {
    let model: FirebaseWorkspaceModel
    @State private var call = StudioCall()
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    private var expanded: Bool { call.connection != nil && !call.minimized }

    func body(content: Content) -> some View {
        content
            .environment(call)
            .accessibilityHidden(expanded)
            .allowsHitTesting(!expanded)
            .nexusVoiceAccessory(visible: call.minimized && call.connection != nil,
                                  largeText: type.isAccessibilitySize) {
                if call.minimized, let current = call.connection {
                    StudioMicBar(title: current.title, state: call.state,
                                 muting: call.muting, show: { call.minimized = false },
                                 mute: call.mute)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if call.connection == nil, let message = call.notice {
                    HStack {
                        Text(message).font(.subheadline)
                        Spacer()
                        Button("Dismiss") { call.notice = nil }.frame(minHeight: 44)
                    }.padding(.horizontal).background(NexusTheme.raised)
                }
            }
            .overlay(alignment: .bottom) {
                if let current = call.connection {
                    surface(current).id(current.token)
                        .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : 1)
                        .clipped()
                        .allowsHitTesting(expanded)
                        .accessibilityHidden(!expanded)
                }
            }
            .sensoryFeedback(.selection, trigger: call.confirmedMutes)
            .onChange(of: model.account.identity?.userID) { _, uid in
                if let current = call.connection, current.owner != uid { call.stop() }
            }
            .onChange(of: phase) { _, value in
                if value == .inactive, call.state == .sending { call.mute() }
                if value == .background { interrupt("Voice stopped in the background. Reconnect from the room.") }
            }
            .onChange(of: call.state) { _, state in
                // A successful mic acknowledgement can arrive after the app became inactive.
                if phase != .active && state == .sending { call.mute() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                .receive(on: RunLoop.main)) { notification in
                if let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                   AVAudioSession.InterruptionType(rawValue: raw) == .began {
                    interrupt("Audio was interrupted. Reconnect muted from the room.")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                .receive(on: RunLoop.main)) { notification in
                if let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                   AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable {
                    interrupt("The audio route disconnected. Choose a member to reconnect.")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
                .receive(on: RunLoop.main)) { _ in interrupt("Audio restarted. Choose a member to reconnect.") }
            .onDisappear { call.stop() }
    }

    private func interrupt(_ message: String) {
        if call.connection != nil { call.stop(message) }
    }

    private func surface(_ current: StudioCall.Connection) -> some View {
        VStack(spacing: 0) {
            if expanded {
                let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 16))
                layout {
                    Button("Close voice", systemImage: "xmark.circle") {
                        call.stop("Voice closed. You kept your room membership.")
                    }.frame(minHeight: 44).accessibilityIdentifier("voice.close")
                    if !type.isAccessibilitySize { Spacer() }
                    Button("Minimise", systemImage: "chevron.down") {
                        if call.state.connected { call.minimized = true }
                    }.disabled(!call.state.connected).frame(minHeight: 44)
                        .accessibilityIdentifier("voice.minimize")
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal)
            }
            LoungeVoiceView(account: model.account, room: current.person.room, displayTitle: current.title,
                            peer: current.person.id, label: current.person.label, muteRequest: call.muteRequest,
                            minimized: call.minimized, sending: call.state == .sending,
                            onState: { call.update($0, revision: $1, token: current.token) }, onFailure: {
                if call.connection?.token == current.token { call.stop("Voice controls stopped. Choose a member to reconnect.") }
            }, onSuspension: { end in
                if call.connection?.token == current.token { call.suspensionEnd = end }
            }, onLeave: {
                if call.connection?.token == current.token { call.stop("You left this lounge.") }
            })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NexusTheme.background)
    }
}

/// A modal can obscure the microphone bar. Preserve the call, but stop
/// transmitting before the player edits a profile, writes a private message,
/// makes a report or reviews any other sheet. Never auto-unmute on dismissal.
private struct StudioPrivateTask: ViewModifier {
    @Environment(StudioCall.self) private var voice: StudioCall?

    func body(content: Content) -> some View {
        content
            .onChange(of: voice?.minimized == true ? voice?.state : nil, initial: true) { _, state in
                if state == .sending || state == .requesting {
                    voice?.mute()
                }
            }
    }
}

extension View {
    @MainActor func muteForPrivateTask() -> some View {
        modifier(StudioPrivateTask())
    }

    @MainActor func studioSheet<Item: Identifiable, Panel: View>(
        item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Panel
    ) -> some View {
        sheet(item: item, onDismiss: onDismiss) { value in
            content(value).studioAppearance().muteForPrivateTask()
        }
    }

    @MainActor func studioSheet<Panel: View>(
        isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            content().studioAppearance().muteForPrivateTask()
        }
    }
}

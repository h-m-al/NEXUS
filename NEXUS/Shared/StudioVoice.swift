import AVFAudio
import Combine
import Foundation
import Observation
import SwiftUI

struct StudioRoomHeading: View {
    let name: String
    let details: String
    let bay: Bool
    let local: Bool
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if bay {
                Image("BayBay").resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityHidden(true)
            }
            Label(local ? "Local demo" : "Room membership", systemImage: local ? "iphone" : "person.2.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(NexusTheme.accent)
            Text(name).font(.title2.bold()).foregroundStyle(NexusTheme.text)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier(identifier)
            Text(details).font(.subheadline).foregroundStyle(NexusTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
    }
}

struct StudioVoiceControls: View {
    let muted: Bool
    let deafened: Bool
    let requesting: Bool
    let mic: () -> Void
    let deafen: () -> Void
    let leave: () -> Void
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.nexusQuietMotion) private var quiet

    var body: some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                      : AnyLayout(HStackLayout(alignment: .top, spacing: 6))
        layout {
            control(requesting ? "Checking…" : deafened ? "Mic off" : muted ? "Unmute" : "Mute",
                    muted ? "mic.slash.fill" : "mic.fill", muted ? NexusTheme.text : NexusTheme.accent, mic)
                .accessibilityLabel(muted ? "Unmute local seat" : "Mute local seat")
                .accessibilityHint("Local microphone check only. No sound is sent.")
                .disabled(deafened || requesting)
            control(deafened ? "Undeafen" : "Deafen", deafened ? "speaker.slash.fill" : "headphones",
                    deafened ? NexusTheme.gold : NexusTheme.text, deafen)
                .accessibilityIdentifier("lounge.deafen")
            control("Leave lounge", "phone.down.fill", NexusTheme.danger, leave)
        }
        .buttonStyle(.plain)
        .padding(10).nexusSurface(cornerRadius: 22)
        .animation(NexusMotion.response(reduced: reduced || quiet), value: muted)
    }

    private func control(_ name: String, _ symbol: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        let layout = type >= .xxLarge ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 7))
        return Button(action: action) {
            layout {
                Image(systemName: symbol).font(.title2).foregroundStyle(tint)
                    .frame(width: 48, height: 48).background(NexusTheme.raised, in: Circle())
                    .accessibilityHidden(true)
                Text(name).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(tint)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: type >= .xxLarge ? .leading : .center)
            .contentShape(.rect)
        }.accessibilityLabel(name)
    }
}

// Keep the tab view mounted across every mute, reconnect and tab change.
// Use the native accessory above the tab bar. Older runtimes and large text
// use a top inset so the call never competes with the bottom navigation.
extension View {
    @ViewBuilder func nexusVoiceAccessory<Bar: View>(
        visible: Bool, largeText: Bool, @ViewBuilder bar: () -> Bar
    ) -> some View {
        if #available(iOS 26.1, *), !largeText {
            self.tabViewBottomAccessory(isEnabled: visible) { bar() }
        } else {
            self.safeAreaInset(edge: .top, spacing: 0) {
                if visible { bar() }
            }
        }
    }
}

struct StudioMicBar: View {
    let title: String
    let state: StudioCallState
    var local = false
    var muting = false
    let show: () -> Void
    let mute: () -> Void
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.nexusQuietMotion) private var quiet
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var sending: Bool { state == .sending }
    private var status: String {
        if local { return state == .deafened ? "Local · Deafened" : sending ? "Local · Mic test" : "Local · Mic off" }
        return muting ? state.rawValue + " · Muting…" : state.rawValue
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: show) {
                HStack(spacing: 10) {
                    Image(systemName: state.symbol)
                        .font(.title3)
                        .foregroundStyle(sending ? NexusTheme.gold : NexusTheme.accent)
                        .contentTransition(reduced || quiet ? .identity : .symbolEffect(.replace))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.subheadline.weight(.semibold)).lineLimit(type.isAccessibilitySize ? 2 : 1)
                        Text(status).font(.caption.weight(.medium))
                            .foregroundStyle(sending ? NexusTheme.gold : NexusTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if !sending {
                        Image(systemName: "chevron.up").font(.callout.bold())
                            .foregroundStyle(NexusTheme.secondary).accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Return to lounge · " + title)
            .accessibilityValue(status)
            .accessibilityIdentifier("lounge.resume")
            if sending {
                Button(action: mute) {
                    Image(systemName: "mic.slash.fill").font(.headline).frame(minWidth: 48, minHeight: 48)
                        .foregroundStyle(NexusTheme.onAccent).background(NexusTheme.accent, in: Circle())
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(muting)
                .accessibilityLabel(muting ? "Waiting for mute confirmation" : "Mute microphone now")
                .accessibilityIdentifier("lounge.quickMute")
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: 720).background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 6)
        .animation(NexusMotion.response(reduced: reduced || quiet), value: state)
    }
}

/// Only a local membership can survive minimisation. Never hold a microphone
/// test behind a hidden screen. A fresh permission check is needed to unmute.
@MainActor @Observable
final class StudioLocalVoice {
    var room: LoungeRoom?
    var session: LoungeSession?
    var minimized = false
    var presenting = false
    private let token = UUID()

    func join(_ room: LoungeRoom, model: CommunityViewModel) throws {
        if let previous = session {
            if previous.participants.isEmpty { close() }
            else if previous.roomID == room.id { minimized = false; return }
            else { throw LoungeError.alreadyConnected }
        }
        let next = LoungeSession(persona: model.personaID, roomID: room.id, service: LocalLoungeService.shared,
                                 state: model.readDirectory)
        try next.join(muted: true)
        session = next
        self.room = room
        minimized = false
        StudioMediaFocus.shared.enterVoice(token)
    }

    func resume() {
        guard let session, !session.participants.isEmpty else { close(); return }
        minimized = false
        presenting = true
    }

    func minimize() {
        guard let session else { return }
        session.setAudio(muted: true, deafened: session.seat?.deafened == true)
        minimized = true
        presenting = false
    }

    func close() {
        session?.leave()
        StudioMediaFocus.shared.leaveVoice(token)
        session = nil
        room = nil
        minimized = false
        presenting = false
    }
}

struct LocalVoiceDock: ViewModifier {
    let model: CommunityViewModel
    @State private var desk = StudioLocalVoice()
    @Environment(\.dynamicTypeSize) private var dockSize
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .environment(desk)
            .nexusVoiceAccessory(visible: desk.minimized && desk.session?.seat != nil,
                                  largeText: dockSize.isAccessibilitySize) {
                if desk.minimized, let room = desk.room, let session = desk.session, let seat = session.seat {
                    StudioMicBar(title: room.title, state: seat.deafened ? .deafened : seat.muted ? .muted : .sending,
                                 local: true, show: { desk.resume() }, mute: { session.setAudio(muted: true, deafened: seat.deafened) })
                }
            }
            .studioSheet(isPresented: Binding(get: { desk.presenting }, set: { desk.presenting = $0 })) {
                if let room = desk.room {
                    NavigationStack {
                        LoungeDetailView(model: model, room: room)
                    }
                    .environment(desk)
                    .interactiveDismissDisabled()

                }
            }
            .onChange(of: desk.session?.participants.isEmpty) { _, empty in
                if empty == true { desk.close() }
            }
            .onChange(of: phase) { _, next in if next == .background && desk.minimized { desk.close() } }
            .onDisappear { desk.close() }
    }
}

import Combine
import Foundation
import SwiftUI

@MainActor
struct ContentView: View {
    let services: NexusServices

    var body: some View {
        if let role = services.session.role {
            DemoWorkspace(role: role, services: services)
                .id(role)
        } else {
            SprintAccessView(model: services.session)
        }
    }
}

private enum WorkspaceTab: Hashable { case feed, play, coaching, inbox, profile, reports, verify }
private enum ProfileDestination: String, Identifiable {
    case saved, progress, settings, demoRole
    var id: Self { self }
}

@MainActor
private struct DemoWorkspace: View {
    let role: DemoRole
    let services: NexusServices
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var community: CommunityViewModel
    @State private var settings: DeviceSettingsModel
    @State private var selectedTab: WorkspaceTab
    @State private var profileDestination: ProfileDestination?
    @State private var pendingRole: DemoRole?
    @State private var inboxPeer: String?
    @State private var inboxRequest = UUID()
    @State private var affinity: [String] = []
    @State private var unread = 0
    @State private var discoverablePeer: String?
    @State private var approved: [String: String] = [:]
    @State private var directoryFailed = false

    init(role: DemoRole, services: NexusServices) {
        self.role = role
        self.services = services
        let persona: NexusPersona = switch role { case .player: .player; case .coach: .coach; case .admin: .admin }
        _community = State(initialValue: CommunityViewModel(personaID: role.rawValue, loadImmediately: false))
        _settings = State(initialValue: DeviceSettingsModel(persona: persona, loadImmediately: false))
        _selectedTab = State(initialValue: role == .admin ? .reports : role == .coach ? .coaching : .feed)
    }

    private var preferences: NexusPreferences {
        let base = community.preferences
        return NexusPreferences(enabled: settings.values.personalized && !settings.unavailable && community.hasLoaded && community.loadError == nil,
                                games: base.games, rank: base.rank, language: base.language, style: base.style,
                                affinityGames: affinity)
    }

    private var scheme: ColorScheme? {
        switch settings.values.appearance { case .system: nil; case .light: .light; case .dark: .dark }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            if role == .admin {
                Tab("Reports", systemImage: "flag", value: WorkspaceTab.reports) {
                    ModerationQueueView(viewModel: services.reports)
                }
                Tab("Verify", systemImage: "checkmark.shield", value: WorkspaceTab.verify) {
                    CoachVerificationView(viewModel: services.applications)
                }
            } else {
                Tab("Reels", systemImage: "play.rectangle.on.rectangle", value: WorkspaceTab.feed) {
                    NavigationStack { highlights(saved: false) }
                }
                Tab("Play", systemImage: "person.3", value: WorkspaceTab.play) {
                    NavigationStack {
                        LobbyListView(model: community, preferences: preferences, isDiscoverable: { $0 == discoverablePeer },
                                      startMuted: settings.values.joinMuted, openConversation: openConversation)
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    NavigationLink {
                                        LoungeListView(model: community, preferences: preferences, startMuted: settings.values.joinMuted)
                                    } label: { Label("Voice lounges", systemImage: "waveform") }
                                }
                            }
                    }
                }
                Tab(role == .coach ? "Studio" : "Coaches", systemImage: "calendar", value: WorkspaceTab.coaching) {
                    NavigationStack {
                        CoachingHubView(personaID: role.rawValue, preferences: preferences, approvedCoaches: approved)
                            .safeAreaInset(edge: .bottom) {
                                if directoryFailed && role == .player {
                                    Button("Verified directory unavailable · Retry", action: refreshDirectory)
                                        .padding(8).background(.regularMaterial)
                                }
                            }
                            .onAppear(perform: refreshDirectory)
                    }
                }
                Tab("Inbox", systemImage: "bubble.left.and.bubble.right", value: WorkspaceTab.inbox) {
                    NavigationStack {
                        InboxView(personaID: role.rawValue, initialPeer: inboxPeer,
                                  acceptsMessages: settings.canReceive, onReport: services.intake.submit)
                    }.id(inboxRequest)
                }.badge(!settings.unavailable && settings.values.unreadBadge ? unread : 0)
            }
            Tab("Profile", systemImage: "person.crop.circle", value: WorkspaceTab.profile) {
                NavigationStack {
                    ProfileView(model: community, openSaved: role == .admin ? nil : { profileDestination = .saved },
                                openAchievements: role == .coach ? { profileDestination = .progress } : nil,
                                openSettings: { profileDestination = .settings })
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Switch role") { profileDestination = .demoRole }
                                    .accessibilityIdentifier("demo.switchRole")
                            }
                            if community.loadError != nil {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("Settings", systemImage: "gearshape") { profileDestination = .settings }
                                }
                            }
                        }
                }
            }
        }
        .sheet(item: $profileDestination, onDismiss: {
            if let next = pendingRole {
                pendingRole = nil
                services.switchDemoRole(to: next)
            }
        }) { destination in
            NavigationStack {
                Group {
                    switch destination {
                    case .saved: highlights(saved: true)
                    case .progress: CoachingProgressView(personaID: role.rawValue)
                    case .settings: NexusSettingsView(model: settings, signOut: services.endSession)
                    case .demoRole:
                        ScrollView {
                            DemoRoleChoices(selection: role) { next in
                                pendingRole = next
                                profileDestination = nil
                            }
                            .padding()
                            .frame(maxWidth: 560)
                            .frame(maxWidth: .infinity)
                        }
                        .background(NexusTheme.background)
                        .navigationTitle("Switch demo role")
                        .navigationBarTitleDisplayMode(.inline)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { profileDestination = nil } }
                }
            }.preferredColorScheme(scheme)
        }
        .preferredColorScheme(scheme)
        .tint(NexusTheme.accent)
        .transaction { if systemReduceMotion || settings.values.reduceEffects { $0.animation = nil; $0.disablesAnimations = true } }
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .nexusDeviceSettingsChanged)) { note in
            if note.object as? String == role.rawValue { settings.refresh() }
            refreshVisibility()
        }
        .onReceive(NotificationCenter.default.publisher(for: .nexusMailboxChanged)) { _ in refreshUnread() }
        .onReceive(NotificationCenter.default.publisher(for: .nexusHighlightAffinityChanged)) { _ in refreshAffinity() }
    }

    private func highlights(saved: Bool) -> some View {
        FeedView(personaID: role.rawValue, favouriteGames: community.favouriteGameNames, preferences: preferences,
                 initiallySaved: saved, defaultMuted: settings.values.muteVideo, onReport: services.intake.submit)
    }

    private func openConversation(_ peer: String) {
        inboxPeer = peer
        inboxRequest = UUID()
        selectedTab = .inbox
    }

    private func refresh() {
        settings.refresh()
        community.refresh()
        refreshVisibility()
        refreshUnread()
        refreshAffinity()
    }

    private func refreshVisibility() {
        guard role != .admin else { discoverablePeer = nil; return }
        let peer = role == .coach ? "player" : "coach"
        discoverablePeer = settings.showsTeammate(peer) ? peer : nil
    }

    private func refreshUnread() {
        guard role != .admin else { return }
        unread = (try? LocalMailboxService(personaID: role.rawValue, acceptsMessages: settings.canReceive).thread().unreadCount) ?? 0
    }

    private func refreshAffinity() {
        guard role != .admin else { return }
        affinity = (try? LocalHighlightAffinity.games(personaID: role.rawValue)) ?? []
    }

    private func refreshDirectory() {
        guard role == .player else { return }
        do { approved = try services.directory.listings(); directoryFailed = false }
        catch { approved = [:]; directoryFailed = true }
    }
}

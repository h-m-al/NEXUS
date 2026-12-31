import Combine
import Foundation
import SwiftUI

@MainActor
struct ContentView: View {
    let services: NexusServices

    private static let entry = WorkspaceLaunch.current()

    var body: some View {
        switch Self.entry {
        case .coursework:
            if let role = services.session.role {
                DemoWorkspace(role: role, services: services)
                    .id(role)
            } else {
                SprintAccessView(model: services.session)
            }
        case .hosted(let configuration):
            // A restored local persona is never a connected account.
            FirebaseWorkspaceView(configuration: configuration, demoSession: nil)
        case .unavailable:
            // Keep the heading and instructions individually readable at every
            // content size, even in a short landscape window. No sign-in fallback.
            ScrollView {
                VStack(spacing: 12) {
                    Image(systemName: "lock.shield")
                        .font(.largeTitle.weight(.medium))
                        .foregroundStyle(NexusTheme.secondary)
                        .accessibilityHidden(true)
                    Text("Account setup unavailable")
                        .font(.title2.bold()).foregroundStyle(NexusTheme.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("launch.configurationUnavailable")
                    Text("In your private Mac copy, place the team’s Hosted.xcconfig inside Configuration. Rebuild NEXUS.xcodeproj with the NEXUS scheme. For offline practice, open NEXUS-Class.xcodeproj on a separate simulator.")
                        .font(.body).foregroundStyle(NexusTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("launch.configurationGuidance")
                }
                .lineLimit(nil).multilineTextAlignment(.center)
                .frame(maxWidth: 540).padding(24).frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .background(NexusTheme.background)
        }
    }
}

private enum WorkspaceTab: Hashable { case feed, play, coaching, inbox, profile, reports, verify }
private enum ProfileDestination: String, Identifiable {
    case saved, progress, myReports, settings, demoRole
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
    @State private var playRoute = UUID()
    @State private var profileDestination: ProfileDestination?
    @State private var pendingRole: DemoRole?
    @State private var pendingGame: CommunityGame?
    // Both ways into Saved belong to this role. Closing a profile sheet for
    // the trip to Play must not destroy the user's clip or playback time.
    @State private var savedAnchor: String?
    @State private var reelPositions = ReelPositions()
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

    private var personalReports: PersonalReports {
        PersonalReports(intake: services.intake, owner: role.rawValue)
    }

    private var preferences: NexusPreferences {
        let base = community.preferences
        return NexusPreferences(enabled: settings.values.personalized && !settings.unavailable && community.hasLoaded && community.loadError == nil,
                                games: base.games, rank: base.rank, language: base.language, style: base.style,
                                affinityGames: affinity)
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
                Tab("Play", systemImage: "person.3.fill", value: WorkspaceTab.play) {
                    NavigationStack {
                        LobbyListView(model: community, preferences: preferences, isDiscoverable: { $0 == discoverablePeer },
                                      openConversation: openConversation)
                    }.id(playRoute)
                }
                Tab(role == .coach ? "Studio" : "Coaches", systemImage: "calendar", value: WorkspaceTab.coaching) {
                    NavigationStack {
                        CoachingHubView(personaID: role.rawValue, preferences: preferences, approvedCoaches: approved)
                            .safeAreaInset(edge: .bottom) {
                                if directoryFailed && role == .player {
                                    Button("Verified directory unavailable · Retry", action: refreshDirectory)
                                        .padding(.horizontal, 16).frame(minHeight: 48)
                                    .background(NexusTheme.raised, in: Capsule())
                                }
                            }
                            .onAppear(perform: refreshDirectory)
                    }
                }
                Tab("Inbox", systemImage: "bubble.left.and.bubble.right", value: WorkspaceTab.inbox) {
                    NavigationStack {
                        InboxView(personaID: role.rawValue, initialPeer: inboxPeer,
                                  acceptsMessages: settings.canReceive, onReport: personalReports.submit)
                    }.id(inboxRequest)
                }.badge(!settings.unavailable && settings.values.unreadBadge ? unread : 0)
            }
            Tab("Profile", systemImage: "person.crop.circle", value: WorkspaceTab.profile) {
                NavigationStack {
                    ProfileView(model: community, role: role, openSaved: role == .admin ? nil : { profileDestination = .saved },
                                openAchievements: role == .coach ? { profileDestination = .progress } : nil,
                                openReports: role == .admin ? nil : { profileDestination = .myReports },
                                openSettings: { profileDestination = .settings })
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Switch role") { profileDestination = .demoRole }
                                    .tint(NexusTheme.text)
                                    .accessibilityIdentifier("demo.switchRole")
                            }
                            if community.loadError != nil {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("Settings", systemImage: "gearshape") { profileDestination = .settings }
                                        .tint(NexusTheme.text)
                                }
                            }
                        }
                }
            }
        }
        .modifier(LocalVoiceDock(model: community))
        .studioSheet(item: $profileDestination, onDismiss: {
            // Consume exactly once, after the sheet has finished dismissing.
            let game = pendingGame
            pendingGame = nil
            if let next = pendingRole {
                pendingRole = nil
                services.switchDemoRole(to: next)
            } else if let game {
                openSquads(game)
            }
        }) { destination in
            NavigationStack {
                Group {
                    switch destination {
                    case .saved: highlights(saved: true)
                    case .progress: CoachingProgressView(personaID: role.rawValue)
                    case .myReports: PersonalReportsView(history: personalReports)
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
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { profileDestination = nil }
                            .accessibilityIdentifier("demo.profile.done")
                    }
                }
            }
        }
        .tint(NexusTheme.accent)
        .environment(\.nexusQuietMotion, systemReduceMotion || settings.values.reduceEffects)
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
                 initiallySaved: saved, defaultMuted: settings.values.muteVideo, onReport: personalReports.submit,
                 findTeam: saved ? handOffSavedGame : openSquads,
                 savedAnchor: $savedAnchor, positions: reelPositions)
    }

    private func handOffSavedGame(_ game: CommunityGame) {
        guard profileDestination == .saved, pendingGame == nil else { return }
        pendingGame = game
        profileDestination = nil
    }

    private func openSquads(_ game: CommunityGame) {
        community.filters = LobbyFilters(game: game)
        playRoute = UUID()
        selectedTab = .play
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

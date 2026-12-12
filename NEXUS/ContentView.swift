import SwiftUI

@MainActor
struct ContentView: View {
    let session: DemoSessionViewModel
    let reports: ModerationViewModel
    let applications: CoachVerificationViewModel

    var body: some View {
        if let role = session.role {
            DemoWorkspace(role: role, session: session, reports: reports, applications: applications)
                .id(role.rawValue)
        } else {
            DemoAccessView(model: session)
        }
    }
}

private enum WorkspaceTab: Hashable {
    case feed, groups, profile, reports, verify, coaching
}

@MainActor
private struct DemoWorkspace: View {
    let role: DemoRole
    let session: DemoSessionViewModel
    let reports: ModerationViewModel
    let applications: CoachVerificationViewModel

    @State private var community: CommunityViewModel
    @State private var selectedTab: WorkspaceTab
    @State private var confirmingSignOut = false

    init(role: DemoRole, session: DemoSessionViewModel, reports: ModerationViewModel, applications: CoachVerificationViewModel) {
        self.role = role
        self.session = session
        self.reports = reports
        self.applications = applications
        _community = State(initialValue: CommunityViewModel(personaID: role.rawValue))
        _selectedTab = State(initialValue: role == .admin ? .reports : role == .coach ? .coaching : .feed)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            if role == .admin {
                Tab("Reports", systemImage: "flag", value: WorkspaceTab.reports) {
                    ModerationQueueView(viewModel: reports)
                }
                Tab("Verify", systemImage: "checkmark.shield", value: WorkspaceTab.verify) {
                    CoachVerificationView(viewModel: applications)
                }
            } else {
                if role == .coach {
                    Tab("Coach", systemImage: "rectangle.grid.2x2", value: WorkspaceTab.coaching) {
                        NavigationStack {
                            CoachPracticeView()
                        }
                    }
                }
                Tab("Reels", systemImage: "rectangle.stack", value: WorkspaceTab.feed) {
                    NavigationStack {
                        FeedView(personaID: role.rawValue, favouriteGames: community.favouriteGameNames)
                    }
                }
                Tab("LFG", systemImage: "person.3", value: WorkspaceTab.groups) {
                    NavigationStack {
                        LobbyListView(model: community)
                    }
                }
            }
            Tab("Profile", systemImage: "person.crop.circle", value: WorkspaceTab.profile) {
                NavigationStack {
                    ProfileView(model: community)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right") {
                                    confirmingSignOut = true
                                }
                                .accessibilityLabel("Sign out of the " + role.rawValue + " demo")
                            }
                        }
                        .confirmationDialog("Sign out of this demo?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive) { session.signOut() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Your edits stay on this device for the next session using this demo role.")
                        }
                }
            }
        }
        .tint(NexusTheme.accent)
    }
}

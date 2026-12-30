import SwiftUI

@MainActor
final class NexusServices {
    let session: DemoSessionViewModel
    let reports: ModerationViewModel
    let applications: CoachVerificationViewModel
    let intake: LocalReportIntake
    let directory: ApprovedCoachDirectory

    init() {
        let identity = DemoSessionViewModel()
        let reportStore = LocalModerationRepository()
        let coachStore = LocalCoachVerificationRepository()
        StudioAppearance.migrate(active: identity.role.flatMap { NexusPersona(rawValue: $0.rawValue) })
        session = identity
        reports = ModerationViewModel(repository: reportStore, allowsReview: { identity.role == .admin })
        applications = CoachVerificationViewModel(repository: coachStore, allowsReview: { identity.role == .admin })
        intake = LocalReportIntake(repository: reportStore, currentPersona: { identity.role?.rawValue })
        directory = ApprovedCoachDirectory(repository: coachStore)
    }

    func switchDemoRole(to role: DemoRole) {
        guard let current = session.role, current != role else { return }
        clearReviewState()
        session.switchRole(to: role)
    }

    func endSession() {
        clearReviewState()
        session.signOut()
    }

    private func clearReviewState() {
        reports.endReviewSession()
        applications.endReviewSession()
    }
}

@main
@MainActor
struct NEXUSApp: App {
    @State private var services = NexusServices()

    var body: some Scene {
        WindowGroup {
            ContentView(services: services)
                .studioAppearance()
                .task { await ClipScratch.prepareAtLaunch() }
        }
    }
}

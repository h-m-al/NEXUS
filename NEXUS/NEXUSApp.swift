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
        session = identity
        reports = ModerationViewModel(repository: reportStore, allowsReview: { identity.role == .admin })
        applications = CoachVerificationViewModel(repository: coachStore, allowsReview: { identity.role == .admin })
        intake = LocalReportIntake(repository: reportStore, currentPersona: { identity.role?.rawValue })
        directory = ApprovedCoachDirectory(repository: coachStore)
    }

    func endSession() {
        reports.endReviewSession()
        applications.endReviewSession()
        session.signOut()
    }
}

@main
@MainActor
struct NEXUSApp: App {
    @State private var services = NexusServices()

    var body: some Scene {
        WindowGroup { ContentView(services: services) }
    }
}

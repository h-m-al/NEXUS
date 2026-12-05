import SwiftUI

@MainActor
struct ContentView: View {

    @Environment(\.colorScheme) private var colorScheme

    @State private var moderationViewModel = ModerationViewModel(
        repository: LocalModerationRepository()
    )

    @State private var coachVerificationViewModel = CoachVerificationViewModel(
        repository: LocalCoachVerificationRepository()
    )

    private var colors: ModerationQueueColors {
        ModerationQueueColors(dark: colorScheme == .dark)
    }

    var body: some View {

        TabView {

            Tab("Reports", systemImage: "flag.fill") {
                ModerationQueueView(
                    viewModel: moderationViewModel
                )
            }

            Tab("Verify", systemImage: "checkmark.shield.fill") {
                CoachVerificationView(
                    viewModel: coachVerificationViewModel
                )
            }
        }
        .tint(colors.accent)
    }
}
import Foundation
import SwiftUI

@MainActor
struct PublicCoachAchievements: View {
    let account: FirebaseIdentityService
    let uid: String
    @State private var progress: FirebaseBookingService.PublicProgress?
    @State private var issue: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let progress {
                if progress.reviews > 0 {
                    LabeledContent("Player rating") {
                        let unit = progress.reviews == 1 ? "review" : "reviews"
                        Text("\(Double(progress.stars) / Double(progress.reviews), specifier: "%.1f") / 5 · \(progress.reviews) \(unit)")
                    }
                }
                let badges = CoachingMilestone.progress(count: progress.completed, minutes: progress.minutes)
                    + [CoachingMilestone.recommendation(positiveReviews: progress.recommended)]
                ForEach(badges.filter(\.earned)) { badge in
                    Label(badge.title, systemImage: badge.symbol).font(.subheadline.weight(.medium))
                        .foregroundStyle(NexusTheme.accent).accessibilityHint(badge.detail)
                }
                if badges.allSatisfy({ !$0.earned }) { Text("No earned coaching badges yet.").foregroundStyle(NexusTheme.secondary) }
            } else if let issue {
                Text(issue).foregroundStyle(NexusTheme.secondary)
                Button("Retry progress") { retry += 1 }.buttonStyle(.borderless)
            }
        }
        .task(id: uid + "/" + String(retry)) {
            progress = nil; issue = nil
            do {
                let saved = try await FirebaseBookingService(account: account).publicProgress(coach: uid)
                try Task.checkCancellation()
                progress = saved
            } catch BookingServiceIssue.denied {
                // Ordinary player profiles have no public coach listing.
            } catch is CancellationError { }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}

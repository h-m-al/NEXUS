import SwiftUI
import Foundation

@MainActor
struct CoachingHubView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var studio: CoachingStudio
    let preferences: NexusPreferences
    let approvedCoaches: [String: String]

    init(personaID: String, preferences: NexusPreferences, approvedCoaches: [String: String] = [:]) {
        _studio = State(initialValue: CoachingStudio(personaID: personaID, loadImmediately: false))
        self.preferences = preferences
        self.approvedCoaches = approvedCoaches
    }

    var body: some View {
        Group {
            if let problem = studio.loadError {
                ContentUnavailableView {
                    Label("Schedule unavailable", systemImage: "calendar.badge.exclamationmark")
                } description: { Text(problem) } actions: {
                    Button("Try again") { studio.reload() }
                }
            } else if !studio.hasLoaded {
                ProgressView("Opening coaching schedule")
            } else if studio.isCoach {
                CoachDashboard(studio: studio)
            } else if studio.isPlayer {
                CoachMarket(studio: studio, preferences: preferences, approved: approvedCoaches)
            } else {
                ContentUnavailableView("Coaching access unavailable", systemImage: "lock",
                                       description: Text("Use a Player or Coach demo to open this workspace."))
            }
        }
        .onAppear { studio.reload() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { studio.reload() } }
    }
}

private struct CoachMarket: View {
    let studio: CoachingStudio
    let preferences: NexusPreferences
    let approved: [String: String]
    @State private var search = ""
    @State private var game: String?

    var body: some View {
        let results = studio.search(search, game: game, preferences: preferences, approved: approved)
        List {
            Section {
                NavigationLink { CoachingCalendar(studio: studio) } label: {
                    Label("My sessions", systemImage: "calendar")
                }
                Picker("Game", selection: $game) {
                    Text("All games").tag(nil as String?)
                    ForEach(Set(CoachingListing.directory(approvedCoaches: approved).map(\.game)).sorted(), id: \.self) {
                        Text($0).tag(Optional($0))
                    }
                }
            }
            Section {
                if results.isEmpty {
                    ContentUnavailableView {
                        Label("No matching coaches", systemImage: "person.2.slash")
                    } description: { Text("Try another game or search term.") } actions: {
                        Button("Clear filters") { search = ""; game = nil }
                    }
                }
                ForEach(results) { result in
                    NavigationLink {
                        CoachListingDetail(studio: studio, listing: result.listing, reasons: result.match.reasons)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(result.listing.game.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(NexusTheme.accent)
                            Text(result.listing.name).font(.title3.weight(.semibold))
                            Text(result.listing.specialty).foregroundStyle(.secondary)
                            if let rate = result.listing.hourlyFils {
                                Text(CoachingListing.amount(rate) + " / hour").font(.subheadline.monospacedDigit()).foregroundStyle(NexusTheme.gold)
                            }
                            if !result.match.reasons.isEmpty {
                                Text(result.match.reasons.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 5)
                    }
                }
            } header: { Text("Coach directory") } footer: {
                Text("Local demo listings. Prices are examples in Bahraini dinars. Booking never collects payment.")
            }
        }
        .coachingList()
        .searchable(text: $search, prompt: "Coach, game or specialty")
        .navigationTitle("Coaches")
    }
}

private struct CoachListingDetail: View {
    let studio: CoachingStudio
    let listing: CoachingListing
    let reasons: [String]

    var body: some View {
        List {
            Section {
                Label(listing.reviewedApplication ? "Locally reviewed application" : "Verified demo listing", systemImage: "checkmark.seal")
                    .foregroundStyle(NexusTheme.accent)
                Text(listing.specialty).font(.title2.weight(.semibold))
                Text(listing.experience)
            }
            Section("Profile") {
                LabeledContent("Game", value: listing.game)
                if let language = listing.language { LabeledContent("Language", value: language) }
                if let rank = listing.rank { LabeledContent("Player level", value: rank) }
                if let rating = listing.sampleRating { LabeledContent("Rating", value: rating) }
                if let price = listing.hourlyFils { LabeledContent("Hourly rate", value: CoachingListing.amount(price)) }
                if !reasons.isEmpty { LabeledContent("Matched preferences", value: reasons.joined(separator: ", ")) }
            }
            Section("Availability") {
                if let next = studio.starts(for: listing.id, minutes: 30).first {
                    LabeledContent("Next opening", value: next.date.formatted(date: .abbreviated, time: .shortened))
                    Text(listing.automaticConfirmation ? "Bookings on this sample schedule confirm instantly on this device." : "A booking request reserves your time. The Coach demo reviews requests on this device.")
                    NavigationLink {
                        BookingEditor(studio: studio, listing: listing, original: nil)
                    } label: { Label("Choose a session", systemImage: "calendar.badge.plus") }
                } else {
                    Text("No bookable times are currently available.").foregroundStyle(.secondary)
                }
            }
        }
        .coachingList().navigationTitle(listing.name)
        .onAppear { studio.reload() }
    }
}

struct CoachingSessionRow: View {
    let session: CoachingBooking
    let coachMode: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(coachMode ? session.playerName : (CoachingListing.fixtures.first { $0.id == session.coachID }?.name ?? "Coach"))
                .font(.headline)
            Text(session.start, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
                .font(.subheadline)
            Text("\(session.minutes) min · \(session.statusText(at: Date()))").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

extension View {
    func coachingList() -> some View {
        self.scrollContentBackground(.hidden).background(NexusTheme.background)
    }
}

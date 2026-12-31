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

/// Both directories share the same ranking-independent display. Only server-published
/// profiles carry the verification mark. No synthetic reviews or portrait stand-ins.
struct StudioCoachCard: View {
    let name: String
    let game: String
    let specialty: String
    let context: String
    let hourlyFils: Int?
    let opening: String
    var featured = false
    var verified = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        VStack(alignment: .leading, spacing: featured ? 14 : 9) {
            layout {
                if featured {
                    Text(String(name.prefix(1)).uppercased()).font(.title2.bold())
                        .foregroundStyle(NexusTheme.accent)
                        .frame(width: 56, height: 56)
                        .background(NexusTheme.accent.opacity(0.13), in: Circle())
                        .overlay { Circle().strokeBorder(NexusTheme.accent.opacity(0.4), lineWidth: 1) }
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Label(game, systemImage: "gamecontroller.fill")
                        .font(.caption.bold()).foregroundStyle(NexusTheme.accent)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(name).font(featured ? .title2.bold() : .headline)
                        if verified {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(NexusTheme.accent)
                                .accessibilityLabel("Verified coach")
                        }
                    }
                }
            }
            if !specialty.isEmpty { Text(specialty).font(featured ? .headline : .body) }
            if !context.isEmpty { Text(context).font(.subheadline).foregroundStyle(NexusTheme.secondary) }
            if featured { Divider() }
            if let hourlyFils {
                Text(CoachingListing.amount(hourlyFils) + " / hour").font(.headline.monospacedDigit())
                Label(opening, systemImage: "calendar").font(.subheadline)
                    .foregroundStyle(NexusTheme.secondary)
            } else {
                Label("Rate unavailable · Booking paused", systemImage: "pause.circle")
                    .font(.subheadline.weight(.medium)).foregroundStyle(NexusTheme.secondary)
            }
        }
        .padding(.vertical, featured ? 10 : 5)
        .foregroundStyle(NexusTheme.text).multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect).accessibilityElement(children: .combine)
    }

    static func next(_ start: Date, minutes: Int, in zone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()
        style.timeZone = zone
        let offset = zone.secondsFromGMT(for: start)
        let total = abs(offset) / 60
        let suffix = total % 60 == 0 ? "" : String(format: ":%02d", total % 60)
        let label = "GMT" + (offset < 0 ? "−" : "+") + String(total / 60) + suffix
        return "Next · \(start.formatted(style)) · \(minutes) min · \(label)"
    }
}

struct StudioPrice: View {
    let hourly: Int
    let minutes: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StudioPair { Text("Hourly rate") } second: { Text(CoachingListing.amount(hourly)) }
                .font(.subheadline).foregroundStyle(NexusTheme.secondary)
            StudioPair { Text("\(minutes) min total") } second: { Text(CoachingListing.amount(total)) }
                .font(.headline).foregroundStyle(NexusTheme.text)
            Text("No payment is taken.").font(.footnote).foregroundStyle(NexusTheme.secondary)
        }
        .monospacedDigit().padding(.vertical, 4)
    }
}

/// A real text field and a separate, opaque hint avoid system search-bar
/// placeholder styling. The field remains mounted while focus and results change.
private struct CoachSearchField: View {
    @Binding var query: String
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                ZStack(alignment: .leading) {
                    if query.isEmpty {
                        Text("Coach, game or specialty")
                            .foregroundStyle(NexusTheme.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                    TextField("", text: $query)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { focused = false }
                        .accessibilityLabel("Coach, game or specialty")
                        .accessibilityAddTraits(.isSearchField)
                        .accessibilityIdentifier("coach.search")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .contentShape(Rectangle())
                .onTapGesture { focused = true }
                if !query.isEmpty {
                    Button {
                        query = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Clear search")
                    .accessibilityIdentifier("coach.search.clear")
                }
            }
            .font(.body)
            .foregroundStyle(NexusTheme.text)
            .padding(.leading, 12)
            .padding(.trailing, query.isEmpty ? 12 : 0)
            .padding(.vertical, 4)
            .background(NexusTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if focused || !query.isEmpty {
                Button {
                    query = ""
                    focused = false
                } label: {
                    Text("Cancel").font(.body.weight(.medium))
                        .foregroundStyle(NexusTheme.text)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("coach.search.cancel")
            }
        }
        .buttonStyle(.plain)
    }
}

private struct CoachMarket: View {
    let studio: CoachingStudio
    let preferences: NexusPreferences
    let approved: [String: String]
    @State private var search = ""
    @State private var game: String?
    @Environment(\.timeZone) private var zone

    var body: some View {
        let results = studio.search(search, game: game, preferences: preferences, approved: approved)
        List {
            CoachSearchField(query: $search)
                .listRowInsets(EdgeInsets())
                .listRowBackground(NexusTheme.background)
                .listRowSeparator(.hidden)
            Section {
                NavigationLink { CoachingCalendar(studio: studio) } label: {
                    Label("My sessions", systemImage: "calendar").frame(minHeight: 44)
                }.accessibilityIdentifier("coach.sessions")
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
                        let listing = result.listing
                        let next = studio.starts(for: listing.id, minutes: 30).first
                        StudioCoachCard(name: listing.name, game: listing.game, specialty: listing.specialty,
                            context: [listing.language, listing.rank, listing.style].compactMap { $0 }.joined(separator: " · "),
                            hourlyFils: listing.hourlyFils,
                            opening: next.map { StudioCoachCard.next($0.date, minutes: 30, in: zone) } ?? "No upcoming openings",
                            featured: result.id == results.first?.id)
                    }
                    .accessibilityIdentifier("coach.profile." + result.id)
                    .accessibilityHint("View experience, session prices and openings")
                    .listRowBackground(NexusTheme.surface)
                }
            } header: { Text("Coach directory") } footer: {
                Text("Local demo listings. Prices are examples in Bahraini dinars. Booking never collects payment.")
            }
        }
        .coachingList()
        .navigationTitle("Coaches")
    }
}

private struct CoachListingDetail: View {
    let studio: CoachingStudio
    let listing: CoachingListing
    let reasons: [String]
    @Environment(\.timeZone) private var zone

    var body: some View {
        List {
            Section {
                StudioHeading(symbol: "gamecontroller.fill", eyebrow: listing.game + " · Local demo",
                              title: listing.specialty, detail: listing.experience)
                if listing.reviewedApplication {
                    Label("Reviewed on this device", systemImage: "doc.text.magnifyingglass")
                        .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                }
            }
            Section("Profile") {
                LabeledContent("Game", value: listing.game)
                if let language = listing.language { LabeledContent("Language", value: language) }
                if let rank = listing.rank { LabeledContent("Player level", value: rank) }
                if let price = listing.hourlyFils { LabeledContent("Hourly rate", value: CoachingListing.amount(price)) }
                if !reasons.isEmpty { LabeledContent("Matched preferences", value: reasons.joined(separator: ", ")) }
            }
            Section("Availability") {
                if listing.hourlyFils == nil {
                    Label("Rate unavailable. Booking opens when this coach publishes a price.", systemImage: "pause.circle")
                } else if let next = studio.starts(for: listing.id, minutes: 30).first {
                    Label(StudioCoachCard.next(next.date, minutes: 30, in: zone), systemImage: "calendar").font(.headline)
                    Text(listing.automaticConfirmation ? "Bookings on this sample schedule confirm instantly on this device." : "A booking request reserves your time. The Coach demo reviews requests on this device.")
                    NavigationLink {
                        BookingEditor(studio: studio, listing: listing, original: nil)
                    } label: { Label("Choose a session", systemImage: "calendar.badge.plus") }
                    .buttonStyle(StudioAction()).accessibilityIdentifier("coach.choose")
                } else {
                    Text("No bookable times are currently available.").foregroundStyle(NexusTheme.secondary)
                    Button("Refresh openings") { studio.reload() }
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
        VStack(alignment: .leading, spacing: 6) {
            if session.proposal != nil {
                Label(coachMode ? "Waiting for player" : "New time proposed", systemImage: "calendar.badge.clock")
                    .font(.subheadline.bold()).foregroundStyle(NexusTheme.accent)
            }
            Text(session.focus).font(.headline)
            Text(coachMode ? session.playerName : (CoachingListing.fixtures.first { $0.id == session.coachID }?.name ?? "Coach"))
                .font(.subheadline).foregroundStyle(NexusTheme.secondary)
            Text(session.start, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
                .font(.subheadline)
            Text("\(session.minutes) min · \(session.statusText(at: Date()))").font(.caption).foregroundStyle(NexusTheme.secondary)
        }
        .padding(.vertical, 3)
    }
}

extension View {
    func coachingList() -> some View {
        self.nexusReadingColumn().scrollDismissesKeyboard(.interactively)
    }
}

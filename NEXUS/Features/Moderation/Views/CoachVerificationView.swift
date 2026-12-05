import SwiftUI

// MARK: - Coach Verification Dashboard

struct CoachVerificationView: View {

    @Bindable var viewModel: CoachVerificationViewModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var showsResetConfirmation = false

    private var colors: ModerationQueueColors {
        ModerationQueueColors(dark: colorScheme == .dark)
    }

    var body: some View {
        NavigationStack {
            List {

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            "Coach verification",
                            systemImage: "checkmark.shield.fill"
                        )
                        .font(.headline)
                        .foregroundStyle(colors.accent)

                        Text("Build a trusted coaching community.")
                            .font(.subheadline)
                            .foregroundStyle(colors.primary)

                        Text("Local demonstration applications.")
                            .font(.caption)
                            .foregroundStyle(colors.secondary)
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(colors.surface)
                }

                if let error = viewModel.errorMessage {
                    Section {
                        Label(
                            error,
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.footnote)
                        .foregroundStyle(colors.gold)
                        .listRowBackground(colors.surface)
                    }
                }

                if viewModel.hasLoaded {

                    Section {
                        HStack(spacing: 8) {

                            metric(
                                value: viewModel.pendingCount,
                                title: "Pending",
                                color: colors.gold
                            )

                            metric(
                                value: viewModel.approvedCount,
                                title: "Approved",
                                color: colors.accent
                            )

                            metric(
                                value: viewModel.rejectedCount,
                                title: "Rejected",
                                color: colors.primary
                            )
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(colors.surface)

                        Picker(
                            "Application status",
                            selection: $viewModel.filter
                        ) {
                            ForEach(CoachVerificationFilter.allCases) { filter in
                                Text(filter.title)
                                    .tag(filter)
                            }
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(colors.surface)
                        .accessibilityIdentifier("coach.statusFilter")
                    }

                    if let feedback = viewModel.feedbackMessage {
                        Section {
                            Label(
                                feedback,
                                systemImage: "checkmark.circle.fill"
                            )
                            .font(.callout)
                            .foregroundStyle(colors.accent)
                            .listRowBackground(colors.surface)
                        }
                    }

                    Section("Applications") {

                        if viewModel.visibleApplications.isEmpty {

                            ContentUnavailableView(
                                "No applications",
                                systemImage: "person.crop.circle.badge.checkmark",
                                description: Text(
                                    "Try another filter or search term."
                                )
                            )
                            .listRowBackground(colors.surface)

                        } else {

                            ForEach(viewModel.visibleApplications) { application in

                                NavigationLink(value: application.id) {
                                    applicationRow(application)
                                }
                                .listRowBackground(colors.surface)
                                .accessibilityIdentifier(
                                    "coach.application.\(application.id)"
                                )
                            }
                        }
                    }

                } else if viewModel.loadFailed {

                    Section {
                        Button("Retry loading applications") {
                            viewModel.loadIfNeeded()
                        }
                        .listRowBackground(colors.surface)
                    }

                } else {

                    ProgressView("Loading applications…")
                        .listRowBackground(colors.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(colors.background)
            .navigationTitle("Verification")
            .searchable(
                text: $viewModel.searchText,
                prompt: "Search coaches"
            )
            .navigationDestination(for: String.self) { id in
                CoachApplicationDetailView(
                    viewModel: viewModel,
                    applicationID: id
                )
            }
            .toolbarBackground(
                colors.background,
                for: .navigationBar
            )
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(
                            "Reset sample applications",
                            role: .destructive
                        ) {
                            showsResetConfirmation = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Verification options")
                }
            }
            .confirmationDialog(
                "Reset sample applications?",
                isPresented: $showsResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Reset samples", role: .destructive) {
                    viewModel.resetSampleData()
                }

                Button("Cancel", role: .cancel) { }

            } message: {
                Text("This replaces local demo decisions with the original fictional applications.")
            }
        }
        .tint(colors.accent)
        .task {
            viewModel.loadIfNeeded()
        }
    }

    // MARK: - Statistics Card

    private func metric(
        value: Int,
        title: String,
        color: Color
    ) -> some View {

        VStack(alignment: .leading, spacing: 6) {

            Text(value, format: .number)
                .font(.title2.bold())
                .foregroundStyle(color)
                .monospacedDigit()

            Text(title)
                .font(.caption)
                .foregroundStyle(colors.secondary)
        }
        .padding(10)
        .frame(
            maxWidth: .infinity,
            minHeight: 72,
            alignment: .leading
        )
        .background(
            colors.raised,
            in: RoundedRectangle(cornerRadius: 16)
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: - Application Row

    private func applicationRow(
        _ application: CoachApplication
    ) -> some View {

        HStack(spacing: 12) {

            ZStack {
                Circle()
                    .fill(colors.raised)
                    .frame(width: 50, height: 50)

                Text(String(application.displayName.prefix(1)))
                    .font(.title2.bold())
                    .foregroundStyle(colors.accent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {

                Text(application.displayName)
                    .font(.headline)
                    .foregroundStyle(colors.primary)

                Text("\(application.game) · \(application.rank)")
                    .font(.caption)
                    .foregroundStyle(colors.secondary)

                Text(application.status.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(
                        application.status == .pending
                        ? colors.gold
                        : application.status == .approved
                        ? colors.accent
                        : colors.secondary
                    )
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Coach Application Review

private struct CoachApplicationDetailView: View {

    let viewModel: CoachVerificationViewModel
    let applicationID: String

    @Environment(\.colorScheme) private var colorScheme

    @State private var rejectionReason = ""
    @State private var selectedDecision: CoachVerificationStatus?
    @State private var showsConfirmation = false

    private var colors: ModerationQueueColors {
        ModerationQueueColors(dark: colorScheme == .dark)
    }

    private var cleanReason: String {
        rejectionReason.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
    }

    var body: some View {

        Group {

            if let application = viewModel.application(
                withID: applicationID
            ) {

                List {

                    Section {
                        profileCard(application)
                            .listRowBackground(colors.surface)
                    }

                    Section("Gaming experience") {

                        LabeledContent(
                            "Game",
                            value: application.game
                        )
                        .listRowBackground(colors.surface)

                        LabeledContent(
                            "Rank",
                            value: application.rank
                        )
                        .listRowBackground(colors.surface)

                        LabeledContent(
                            "Experience",
                            value: "\(application.yearsOfExperience) years"
                        )
                        .listRowBackground(colors.surface)

                        LabeledContent("Submitted") {
                            Text(
                                application.submittedAt,
                                format: .dateTime.day().month().year()
                            )
                        }
                        .listRowBackground(colors.surface)
                    }

                    Section("Biography") {
                        Text(application.biography)
                            .foregroundStyle(colors.primary)
                            .listRowBackground(colors.surface)
                    }

                    Section("Credentials") {

                        VStack(alignment: .leading, spacing: 10) {

                            Label(
                                "Supporting evidence",
                                systemImage: "doc.text"
                            )
                            .font(.headline)
                            .foregroundStyle(colors.accent)

                            Text(application.credentials)
                                .foregroundStyle(colors.primary)

                            Text("Fictional evidence for demonstration.")
                                .font(.caption)
                                .foregroundStyle(colors.secondary)
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(colors.surface)
                    }

                    if let error = viewModel.errorMessage {
                        Section {
                            Label(
                                error,
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.footnote)
                            .foregroundStyle(colors.gold)
                            .listRowBackground(colors.surface)
                        }
                    }

                    if application.status == .pending {

                        Section("Verification decision") {

                            Button {
                                selectedDecision = .approved
                                showsConfirmation = true
                            } label: {
                                Label(
                                    "Approve coach",
                                    systemImage: "checkmark.shield.fill"
                                )
                                .font(.headline)
                                .foregroundStyle(colors.accent)
                                .frame(minHeight: 44)
                            }
                            .listRowBackground(colors.raised)
                            .accessibilityIdentifier("coach.approve")

                            TextField(
                                "Reason for rejection",
                                text: $rejectionReason,
                                axis: .vertical
                            )
                            .lineLimit(3...6)
                            .listRowBackground(colors.surface)
                            .accessibilityIdentifier("coach.rejectionReason")

                            Button(role: .destructive) {
                                selectedDecision = .rejected
                                showsConfirmation = true
                            } label: {
                                Label(
                                    "Reject application",
                                    systemImage: "xmark.circle"
                                )
                                .font(.headline)
                                .frame(minHeight: 44)
                            }
                            .disabled(cleanReason.isEmpty)
                            .listRowBackground(colors.raised)
                            .accessibilityIdentifier("coach.reject")

                            Text("A rejection reason is required.")
                                .font(.caption)
                                .foregroundStyle(colors.secondary)
                                .listRowBackground(colors.surface)
                        }

                    } else {

                        Section("Recorded decision") {

                            Label(
                                application.status.title,
                                systemImage: application.status == .approved
                                ? "checkmark.shield.fill"
                                : "xmark.circle.fill"
                            )
                            .font(.headline)
                            .foregroundStyle(
                                application.status == .approved
                                ? colors.accent
                                : colors.secondary
                            )
                            .listRowBackground(colors.surface)

                            if let reviewedAt = application.reviewedAt {
                                LabeledContent("Reviewed") {
                                    Text(
                                        reviewedAt,
                                        format: .dateTime.day().month().year()
                                    )
                                }
                                .listRowBackground(colors.surface)
                            }

                            if let note = application.reviewNote {
                                Text(note)
                                    .foregroundStyle(colors.primary)
                                    .listRowBackground(colors.surface)
                            }

                            Text("Decision saved locally. No live coach account was modified.")
                                .font(.caption)
                                .foregroundStyle(colors.secondary)
                                .listRowBackground(colors.surface)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)

            } else {

                ContentUnavailableView(
                    "Application not found",
                    systemImage: "person.crop.circle.badge.questionmark"
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.background)
        .navigationTitle("Review coach")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(
            colors.background,
            for: .navigationBar
        )
        .toolbarBackground(.visible, for: .navigationBar)
        .tint(colors.accent)
        .confirmationDialog(
            "Confirm verification decision",
            isPresented: $showsConfirmation,
            titleVisibility: .visible,
            presenting: selectedDecision
        ) { decision in

            Button(
                decision == .approved
                ? "Approve coach"
                : "Reject application",
                role: decision == .rejected
                ? .destructive
                : nil
            ) {

                if decision == .approved {

                    viewModel.approveApplication(
                        withID: applicationID
                    )

                } else if decision == .rejected {

                    let saved = viewModel.rejectApplication(
                        withID: applicationID,
                        reason: cleanReason
                    )

                    if saved {
                        rejectionReason = ""
                    }
                }
            }

            Button("Cancel", role: .cancel) { }

        } message: { decision in

            Text(
                decision == .approved
                ? "Record approval of this fictional coach application?"
                : "Record rejection with the provided reason?"
            )
        }
    }

    // MARK: - Coach Profile Card

    private func profileCard(
        _ application: CoachApplication
    ) -> some View {

        VStack(spacing: 12) {

            ZStack {
                Circle()
                    .fill(colors.raised)
                    .frame(width: 88, height: 88)

                Text(String(application.displayName.prefix(1)))
                    .font(.largeTitle.bold())
                    .foregroundStyle(colors.accent)
            }
            .accessibilityHidden(true)

            Text(application.displayName)
                .font(.title2.bold())
                .foregroundStyle(colors.primary)

            Text(application.username)
                .font(.subheadline)
                .foregroundStyle(colors.secondary)

            Text(application.status.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(
                    application.status == .pending
                    ? colors.gold
                    : application.status == .approved
                    ? colors.accent
                    : colors.secondary
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(colors.raised, in: Capsule())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }
}
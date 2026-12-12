import Foundation
import SwiftUI

// MARK: - Coach Verification Dashboard

struct CoachVerificationView: View {

    @Bindable var viewModel: CoachVerificationViewModel

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsResetConfirmation = false

    var body: some View {
        let metrics = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        NavigationStack {
            List {

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            "Coach verification",
                            systemImage: "checkmark.shield.fill"
                        )
                        .font(.headline)
                        .foregroundStyle(NexusTheme.accent)

                        Text("Review applications and supporting evidence.")
                            .font(.subheadline)
                            .foregroundStyle(NexusTheme.text)

                        Text("Local demonstration applications.")
                            .font(.caption)
                            .foregroundStyle(NexusTheme.secondary)
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(NexusTheme.surface)
                }

                if let error = viewModel.errorMessage {
                    Section {
                        Label(
                            error,
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.footnote)
                        .foregroundStyle(NexusTheme.gold)
                        .listRowBackground(NexusTheme.surface)
                    }
                }

                if viewModel.hasLoaded {

                    Section {
                        metrics {

                            metric(
                                value: viewModel.pendingCount,
                                title: "Pending",
                                color: NexusTheme.gold
                            )

                            metric(
                                value: viewModel.approvedCount,
                                title: "Approved",
                                color: NexusTheme.accent
                            )

                            metric(
                                value: viewModel.rejectedCount,
                                title: "Rejected",
                                color: NexusTheme.text
                            )
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(NexusTheme.surface)

                        Picker(
                            "Application status",
                            selection: $viewModel.filter
                        ) {
                            ForEach(CoachVerificationFilter.allCases) { filter in
                                Text(filter.title)
                                    .tag(filter)
                            }
                        }
                        .modifier(ModerationStatusPresentation(usesList: typeSize.isAccessibilitySize))
                        .listRowBackground(NexusTheme.surface)
                        .accessibilityIdentifier("coach.statusFilter")
                    }

                    if let feedback = viewModel.feedbackMessage {
                        Section {
                            Label(
                                feedback,
                                systemImage: "checkmark.circle.fill"
                            )
                            .font(.callout)
                            .foregroundStyle(NexusTheme.accent)
                            .listRowBackground(NexusTheme.surface)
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
                            .listRowBackground(NexusTheme.surface)

                        } else {

                            ForEach(viewModel.visibleApplications) { application in

                                NavigationLink(value: application.id) {
                                    applicationRow(application)
                                }
                                .listRowBackground(NexusTheme.surface)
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
                        .listRowBackground(NexusTheme.surface)
                    }

                } else {

                    ProgressView("Loading applications…")
                        .listRowBackground(NexusTheme.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(NexusTheme.background)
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
                NexusTheme.background,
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
                Text(viewModel.loadFailed ? "A damaged archive can be replaced with fictional applications. A newer format or inaccessible file will be preserved." : "Restore the fictional applications and their original decisions. Other application records will be kept.")
            }
        }
        .tint(NexusTheme.accent)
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
                .foregroundStyle(NexusTheme.secondary)
        }
        .padding(10)
        .frame(
            maxWidth: .infinity,
            minHeight: 72,
            alignment: .leading
        )
        .background(
            NexusTheme.raised,
            in: RoundedRectangle(cornerRadius: 16)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value, format: .number))
    }

    // MARK: - Application Row

    private func applicationRow(
        _ application: CoachApplication
    ) -> some View {

        HStack(spacing: 12) {

            ZStack {
                Circle()
                    .fill(NexusTheme.raised)
                    .frame(width: 50, height: 50)

                Text(String(application.displayName.prefix(1)))
                    .font(.title2.bold())
                    .foregroundStyle(NexusTheme.accent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {

                Text(application.displayName)
                    .font(.headline)
                    .foregroundStyle(NexusTheme.text)

                Text("\(application.game) · \(application.rank)")
                    .font(.caption)
                    .foregroundStyle(NexusTheme.secondary)

                Text(application.status.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(
                        application.status == .pending
                        ? NexusTheme.gold
                        : application.status == .approved
                        ? NexusTheme.accent
                        : NexusTheme.secondary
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


    @State private var rejectionReason = ""
    @FocusState private var editingReason: Bool
    @State private var selectedDecision: CoachVerificationStatus?
    @State private var showsConfirmation = false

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
                            .listRowBackground(NexusTheme.surface)
                    }

                    Section("Gaming experience") {

                        LabeledContent(
                            "Game",
                            value: application.game
                        )
                        .listRowBackground(NexusTheme.surface)

                        LabeledContent(
                            "Rank",
                            value: application.rank
                        )
                        .listRowBackground(NexusTheme.surface)

                        LabeledContent(
                            "Experience",
                            value: "\(application.yearsOfExperience) years"
                        )
                        .listRowBackground(NexusTheme.surface)

                        LabeledContent("Submitted") {
                            Text(
                                application.submittedAt,
                                format: .dateTime.day().month().year()
                            )
                        }
                        .listRowBackground(NexusTheme.surface)
                    }

                    Section("Biography") {
                        Text(application.biography)
                            .foregroundStyle(NexusTheme.text)
                            .listRowBackground(NexusTheme.surface)
                    }

                    Section("Credentials") {

                        VStack(alignment: .leading, spacing: 10) {

                            Label(
                                "Supporting evidence",
                                systemImage: "doc.text"
                            )
                            .font(.headline)
                            .foregroundStyle(NexusTheme.accent)

                            Text(application.credentials)
                                .foregroundStyle(NexusTheme.text)

                            Text("Fictional evidence for demonstration.")
                                .font(.caption)
                                .foregroundStyle(NexusTheme.secondary)
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(NexusTheme.surface)
                    }

                    if let error = viewModel.errorMessage {
                        Section {
                            Label(
                                error,
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.footnote)
                            .foregroundStyle(NexusTheme.gold)
                            .listRowBackground(NexusTheme.surface)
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
                                .foregroundStyle(NexusTheme.accent)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .listRowBackground(NexusTheme.raised)
                            .accessibilityIdentifier("coach.approve")

                            TextField(
                                "Reason for rejection",
                                text: $rejectionReason,
                                axis: .vertical
                            )
                            .focused($editingReason)
                            .lineLimit(3...6)
                            .listRowBackground(NexusTheme.surface)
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
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .disabled(cleanReason.isEmpty)
                            .listRowBackground(NexusTheme.raised)
                            .accessibilityIdentifier("coach.reject")

                            Text("A rejection reason is required.")
                                .font(.caption)
                                .foregroundStyle(NexusTheme.secondary)
                                .listRowBackground(NexusTheme.surface)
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
                                ? NexusTheme.accent
                                : NexusTheme.secondary
                            )
                            .listRowBackground(NexusTheme.surface)

                            if let reviewer = application.reviewedBy {
                                LabeledContent("Recorded by", value: reviewer.capitalized + " demo")
                            }
                            if let reviewedAt = application.reviewedAt {
                                LabeledContent("Reviewed") {
                                    Text(
                                        reviewedAt,
                                        format: .dateTime.day().month().year()
                                    )
                                }
                                .listRowBackground(NexusTheme.surface)
                            }

                            if let note = application.reviewNote {
                                Text(note)
                                    .foregroundStyle(NexusTheme.text)
                                    .listRowBackground(NexusTheme.surface)
                            }

                            Text("Decision saved locally. No live coach account was modified.")
                                .font(.caption)
                                .foregroundStyle(NexusTheme.secondary)
                                .listRowBackground(NexusTheme.surface)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollDismissesKeyboard(.interactively)
                .scrollContentBackground(.hidden)

            } else {

                ContentUnavailableView(
                    "Application not found",
                    systemImage: "person.crop.circle.badge.questionmark"
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NexusTheme.background)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editingReason = false }
            }
        }
        .navigationTitle("Review coach")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(
            NexusTheme.background,
            for: .navigationBar
        )
        .toolbarBackground(.visible, for: .navigationBar)
        .tint(NexusTheme.accent)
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
                    .fill(NexusTheme.raised)
                    .frame(width: 88, height: 88)

                Text(String(application.displayName.prefix(1)))
                    .font(.largeTitle.bold())
                    .foregroundStyle(NexusTheme.accent)
            }
            .accessibilityHidden(true)

            Text(application.displayName)
                .font(.title2.bold())
                .foregroundStyle(NexusTheme.text)

            Text(application.username)
                .font(.subheadline)
                .foregroundStyle(NexusTheme.secondary)

            Text(application.status.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(
                    application.status == .pending
                    ? NexusTheme.gold
                    : application.status == .approved
                    ? NexusTheme.accent
                    : NexusTheme.secondary
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(NexusTheme.raised, in: Capsule())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }
}

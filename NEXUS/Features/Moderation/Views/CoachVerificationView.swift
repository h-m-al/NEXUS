import Foundation
import SwiftUI

// MARK: - Coach Verification Dashboard

struct CoachVerificationView: View {

    @Bindable var viewModel: CoachVerificationViewModel

    @State private var selectedID: String?
    @State private var showsResetConfirmation = false

    private func clear() {
        viewModel.clearFilters()
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedID) {
                if viewModel.hasLoaded {
                    let items = viewModel.visibleApplications
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            ReviewSummary(waiting: viewModel.pendingCount)
                            Divider()
                            ReviewFilters(choices: CoachVerificationFilter.allCases, selection: $viewModel.filter,
                                          title: { $0.title }, identifier: { "coach.status.\($0.rawValue)" },
                                          scope: "Status")
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("coach.statusFilter")
                            Divider()
                            ReviewQueueBar(count: "\(items.count) \(items.count == 1 ? "application" : "applications")",
                                           oldest: $viewModel.oldestFirst, active: viewModel.hasFilters, clear: clear)
                        }
                        .listRowBackground(NexusTheme.surface)
                    }

                    if let feedback = viewModel.feedbackMessage {
                        NexusFeedback(message: feedback)
                            .accessibilityIdentifier("coach.feedback")
                            .listRowBackground(NexusTheme.surface)
                    }
                    Section {
                        if items.isEmpty {
                            let empty = viewModel.totalCount == 0
                            ContentUnavailableView {
                                Label(empty ? "No applications yet" : "No matching applications", systemImage: "tray")
                            } description: {
                                Text(empty ? "New applications appear here." : "Try a different search or clear the filters.")
                            } actions: {
                                if empty {
                                    Button("Load samples") { showsResetConfirmation = true }
                                } else {
                                    Button("Clear filters", action: clear)
                                }
                            }
                            .listRowBackground(NexusTheme.surface)
                        } else {
                            ForEach(items) { application in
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
                        ContentUnavailableView {
                            Label("Applications unavailable", systemImage: "doc.badge.ellipsis")
                        } description: {
                            Text(viewModel.errorMessage ?? "The local file could not be read.")
                        } actions: {
                            Button("Retry loading applications") { viewModel.loadIfNeeded() }
                        }
                        .listRowBackground(NexusTheme.surface)
                    }

                } else {

                    ProgressView("Loading applications…")
                        .listRowBackground(NexusTheme.surface)
                }
            }
            .listStyle(.insetGrouped)
            .nexusReadingColumn()
            .safeAreaPadding(.bottom, 12)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(NexusTheme.background)
            .navigationTitle("Verification")
            .searchable(
                text: $viewModel.searchText,
                prompt: "Search coaches"
            )
            .navigationSplitViewColumnWidth(min: 328, ideal: 388, max: 464)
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
                        Image(systemName: "ellipsis.circle.fill")
                            .font(.system(size: 27, weight: .semibold))
                            .foregroundStyle(NexusTheme.accent)
                            .frame(minWidth: 48, minHeight: 48)
                            .contentShape(.rect)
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
                    selectedID = nil
                    viewModel.resetSampleData()
                }

                Button("Cancel", role: .cancel) { }

            } message: {
                Text(viewModel.loadFailed ? "A damaged archive can be replaced with fictional applications. A newer format or inaccessible file will be preserved." : "Restore the fictional applications and their original decisions. Other application records will be kept.")
            }
        } detail: {
            if let selectedID {
                CoachApplicationDetailView(viewModel: viewModel, applicationID: selectedID)
                    .id(selectedID)
            } else {
                ContentUnavailableView {
                    Label("Choose an application", systemImage: "checkmark.shield")
                } description: {
                    Text("Read the applicant’s experience and coaching statement before deciding.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(NexusTheme.background)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(NexusTheme.accent)
        .task {
            viewModel.loadIfNeeded()
        }
    }

    private func applicationRow(_ application: CoachApplication) -> some View {
        ReviewRecordRow(title: application.displayName, context: "\(application.game) · \(application.rank)",
                        reference: application.id,
                        status: application.hasEvidence ? application.status.title : "\(application.status.title) · No statement",
                        date: application.submittedAt)
    }
}

private struct CoachApplicationDetailView: View {
    let viewModel: CoachVerificationViewModel
    let applicationID: String
    @State private var draft = CoachReviewDraft()
    @FocusState private var editingReason: Bool

    var body: some View {
        Group {
            if let application = viewModel.application(withID: applicationID) {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(application.displayName).font(.title2.bold())
                            Text(application.username).foregroundStyle(NexusTheme.secondary)
                            Text("\(application.id) · \(application.status.title)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(application.status == .pending ? NexusTheme.gold : NexusTheme.accent)
                            Text("Local demo · Decisions stay on this device")
                                .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                    }
                    .listRowBackground(NexusTheme.surface)

                    Section("Gaming experience") {
                        LabeledContent("Game", value: application.game)
                        LabeledContent("Self-reported rank", value: application.rank)
                        LabeledContent("Experience", value: "\(application.yearsOfExperience) years")
                        LabeledContent("Submitted") { ReviewTimestamp(date: application.submittedAt) }
                    }
                    .listRowBackground(NexusTheme.surface)

                    Section("Biography") {
                        Text(application.biography).fixedSize(horizontal: false, vertical: true)
                    }
                    .listRowBackground(NexusTheme.surface)

                    Section("Written experience") {
                        Text(application.hasEvidence ? application.credentials :
                                "No statement provided. Approval requires written experience.")
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("coach.statement")
                    }
                    .listRowBackground(NexusTheme.surface)

                    if let error = viewModel.errorMessage {
                        Section {
                            NexusFeedback(message: error, problem: true)
                        }
                        .listRowBackground(NexusTheme.surface)
                    }
                    if application.status == .pending {
                        editor(application)
                    } else {
                        recorded(application)
                    }
                }
                .listStyle(.insetGrouped)
                .nexusReadingColumn()
                .safeAreaPadding(.bottom, 12)
                .scrollDismissesKeyboard(.interactively)
            } else {
                ContentUnavailableView("Application not found", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NexusTheme.background)
        .navigationTitle("Review coach")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(NexusTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .tint(NexusTheme.accent)
        .toolbar {
            if editingReason {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { editingReason = false }
                        .accessibilityIdentifier("coach.keyboardDone")
                        .accessibilityHint("Dismiss the keyboard")
                }
            }
        }
        .sheet(item: $draft.confirmation) { request in
            CoachDecisionSheet(applicant: request.application.displayName, reference: request.application.id,
                               approving: request.decision == .approved, reason: request.reason,
                               detail: request.decision == .approved
                                   ? "Local demo · List this coach in the demo directory. No live role changes."
                                   : "Local demo · Record a rejection on this device. No message will be sent.",
                               cancel: { draft.confirmation = nil },
                               submit: { draft.submit(request, to: viewModel) })
        }
    }

    private func editor(_ application: CoachApplication) -> some View {
        let reason = ReviewReason(draft.text)
        return Section("Verification decision") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Explain your decision. For a rejection, say what the applicant can improve.")
                    .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                TextField("Reason for the decision", text: $draft.text, axis: .vertical)
                    .focused($editingReason)
                    .lineLimit(2...6)
                    .padding(12)
                    .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("coach.rejectionReason")
                    .accessibilityHint(Text(reason.guidance))
                ReviewReasonHelp(reason: reason)
            }
            .padding(.vertical, 4)
            VStack(spacing: 10) {
                decisionButton(.approved, application: application,
                               allowed: reason.accepted != nil && application.hasEvidence)
                decisionButton(.rejected, application: application, allowed: reason.accepted != nil)
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(NexusTheme.surface)
    }

    private func decisionButton(_ decision: CoachVerificationStatus, application: CoachApplication,
                                allowed: Bool) -> some View {
        let approve = decision == .approved
        return Button(role: approve ? nil : .destructive) {
            editingReason = false
            draft.prepare(application, decision: decision)
        } label: {
            HStack {
                Image(systemName: allowed ? (approve ? "checkmark.shield" : "xmark.circle") : "lock")
                    .accessibilityHidden(true)
                Text(approve ? "Approve coach" : "Reject application")
            }
        }
        .buttonStyle(StudioAction())
        .disabled(!allowed || draft.confirmation != nil)
        .accessibilityHint(allowed ? "Review before saving" :
                            (approve && !application.hasEvidence ? "Written experience required" : "Enter a valid reason"))
        .accessibilityIdentifier(approve ? "coach.approve" : "coach.reject")
    }

    private func recorded(_ application: CoachApplication) -> some View {
        Section("Recorded decision") {
            Label(application.status.title,
                  systemImage: application.status == .approved ? "checkmark.shield.fill" : "xmark.circle.fill")
                .labelStyle(.titleAndIcon).font(.headline)
            if let reviewer = application.reviewedBy {
                LabeledContent("Recorded by", value: reviewer.capitalized + " demo")
            }
            if let reviewedAt = application.reviewedAt {
                LabeledContent("Reviewed") { ReviewTimestamp(date: reviewedAt) }
            }
            if let note = application.reviewNote {
                Text(note).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .accessibilityIdentifier("coach.recordedReason")
            }
            Text("Saved on this device. No live coach account was modified.")
                .font(.footnote).foregroundStyle(NexusTheme.secondary)
        }
        .listRowBackground(NexusTheme.surface)
    }
}

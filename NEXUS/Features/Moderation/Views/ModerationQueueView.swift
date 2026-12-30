import Foundation
import SwiftUI

// MARK: - NEXUS Moderation Dashboard

struct ModerationQueueView: View {
    @Bindable var viewModel: ModerationViewModel

    @State private var selectedID: String?
    @State private var showsResetConfirmation = false

    private func clear() {
        viewModel.clearFilters()
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedID) {
                if viewModel.hasLoaded {
                    let items = viewModel.visibleReports
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            ReviewSummary(waiting: viewModel.pendingCount)
                            focusControls
                            Divider()
                            ReviewFilters(choices: ModerationCategory.allCases, selection: $viewModel.category,
                                          title: { $0.rawValue }, identifier: { "moderation.category.\($0.rawValue)" },
                                          scope: "Category")
                            ReviewFilters(choices: ReportFilter.allCases, selection: $viewModel.filter,
                                          title: { $0.title }, identifier: { "moderation.status.\($0.rawValue)" },
                                          scope: "Status")
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("moderation.statusFilter")
                            Divider()
                            ReviewQueueBar(count: "\(items.count) \(items.count == 1 ? "report" : "reports")",
                                           oldest: $viewModel.oldestFirst, active: viewModel.hasFilters, clear: clear)
                        }
                        .listRowBackground(NexusTheme.surface)
                    }

                    if let feedback = viewModel.feedbackMessage {
                        NexusFeedback(message: feedback)
                            .accessibilityIdentifier("moderation.feedback")
                            .listRowBackground(NexusTheme.surface)
                    }
                    Section {
                        if items.isEmpty {
                            let empty = viewModel.totalCount == 0
                            ContentUnavailableView {
                                Label(empty ? "No reports yet" : "No matching reports", systemImage: "tray")
                            } description: {
                                Text(empty ? "New reports appear here." : "Try a different search or clear the filters.")
                            } actions: {
                                if empty {
                                    Button("Load samples") { showsResetConfirmation = true }
                                } else {
                                    Button("Clear filters", action: clear)
                                }
                            }
                            .listRowBackground(NexusTheme.surface)
                        } else {
                            ForEach(items) { report in
                                NavigationLink(value: report.id) {
                                    ModerationReportRow(
                                        report: report
                                    )
                                }
                                .accessibilityIdentifier(
                                    "report.\(report.id)"
                                )
                                .listRowBackground(NexusTheme.surface)
                            }
                        }
                    }

                } else if viewModel.loadFailed {

                    // MARK: Error state

                    Section {
                        ContentUnavailableView {
                            Label(
                                "Reports not loaded",
                                systemImage: "exclamationmark.triangle"
                            )
                        } description: {
                            Text(
                                "The local file could not be read. Retry or reset the sample reports."
                            )
                        } actions: {
                            Button("Retry") {
                                viewModel.loadIfNeeded()
                            }
                        }
                        .listRowBackground(NexusTheme.surface)
                    }

                } else {

                    // MARK: Loading state

                    ProgressView("Loading local reports…")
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
            .navigationTitle("Reports")
            .onChange(of: viewModel.filter) { _, value in
                if value == .reviewed || value == .dismissed { viewModel.priorityOnly = false }
            }
            .toolbarBackground(
                NexusTheme.background,
                for: .navigationBar
            )
            .toolbarBackground(.visible, for: .navigationBar)

            .searchable(
                text: $viewModel.searchText,
                prompt: "Search reports"
            )

            .navigationSplitViewColumnWidth(min: 328, ideal: 388, max: 464)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(
                            "Reset sample reports",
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
                    .accessibilityLabel("Demo options")
                }
            }

            .confirmationDialog(
                "Reset the local sample reports?",
                isPresented: $showsResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Reset samples", role: .destructive) {

                    selectedID = nil
                    viewModel.resetSampleData()
                }

                Button("Cancel", role: .cancel) { }
            } message: {
                Text(
                    viewModel.loadFailed ? "A damaged archive can be replaced with fictional reports, losing its submissions. A newer format or inaccessible file will be preserved." : "Restores the fictional examples. Reports submitted by Player and Coach keep their decisions."
                )
            }
        } detail: {
            if let selectedID {
                ModerationDetailView(viewModel: viewModel, reportID: selectedID)
                    .id(selectedID)
            } else {
                ContentUnavailableView {
                    Label("Choose a report", systemImage: "flag")
                } description: {
                    Text("Inspect the evidence and the effect of each action before deciding.")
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
        .alert(
            "Unable to complete the action",
            isPresented: hasError
        ) {
            Button("OK", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(
                viewModel.errorMessage ?? "Please try again."
            )
        }
    }

    private var focusControls: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.priorityOnly.toggle()
                if viewModel.priorityOnly { viewModel.filter = .all }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: viewModel.priorityOnly ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .accessibilityHidden(true)
                    Text("\(viewModel.highPriorityCount) high priority")
                }
                .foregroundStyle(NexusTheme.gold)
                .frame(minHeight: 44).contentShape(.rect)
            }
            .accessibilityIdentifier("moderation.priority")
            .accessibilityAddTraits(viewModel.priorityOnly ? .isSelected : [])
            Spacer(minLength: 0)
            Button {
                viewModel.priorityOnly = false
                viewModel.filter = .reviewed
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath").accessibilityHidden(true)
                    Text("History · \(viewModel.reviewedCount)")
                }
                .frame(minHeight: 44).contentShape(.rect)
            }
            .accessibilityIdentifier("moderation.history")
            .accessibilityAddTraits(viewModel.filter == .reviewed ? .isSelected : [])
        }
        .buttonStyle(.borderless)
        .font(.subheadline.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: {
                viewModel.errorMessage != nil
            },
            set: {
                if !$0 {
                    viewModel.errorMessage = nil
                }
            }
        )
    }
}

private struct ModerationReportRow: View {
    let report: ModerationReport

    var body: some View {
        let priority = report.status == .pending && report.priority == .high
        ReviewRecordRow(title: report.reason,
                        context: "\(report.evidenceKind.title) · \(report.reportedPlayer)",
                        reference: report.id,
                        status: priority ? "High priority · Pending" : report.status.title,
                        date: report.reportedAt, priority: priority)
    }
}

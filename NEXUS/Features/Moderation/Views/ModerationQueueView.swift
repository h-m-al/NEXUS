import Foundation
import SwiftUI

// MARK: - NEXUS Moderation Dashboard

struct ModerationQueueView: View {
    @Bindable var viewModel: ModerationViewModel

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsResetConfirmation = false

    var body: some View {
        let metrics = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        NavigationStack {
            List {

                // MARK: Admin workspace

                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(
                            "Admin workspace",
                            systemImage: "shield.lefthalf.filled"
                        )
                        .font(.headline)
                        .foregroundStyle(NexusTheme.accent)

                        Text("Review the evidence and record a decision.")
                            .font(.subheadline)
                            .foregroundStyle(NexusTheme.text)

                        Text("Local demonstration data. No live accounts or Firebase connection.")
                            .font(.caption)
                            .foregroundStyle(NexusTheme.secondary)
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(NexusTheme.surface)
                }

                if viewModel.hasLoaded {

                    // MARK: Statistics

                    Section {
                        metrics {
                            metric(
                                value: viewModel.pendingCount,
                                label: "Open reports"
                            )

                            metric(
                                value: viewModel.highPriorityCount,
                                label: "High priority"
                            )
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(NexusTheme.surface)
                    }

                    // MARK: Report filters

                    Section("Filters") {
                        categoryFilters
                            .padding(.vertical, 4)
                            .listRowBackground(NexusTheme.surface)

                        Picker(
                            "Report status",
                            selection: $viewModel.filter
                        ) {
                            ForEach(ReportFilter.allCases) { filter in
                                Text(filter.title)
                                    .tag(filter)
                            }
                        }
                        .modifier(ModerationStatusPresentation(usesList: typeSize.isAccessibilitySize))
                        .accessibilityIdentifier(
                            "moderation.statusFilter"
                        )
                        .listRowBackground(NexusTheme.surface)
                    }

                    // MARK: Feedback

                    if let feedback = viewModel.feedbackMessage {
                        Section {
                            Label(
                                feedback,
                                systemImage: "checkmark.circle"
                            )
                            .font(.callout)
                            .foregroundStyle(NexusTheme.accent)
                            .accessibilityIdentifier(
                                "moderation.feedback"
                            )
                            .listRowBackground(NexusTheme.surface)
                        }
                    }

                    // MARK: Reports

                    Section("Reports") {
                        if viewModel.visibleReports.isEmpty {
                            ContentUnavailableView(
                                "No matching reports",
                                systemImage: "checkmark.shield",
                                description: Text(
                                    "Try another category, status or search term."
                                )
                            )
                            .listRowBackground(NexusTheme.surface)

                        } else {
                            ForEach(viewModel.visibleReports) { report in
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
            .scrollContentBackground(.hidden)
            .background(NexusTheme.background)
            .navigationTitle("Reports")
            .toolbarBackground(
                NexusTheme.background,
                for: .navigationBar
            )
            .toolbarBackground(.visible, for: .navigationBar)

            .searchable(
                text: $viewModel.searchText,
                prompt: "Search reports"
            )

            .navigationDestination(for: String.self) { reportID in
                ModerationDetailView(
                    viewModel: viewModel,
                    reportID: reportID
                )
            }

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
                        Image(systemName: "ellipsis.circle")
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

                    viewModel.resetSampleData()
                }

                Button("Cancel", role: .cancel) { }
            } message: {
                Text(
                    viewModel.loadFailed ? "A damaged archive can be replaced with fictional reports, losing its submissions. A newer format or inaccessible file will be preserved." : "Restores the fictional examples. Reports submitted by Player and Coach keep their decisions."
                )
            }
        }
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

    // MARK: - Category filter controls

    private var categoryFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ModerationCategory.allCases) { category in

                    let isSelected = viewModel.category == category

                    Button {
                        viewModel.category = category
                    } label: {
                        Text(category.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(
                                isSelected
                                ? NexusTheme.onAccent
                                : NexusTheme.secondary
                            )
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(
                                isSelected
                                ? NexusTheme.accent
                                : NexusTheme.raised,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(
                        isSelected ? .isSelected : []
                    )
                    .accessibilityIdentifier(
                        "moderation.category.\(category.rawValue)"
                    )
                }
            }
        }
    }

    // MARK: - Error binding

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

    // MARK: - Statistic card

    private func metric(
        value: Int,
        label: String
    ) -> some View {

        VStack(alignment: .leading, spacing: 6) {
            Text(value, format: .number)
                .font(.title2.weight(.bold))
                .foregroundStyle(NexusTheme.gold)
                .monospacedDigit()

            Text(label)
                .font(.caption)
                .foregroundStyle(NexusTheme.secondary)
        }
        .padding(12)
        .frame(
            maxWidth: .infinity,
            minHeight: 76,
            alignment: .leading
        )
        .background(
            NexusTheme.raised,
            in: RoundedRectangle(cornerRadius: 16)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(value, format: .number))
    }
}

// The list presents each status on its own row at accessibility text sizes.
struct ModerationStatusPresentation: ViewModifier {
    let usesList: Bool

    func body(content: Content) -> some View {
        if usesList {
            content.pickerStyle(.navigationLink)
        } else {
            content.pickerStyle(.segmented)
        }
    }
}

// MARK: - Reusable report row

private struct ModerationReportRow: View {
    let report: ModerationReport

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {

            HStack {
                Text(report.id)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NexusTheme.secondary)

                Spacer()

                Text(report.status.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NexusTheme.text)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        NexusTheme.raised,
                        in: Capsule()
                    )
            }

            Text("\(report.evidenceKind.title) · \(report.reportedPlayer)")
                .font(.headline)
                .foregroundStyle(NexusTheme.text)

            Text(report.reason)
                .font(.subheadline)
                .foregroundStyle(NexusTheme.secondary)

            if report.priority == .high &&
                report.status == .pending {

                Label(
                    "High priority",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(NexusTheme.gold)
            }
        }
        .padding(.vertical, 8)
    }
}

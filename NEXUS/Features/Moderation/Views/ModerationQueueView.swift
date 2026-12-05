
import SwiftUI

// MARK: - NEXUS Moderation Dashboard

struct ModerationQueueView: View {
    @Bindable var viewModel: ModerationViewModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var showsResetConfirmation = false
    @State private var selectedCategory: ModerationCategory = .all

    private var colors: ModerationQueueColors {
        ModerationQueueColors(dark: colorScheme == .dark)
    }

    private var filteredReports: [ModerationReport] {
        viewModel.visibleReports.filter {
            selectedCategory.includes($0)
        }
    }

    var body: some View {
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
                        .foregroundStyle(colors.accent)

                        Text("A better community starts with care.")
                            .font(.subheadline)
                            .foregroundStyle(colors.primary)

                        Text("Local demonstration data. No live accounts or Firebase connection.")
                            .font(.caption)
                            .foregroundStyle(colors.secondary)
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(colors.surface)
                }

                if viewModel.hasLoaded {

                    // MARK: Statistics

                    Section {
                        HStack(alignment: .top, spacing: 12) {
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
                        .listRowBackground(colors.surface)
                    }

                    // MARK: Report filters

                    Section("Filters") {
                        categoryFilters
                            .padding(.vertical, 4)
                            .listRowBackground(colors.surface)

                        Picker(
                            "Report status",
                            selection: $viewModel.filter
                        ) {
                            ForEach(ReportFilter.allCases) { filter in
                                Text(filter.title)
                                    .tag(filter)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier(
                            "moderation.statusFilter"
                        )
                        .listRowBackground(colors.surface)
                    }

                    // MARK: Feedback

                    if let feedback = viewModel.feedbackMessage {
                        Section {
                            Label(
                                feedback,
                                systemImage: "checkmark.circle"
                            )
                            .font(.callout)
                            .foregroundStyle(colors.accent)
                            .accessibilityIdentifier(
                                "moderation.feedback"
                            )
                            .listRowBackground(colors.surface)
                        }
                    }

                    // MARK: Reports

                    Section("Reports") {
                        if filteredReports.isEmpty {
                            ContentUnavailableView(
                                "No matching reports",
                                systemImage: "checkmark.shield",
                                description: Text(
                                    "Try another category, status or search term."
                                )
                            )
                            .listRowBackground(colors.surface)

                        } else {
                            ForEach(filteredReports) { report in
                                NavigationLink(value: report.id) {
                                    ModerationReportRow(
                                        report: report,
                                        colors: colors
                                    )
                                }
                                .accessibilityIdentifier(
                                    "report.\(report.id)"
                                )
                                .listRowBackground(colors.surface)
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
                        .listRowBackground(colors.surface)
                    }

                } else {

                    // MARK: Loading state

                    ProgressView("Loading local reports…")
                        .listRowBackground(colors.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(colors.background)
            .navigationTitle("Reports")
            .toolbarBackground(
                colors.background,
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
                    selectedCategory = .all
                    viewModel.resetSampleData()
                }

                Button("Cancel", role: .cancel) { }
            } message: {
                Text(
                    "This resets fictional reports on this device. It does not affect live accounts."
                )
            }
        }
        .tint(colors.accent)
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

                    let isSelected = selectedCategory == category

                    Button {
                        selectedCategory = category
                    } label: {
                        Text(category.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(
                                isSelected
                                ? colors.onAccent
                                : colors.secondary
                            )
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(
                                isSelected
                                ? colors.accent
                                : colors.raised,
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
                .foregroundStyle(colors.gold)
                .monospacedDigit()

            Text(label)
                .font(.caption)
                .foregroundStyle(colors.secondary)
        }
        .padding(12)
        .frame(
            maxWidth: .infinity,
            minHeight: 76,
            alignment: .leading
        )
        .background(
            colors.raised,
            in: RoundedRectangle(cornerRadius: 16)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Report category

private enum ModerationCategory: String, CaseIterable, Identifiable {
    case all = "All"
    case clips = "Clips"
    case comments = "Comments"
    case users = "Users"

    var id: Self { self }

    func includes(_ report: ModerationReport) -> Bool {
        switch self {
        case .all:
            return true

        case .clips:
            return report.kind == .clip

        case .comments:
            return report.kind == .comment

        case .users:
            return report.kind == .player
        }
    }
}

// MARK: - Reusable report row

private struct ModerationReportRow: View {
    let report: ModerationReport
    let colors: ModerationQueueColors

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {

            HStack {
                Text(report.id)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(colors.secondary)

                Spacer()

                Text(report.status.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(colors.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        colors.raised,
                        in: Capsule()
                    )
            }

            Text("\(report.kind.title) · \(report.reportedPlayer)")
                .font(.headline)
                .foregroundStyle(colors.primary)

            Text(report.reason)
                .font(.subheadline)
                .foregroundStyle(colors.secondary)

            if report.priority == .high &&
                report.status == .pending {

                Label(
                    "High priority",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(colors.gold)
            }
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Adaptive NEXUS color palette

 struct ModerationQueueColors {
    let dark: Bool

    var background: Color {
        Self.rgb(dark ? 0x0B1118 : 0xF2F5F8)
    }

    var surface: Color {
        Self.rgb(dark ? 0x151F2B : 0xFFFFFF)
    }

    var raised: Color {
        Self.rgb(dark ? 0x213040 : 0xE5EBF1)
    }

    var accent: Color {
        Self.rgb(dark ? 0x63CDBD : 0x006C61)
    }

    var onAccent: Color {
        Self.rgb(dark ? 0x082D27 : 0xFFFFFF)
    }

    var primary: Color {
        Self.rgb(dark ? 0xF4F7FB : 0x172534)
    }

    var secondary: Color {
        Self.rgb(dark ? 0xAFBECE : 0x42566A)
    }

    var gold: Color {
        Self.rgb(dark ? 0xF8D398 : 0x78500D)
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }
}

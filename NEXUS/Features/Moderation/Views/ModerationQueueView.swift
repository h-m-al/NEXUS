import SwiftUI

struct ModerationQueueView: View {
    @Bindable var viewModel: ModerationViewModel
    @State private var showsResetConfirmation = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("NEXUS · Admin demo").font(.headline)
                            Text("Fictional reports, saved on this device. No live accounts or Firebase connection.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "shield.lefthalf.filled").foregroundStyle(.teal)
                    }
                    .padding(.vertical, 4)
                }

                if viewModel.hasLoaded {
                    Section {
                        HStack(alignment: .top, spacing: 20) {
                            metric(value: viewModel.pendingCount, label: "Pending")
                            metric(value: viewModel.highPriorityCount, label: "High priority")
                        }
                        .padding(.vertical, 4)

                        Picker("Report status", selection: $viewModel.filter) {
                            ForEach(ReportFilter.allCases) { filter in
                                Text(filter.title).tag(filter)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("moderation.statusFilter")
                    }

                    if let feedback = viewModel.feedbackMessage {
                        Section {
                            Label(feedback, systemImage: "checkmark.circle")
                                .font(.callout).foregroundStyle(.secondary)
                                .accessibilityIdentifier("moderation.feedback")
                        }
                    }

                    Section("Reports") {
                        if viewModel.visibleReports.isEmpty {
                            ContentUnavailableView(
                                "No matching reports", systemImage: "checkmark.shield",
                                description: Text("Try another status or clear the search. Dismissed reports remain under Dismissed or All.")
                            )
                        } else {
                            ForEach(viewModel.visibleReports) { report in
                                NavigationLink(value: report.id) {
                                    ModerationReportRow(report: report)
                                }
                                .accessibilityIdentifier("report.\(report.id)")
                            }
                        }
                    }
                } else if viewModel.loadFailed {
                    Section {
                        ContentUnavailableView {
                            Label("Reports not loaded", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text("The local file could not be read. Retry, or explicitly reset the fictional samples from the menu.")
                        } actions: {
                            Button("Retry") { viewModel.loadIfNeeded() }
                        }
                    }
                } else {
                    ProgressView("Loading local reports…")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Moderation")
            .searchable(text: $viewModel.searchText, prompt: "Report ID, player or reason")
            .navigationDestination(for: String.self) { reportID in
                ModerationDetailView(viewModel: viewModel, reportID: reportID)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Reset sample reports", role: .destructive) {
                            showsResetConfirmation = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Demo options")
                }
            }
            .confirmationDialog(
                "Reset the local sample reports?", isPresented: $showsResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Reset samples", role: .destructive) {
                    viewModel.resetSampleData()
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("This replaces local demo decisions with the original fictional reports. It does not affect a server or live accounts.")
            }
        }
        .tint(.teal)
        .task { viewModel.loadIfNeeded() }
        .alert("Unable to complete the action", isPresented: hasError) {
            Button("OK", role: .cancel) { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "Please try again.")
        }
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }

    private func metric(value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value, format: .number).font(.title2.weight(.semibold)).monospacedDigit()
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct ModerationReportRow: View {
    let report: ModerationReport

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(report.id).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(report.status.title).font(.caption.weight(.semibold))
            }
            Text(report.reason).font(.headline)
            Text("\(report.kind.title) · \(report.reportedPlayer)")
                .font(.subheadline).foregroundStyle(.secondary)
            if report.priority == .high && report.status == .pending {
                Label("High priority", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 6)
    }
}

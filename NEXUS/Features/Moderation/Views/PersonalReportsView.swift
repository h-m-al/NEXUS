import SwiftUI

/// The history never receives a moderation model or opens an administrator view.
struct PersonalReportsView: View {
    let history: PersonalReports
    @Environment(\.scenePhase) private var phase
    @State private var rows: [PersonalReportReceipt]?
    @State private var failed = false

    var body: some View {
        Group {
            if !history.isActive {
                ReceiptUnavailable()
            } else if failed {
                ReceiptReadError(retry: refresh)
            } else if let rows {
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label("No reports yet", systemImage: "flag")
                    } description: {
                        Text("When you report a clip, comment or message, you can follow its review here.")
                    }
                    .accessibilityIdentifier("local.reports.empty")
                } else {
                    List {
                        Section {
                            ForEach(rows) { row in
                                NavigationLink {
                                    PersonalReportView(history: history, reportID: row.id)
                                } label: {
                                    ReceiptRow(receipt: row)
                                }
                                .accessibilityIdentifier("local.reports.item." + row.id)
                            }
                        } header: {
                            HStack {
                                Text("\(rows.count) \(rows.count == 1 ? "report" : "reports")")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(NexusTheme.text)
                                Spacer()
                                Text("Local demo").foregroundStyle(NexusTheme.accent)
                            }
                            .textCase(nil)
                        } footer: {
                            Text("Only reports from this demo profile on this device appear here.")
                        }
                        .listRowBackground(NexusTheme.surface)
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .nexusReadingColumn()
                    .safeAreaPadding(.bottom, 12)
                    .refreshable { refresh() }
                }
            } else {
                ProgressView("Loading reports…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NexusTheme.background)
        .navigationTitle("My Reports")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onAppear(perform: refresh)
        .onChange(of: phase) { _, next in if next == .active { refresh() } }
    }

    private func refresh() {
        do {
            rows = try history.receipts()
            failed = false
        } catch {
            rows = nil
            failed = true
        }
    }
}

private struct ReceiptRow: View {
    let receipt: PersonalReportReceipt

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ReceiptStatus(status: receipt.status)
            Text(receipt.summary).font(.headline).foregroundStyle(NexusTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(receipt.category.title) · \(receipt.reason)")
                .font(.subheadline).foregroundStyle(NexusTheme.secondary)
            StudioPair {
                Text(receipt.shortReference).monospacedDigit()
            } second: {
                Text(receipt.submittedAt, format: .dateTime.day().month().year())
            }
            .font(.footnote).foregroundStyle(NexusTheme.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private extension PersonalReportReceipt {
    var shortReference: String { String(id.prefix(12)) }

    @MainActor
    var highlight: GamingHighlight? {
        guard let catalogID else { return nil }
        return LocalHighlightRepository.catalog.first { $0.id == catalogID }
    }

    @MainActor
    var summary: String {
        if let highlight { return highlight.title }
        switch category {
        case .clip: return "Reported highlight"
        case .comment: return String(content.prefix(84)) + (content.count > 84 ? "…" : "")
        case .message: return "Reported message"
        case .player: return "Reported player"
        }
    }
}

private struct ReceiptStatus: View {
    let status: PersonalReportReceipt.Status

    private var symbol: String {
        switch status {
        case .pending: "clock"
        case .reviewed: "checkmark.circle.fill"
        case .dismissed: "minus.circle"
        }
    }

    var body: some View {
        Label(status.rawValue, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(status == .pending ? NexusTheme.gold :
                             status == .reviewed ? NexusTheme.accent : NexusTheme.secondary)
            .accessibilityLabel(Text(status.rawValue))
            .accessibilityIdentifier("local.receipt.status")
    }
}

struct PersonalReportView: View {
    let history: PersonalReports
    let reportID: String
    @Environment(\.scenePhase) private var phase
    @State private var receipt: PersonalReportReceipt?
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        Group {
            if !history.isActive {
                ReceiptUnavailable()
            } else if failed {
                ReceiptReadError(retry: refresh)
            } else if let receipt {
                details(receipt)
            } else if loaded {
                ReceiptUnavailable()
            } else {
                ProgressView("Loading report…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NexusTheme.background)
        .navigationTitle("Report receipt")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onAppear(perform: refresh)
        .onChange(of: phase) { _, next in if next == .active { refresh() } }
    }

    private func details(_ item: PersonalReportReceipt) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    ReceiptStatus(status: item.status)
                    Text(item.reason).font(.title3.bold())
                    Text(item.id).font(.footnote.monospacedDigit()).foregroundStyle(NexusTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .accessibilityIdentifier("local.receipt.reference")
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .contain)
                LabeledContent("Category", value: item.category.title)
                LabeledContent("Submitted") { ReviewTimestamp(date: item.submittedAt) }
            } header: {
                Text("Your report · Local demo")
            }
            .listRowBackground(NexusTheme.surface)

            Section(item.status == .pending ? "Review status" : "Moderator decision") {
                if let date = item.reviewedAt {
                    LabeledContent("Reviewed") { ReviewTimestamp(date: date) }
                }
                Text(item.displayExplanation)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("local.receipt.explanation")
            }
            .listRowBackground(NexusTheme.surface)

            Section("Reported content") {
                Text(item.content).fixedSize(horizontal: false, vertical: true)
            }
            .listRowBackground(NexusTheme.surface)
            if let clip = item.highlight {
                ReportHighlightPreview(highlight: clip)
                    .listRowBackground(NexusTheme.surface)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .nexusReadingColumn()
        .safeAreaPadding(.bottom, 12)
        .refreshable { refresh() }
    }

    private func refresh() {
        do {
            receipt = try history.receipt(id: reportID)
            failed = false
        } catch {
            receipt = nil
            failed = true
        }
        loaded = true
    }
}

private struct ReceiptUnavailable: View {
    var body: some View {
        ContentUnavailableView("Report unavailable", systemImage: "lock",
                               description: Text("Return to My Reports in the profile that submitted it."))
    }
}

private struct ReceiptReadError: View {
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Reports unavailable", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Couldn’t read reports on this device. Your records haven’t been replaced.")
        } actions: {
            Button("Try again", action: retry)
        }
    }
}

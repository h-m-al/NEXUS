import Foundation
import SwiftUI

struct ModerationDetailView: View {

    let viewModel: ModerationViewModel
    let reportID: String


    @State private var selectedDecision: ReportStatus?
    @State private var showsDecisionConfirmation = false

    // MARK: - Main View

    var body: some View {
        Group {
            if let report = viewModel.report(withID: reportID) {

                List {

                    // Report summary

                    Section {
                        reportSummary(report)
                            .listRowBackground(NexusTheme.surface)
                    }

                    // Reported evidence

                    Section("Reported content") {
                        VStack(alignment: .leading, spacing: 14) {

                            Image(systemName: evidenceIcon(report.evidenceKind))
                                .font(.system(size: 32))
                                .foregroundStyle(NexusTheme.accent)
                                .accessibilityHidden(true)

                            Text(report.evidenceKind.title)
                                .font(.headline)
                                .foregroundStyle(NexusTheme.text)

                            Text("Sample evidence")
                                .font(.caption)
                                .foregroundStyle(NexusTheme.secondary)

                            Text(report.contentPreview)
                                .font(.body)
                                .foregroundStyle(NexusTheme.text)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 10)
                        .frame(
                            maxWidth: .infinity,
                            alignment: .leading
                        )
                        .listRowBackground(NexusTheme.surface)
                    }

                    // Reporter's note

                    Section("Reporter's note") {
                        HStack(alignment: .top, spacing: 12) {

                            Image(systemName: "text.bubble")
                                .foregroundStyle(NexusTheme.accent)
                                .accessibilityHidden(true)

                            Text(report.reporterNote)
                                .font(.subheadline)
                                .foregroundStyle(NexusTheme.text)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 8)
                        .listRowBackground(NexusTheme.surface)
                    }

                    // Report information

                    Section("Report information") {

                        LabeledContent(
                            "Reference",
                            value: report.id
                        )
                        .listRowBackground(NexusTheme.surface)

                        LabeledContent(
                            "Type",
                            value: report.evidenceKind.title
                        )
                        .listRowBackground(NexusTheme.surface)

                        LabeledContent("Reported") {
                            Text(
                                report.reportedAt,
                                format: .dateTime.day().month().hour().minute()
                            )
                        }
                        .listRowBackground(NexusTheme.surface)
                    }

                    // Moderation actions

                    Section {

                        if report.status == .pending {

                            actionButton(
                                title: "Issue warning",
                                icon: "exclamationmark.shield",
                                decision: .warned,
                                color: NexusTheme.gold
                            )

                            actionButton(
                                title: "Suspend for 7 days",
                                icon: "clock.badge.exclamationmark",
                                decision: .suspended,
                                color: NexusTheme.gold
                            )

                            actionButton(
                                title: "Ban account",
                                icon: "hand.raised.fill",
                                decision: .banned,
                                color: NexusTheme.danger
                            )

                            actionButton(
                                title: "Dismiss report",
                                icon: "xmark.shield",
                                decision: .dismissed,
                                color: NexusTheme.secondary
                            )

                        } else {

                            reviewedSummary(report)
                                .listRowBackground(NexusTheme.surface)
                        }

                    } header: {
                        Text(
                            report.status == .pending
                            ? "Choose an appropriate action"
                            : "Recorded decision"
                        )
                    } footer: {
                        Text(
                            "Local demonstration only. Decisions do not affect live accounts."
                        )
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(NexusTheme.background)

            } else {

                ContentUnavailableView(
                    "Report not found",
                    systemImage: "doc.questionmark",
                    description: Text(
                        "Return to Reports and select another report."
                    )
                )
            }
        }
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity
        )
        .background(NexusTheme.background)
        .navigationTitle("Review report")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(
            NexusTheme.background,
            for: .navigationBar
        )
        .toolbarBackground(
            .visible,
            for: .navigationBar
        )
        .tint(NexusTheme.accent)

        // Confirm decisions before saving

        .confirmationDialog(
            "Confirm moderation decision",
            isPresented: $showsDecisionConfirmation,
            titleVisibility: .visible,
            presenting: selectedDecision
        ) { decision in

            Button(
                decisionTitle(decision),
                role: decision == .banned ||
                      decision == .suspended ||
                      decision == .dismissed
                      ? .destructive : nil
            ) {
                viewModel.reviewReport(
                    withID: reportID,
                    decision: decision
                )
            }
            .accessibilityIdentifier(
                decision == .dismissed
                ? "moderation.confirmDismissal"
                : "moderation.confirm.\(decision.rawValue)"
            )

            Button("Cancel", role: .cancel) { }

        } message: { decision in
            Text(decisionMessage(decision))
        }
    }

    // MARK: - Report Summary

    private func reportSummary(
        _ report: ModerationReport
    ) -> some View {

        VStack(alignment: .leading, spacing: 12) {

            HStack {

                Text(report.id)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NexusTheme.secondary)

                Spacer()

                Text(report.status.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(
                        report.status == .pending
                        ? NexusTheme.gold
                        : NexusTheme.accent
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        NexusTheme.raised,
                        in: Capsule()
                    )
            }

            Text(report.reason)
                .font(.title2.weight(.bold))
                .foregroundStyle(NexusTheme.text)

            Label(
                report.reportedPlayer,
                systemImage: "person.crop.circle"
            )
            .font(.subheadline)
            .foregroundStyle(NexusTheme.secondary)

            Label(
                report.priority == .high
                ? "High priority"
                : "Normal priority",
                systemImage: report.priority == .high
                ? "exclamationmark.triangle.fill"
                : "flag"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(
                report.priority == .high
                ? NexusTheme.gold
                : NexusTheme.secondary
            )
        }
        .padding(.vertical, 10)
    }

    // MARK: - Reusable Action Button

    private func actionButton(
        title: String,
        icon: String,
        decision: ReportStatus,
        color: Color
    ) -> some View {

        Button {

            selectedDecision = decision
            showsDecisionConfirmation = true

        } label: {

            HStack(spacing: 12) {

                Image(systemName: icon)
                    .font(.system(size: 20))
                    .frame(width: 28)

                Text(title)
                    .font(.headline)

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(color)
            .frame(
                maxWidth: .infinity,
                minHeight: 44,
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(NexusTheme.raised)
        .accessibilityIdentifier(
            decision == .dismissed
            ? "moderation.dismissButton"
            : "moderation.action.\(decision.rawValue)"
        )
    }

    // MARK: - Reviewed Report

    private func reviewedSummary(
        _ report: ModerationReport
    ) -> some View {

        VStack(alignment: .leading, spacing: 12) {

            Label(
                "Review completed",
                systemImage: "checkmark.circle.fill"
            )
            .font(.headline)
            .foregroundStyle(NexusTheme.accent)

            Text(report.status.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(NexusTheme.text)

            if let reviewer = report.reviewedBy {
                LabeledContent("Recorded by", value: reviewer.capitalized + " demo")
            }
            if let reviewedAt = report.reviewedAt {

                LabeledContent("Reviewed") {
                    Text(
                        reviewedAt,
                        format: .dateTime.day().month().hour().minute()
                    )
                }
                .font(.subheadline)
                .foregroundStyle(NexusTheme.secondary)
            }

            Text(
                "The decision has been saved locally. This report cannot be reviewed twice."
            )
            .font(.caption)
            .foregroundStyle(NexusTheme.secondary)
        }
        .padding(.vertical, 8)
    }

    // MARK: - Decision Titles

    private func decisionTitle(
        _ decision: ReportStatus
    ) -> String {

        switch decision {
        case .warned:
            return "Issue warning"

        case .suspended:
            return "Suspend for 7 days"

        case .banned:
            return "Ban account"

        case .dismissed:
            return "Dismiss report"

        case .pending:
            return "Cancel"
        }
    }

    // MARK: - Confirmation Messages

    private func decisionMessage(
        _ decision: ReportStatus
    ) -> String {

        switch decision {

        case .warned:
            return "Record a warning against this fictional player?"

        case .suspended:
            return "Record a proposed seven-day suspension? No live account will be suspended."

        case .banned:
            return "Record a ban decision? No live account will be blocked."

        case .dismissed:
            return "Close this report without penalising the player?"

        case .pending:
            return "No moderation decision selected."
        }
    }

    // MARK: - Evidence Icon

    private func evidenceIcon(
        _ kind: ReportKind
    ) -> String {

        switch kind {
        case .clip:
            return "film"

        case .comment:
            return "text.bubble"

        case .message:
            return "envelope"

        case .player:
            return "person.crop.circle"
        }
    }
}

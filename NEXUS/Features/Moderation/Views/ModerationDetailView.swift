import Foundation
import SwiftUI

struct ModerationDetailView: View {

    let viewModel: ModerationViewModel
    let reportID: String


    @State private var explanation = ""
    @State private var permanentConfirmation = ""
    @FocusState private var editing: Bool
    @State private var selectedDecision: ReportStatus?
    @State private var showsDecisionConfirmation = false
    @State private var confirmation: PersonalDecisionRequest?
    @State private var confirmed: PersonalDecisionRequest?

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

                            Label(report.evidenceKind.title, systemImage: evidenceIcon(report.evidenceKind))
                                .labelStyle(.titleAndIcon).font(.headline)
                                .foregroundStyle(NexusTheme.text)
                            Text(report.submittedBy == nil ? "Local demo · Sample text" : "Local demo · Submitted text")
                                .font(.footnote).foregroundStyle(NexusTheme.secondary)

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

                    if report.evidenceKind == .clip {
                        if let id = report.catalogSubject,
                           let highlight = LocalHighlightRepository.catalog.first(where: { $0.id == id }) {
                            ReportHighlightPreview(highlight: highlight)
                        } else {
                            Section("Referenced highlight") {
                                Text("No original video is linked to this report. Only the written description is available.")
                                    .foregroundStyle(NexusTheme.secondary)
                                    .accessibilityIdentifier("moderation.clipUnavailable")
                            }
                            .listRowBackground(NexusTheme.surface)
                        }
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

                    if report.status == .pending {
                        Section {
                            let reason = ReviewReason(explanation)
                            VStack(alignment: .leading, spacing: 10) {
                                Text(report.submittedBy == nil
                                     ? "Record what the evidence supports. Leave out names and private details."
                                     : "Private Admin reason. Choose a separate explanation for the reporter when confirming.")
                                    .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                                TextField("Explain your decision", text: $explanation, axis: .vertical)
                                    .focused($editing).lineLimit(2...6)
                                    .padding(12)
                                    .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                                    .accessibilityIdentifier("moderation.reason")
                                    .accessibilityHint(Text(reason.guidance))
                                ReviewReasonHelp(reason: reason)
                            }
                            .listRowBackground(NexusTheme.surface)
                        } header: {
                            Text("Decision record")
                        }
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
                            ? (ReviewQuery.reason(explanation) == nil
                                ? "Enter a valid reason to unlock actions" : "Choose an action")
                            : "Recorded decision"
                        )
                    } footer: {
                        Text(
                            "Local demonstration only. Decisions do not affect live accounts."
                        )
                    }
                }
                .listStyle(.insetGrouped)
                .nexusReadingColumn()
                .safeAreaPadding(.bottom, 12)
                .scrollDismissesKeyboard(.interactively)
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

        .toolbar {
            if editing {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editing = false }.accessibilityIdentifier("moderation.keyboardDone")
                }
            }
        }

        // Complete a reporter-facing decision after the sheet is gone so
        // the queue can display an existing save error without two presenters.
        .sheet(item: $confirmation, onDismiss: saveConfirmedDecision) { request in
            PersonalDecisionSheet(request: request) { result in
                guard confirmation?.id == result.id, confirmed == nil else { return }
                confirmed = result
                confirmation = nil
            }
        }

        // The original sample workflow has no reporter to notify.

        .alert(
            "Confirm moderation decision",
            isPresented: $showsDecisionConfirmation,
            presenting: selectedDecision
        ) { decision in

            if decision == .banned {
                TextField("Type BAN to confirm", text: $permanentConfirmation)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .accessibilityIdentifier("moderation.banPhrase")
            }
            Button(
                decisionTitle(decision),
                role: decision == .banned ||
                      decision == .suspended ||
                      decision == .dismissed
                      ? .destructive : nil
            ) {
                guard decision != .banned || permanentConfirmation == "BAN",
                      let reason = ReviewQuery.reason(explanation) else { return }
                viewModel.reviewReport(
                    withID: reportID,
                    decision: decision, reason: reason
                )
            }
            .disabled(decision == .banned && permanentConfirmation != "BAN")
            .accessibilityIdentifier(
                decision == .dismissed
                ? "moderation.confirmDismissal"
                : "moderation.confirm.\(decision.rawValue)"
            )

            Button("Cancel", role: .cancel) { }

        } message: { decision in
            Text("\(reportID) · \(decisionTitle(decision))\n\(decisionMessage(decision))\n\n\(ReviewReason(explanation).trimmed)")
        }
    }

    private func saveConfirmedDecision() {
        guard let request = confirmed else { return }
        confirmed = nil
        guard request.reportID == reportID, request.canConfirm,
              ReviewQuery.reason(explanation) == request.reason else { return }
        viewModel.reviewReport(withID: reportID, decision: request.decision,
                               reason: request.reason, reporterExplanation: request.message)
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

        let valid = ReviewQuery.reason(explanation) != nil
        return Button {
            guard !showsDecisionConfirmation, confirmation == nil, confirmed == nil,
                  let report = viewModel.report(withID: reportID), report.status == .pending,
                  let reason = ReviewQuery.reason(explanation) else { return }
            editing = false
            if report.submittedBy != nil {
                confirmation = PersonalDecisionRequest(reportID: reportID, decision: decision,
                                                       title: title, effect: decisionMessage(decision), reason: reason)
            } else {
                permanentConfirmation = ""
                selectedDecision = decision
                showsDecisionConfirmation = true
            }

        } label: {

            HStack(spacing: 12) {

                Image(systemName: icon)
                    .font(.system(size: 20))
                    .frame(width: 28)

                Text(title)
                    .font(.headline)

                Spacer()

                Image(systemName: valid ? "chevron.right" : "lock")
                    .accessibilityHidden(true)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(valid ? color : NexusTheme.secondary)
            .frame(
                maxWidth: .infinity,
                minHeight: 44,
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(NexusTheme.raised)
        .disabled(!valid)
        .accessibilityHint(valid ? "Review before saving" : "Enter a valid decision reason")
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

            if let reason = report.decisionReason {
                Text("Private Admin reason").font(.subheadline.weight(.semibold))
                Text(reason).font(.body).textSelection(.enabled)
            }
            if let message = report.reporterExplanation {
                Text("Shared with reporter").font(.subheadline.weight(.semibold))
                Text(message.message)
                    .accessibilityIdentifier("moderation.sharedExplanation")
            }
            if let reviewer = report.reviewedBy {
                LabeledContent("Recorded by", value: reviewer.capitalized + " demo")
            }
            if let reviewedAt = report.reviewedAt {

                LabeledContent("Reviewed") {
                    ReviewTimestamp(date: reviewedAt)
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
        .accessibilityElement(children: .contain)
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
            return "This permanently records the ban in the local case. No live account is blocked. Type BAN to confirm."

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

/// A personal report needs an explicit, safe explanation. There is no free
/// text path into a receipt and cancellation never creates a saved decision.
private struct PersonalDecisionSheet: View {
    let request: PersonalDecisionRequest
    let confirm: (PersonalDecisionRequest) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var message: ReporterExplanation?
    @State private var banPhrase = ""
    @State private var sent = false
    @FocusState private var editing: Bool

    private var result: PersonalDecisionRequest {
        var copy = request
        copy.message = message
        copy.banPhrase = banPhrase
        return copy
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(request.title).font(.headline)
                    Text(request.reportID).font(.footnote.monospacedDigit())
                        .foregroundStyle(NexusTheme.secondary)
                    Text(request.effect).font(.subheadline)
                } header: { Text("Local demo") }
                .listRowBackground(NexusTheme.surface)

                Section("Private Admin reason") {
                    Text(request.reason).fixedSize(horizontal: false, vertical: true)
                }
                .listRowBackground(NexusTheme.surface)

                Section("Shared with the reporter") {
                    Picker("Explanation", selection: $message) {
                        Text("Choose a reason").tag(ReporterExplanation?.none)
                        ForEach(ReporterExplanation.choices(for: request.decision), id: \.self) { choice in
                            Text(choice.title).tag(Optional(choice))
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("moderation.reporterExplanation")
                    if let message {
                        Text(message.message).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("moderation.receiptPreview")
                    } else {
                        Text("Choose what the reporter will see. Your private reason stays in Admin.")
                            .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                    }
                }
                .listRowBackground(NexusTheme.surface)

                if request.decision == .banned {
                    Section {
                        TextField("Type BAN to confirm", text: $banPhrase)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .focused($editing).submitLabel(.done).onSubmit { editing = false }
                            .accessibilityIdentifier("moderation.banPhrase")
                    }
                    .listRowBackground(NexusTheme.surface)
                }

                Section {
                    Button(role: request.decision == .warned ? nil : .destructive) {
                        guard result.canConfirm, !sent else { return }
                        sent = true
                        confirm(result)
                    } label: {
                        Text(request.title)
                    }
                    .buttonStyle(StudioAction())
                    .disabled(!result.canConfirm || sent)
                    .accessibilityIdentifier(request.decision == .dismissed
                                             ? "moderation.confirmDismissal"
                                             : "moderation.confirm.\(request.decision.rawValue)")
                }
                .listRowBackground(NexusTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .nexusReadingColumn(maximum: 600)
            .safeAreaPadding(.bottom, 12)
            .scrollDismissesKeyboard(.interactively)
            .background(NexusTheme.background)
            .navigationTitle("Confirm decision")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.disabled(sent)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editing = false }
                }
            }
        }
        .tint(NexusTheme.accent)
    }
}

// Confirmation sheet and post-execution outcome banner for Guided Repair.
import CloudVitalsCore
import SwiftUI

/// Confirmation sheet showing exact dry-run steps and affected paths before execution.
struct RepairConfirmationSheet: View {
  private static let maxDisplayedAffectedPaths = 25

  let plan: RepairPlan
  let isExecuting: Bool
  let onCancel: () -> Void
  let onConfirm: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(verbatim: "Confirm Repair Plan: \(plan.request.action.rawValue)")
        .font(.headline)
      Text(verbatim: "Review the exact dry-run steps below before applying changes.")
        .font(.callout)
        .foregroundStyle(.secondary)
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(Array(plan.steps.enumerated()), id: \.element.id) { index, step in
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: "\(index + 1). \(step.summary)")
                .font(.subheadline.weight(.semibold))
              Text(verbatim: step.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          if let stagingPath = plan.stagingPath {
            Text(verbatim: "Staging folder: \(stagingPath)")
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
          }
          if !plan.affectedPaths.isEmpty {
            Text(verbatim: "Affected Paths (\(plan.affectedPaths.count))")
              .font(.subheadline.weight(.semibold))
              .padding(.top, 4)
            ForEach(plan.affectedPaths.prefix(Self.maxDisplayedAffectedPaths), id: \.self) { path in
              Text(verbatim: path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            }
            if plan.affectedPaths.count > Self.maxDisplayedAffectedPaths {
              Text(
                verbatim:
                  "Showing first \(Self.maxDisplayedAffectedPaths) of "
                  + "\(plan.affectedPaths.count) items"
              )
              .font(.caption)
              .foregroundStyle(.secondary)
              .padding(.top, 2)
            }
          }
        }
        .padding(.trailing, 14)
      }
      .frame(maxHeight: 260)
      HStack {
        Spacer()
        Button("Cancel", action: onCancel)
          .disabled(isExecuting)
        Button(isExecuting ? "Executing..." : "Execute Repair", action: onConfirm)
          .buttonStyle(.borderedProminent)
          .disabled(isExecuting)
      }
    }
    .padding(20)
    .frame(width: 520)
    .interactiveDismissDisabled(isExecuting)
  }
}

/// Displays the post-execution verification verdict for a completed repair run.
struct RepairOutcomeBanner: View {
  let outcome: RepairOutcome

  private var tint: Color {
    switch outcome.status {
    case .succeeded: .green
    case .previewed: .blue
    case .failed: .red
    }
  }

  var body: some View {
    let actionName = outcome.plan.request.action.rawValue
    return VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: "Last Repair (\(actionName)): \(outcome.status.rawValue)")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(tint)
      Text(verbatim: outcome.verificationMessage)
        .font(.callout)
      if let preserved = outcome.preservedStagingPath {
        Text(verbatim: "Preserved staging folder: \(preserved)")
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.12)))
  }
}

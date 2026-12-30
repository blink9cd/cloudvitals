// Confirmation sheet with live execution progress and centered post-execution outcome banner.
import CloudVitalsCore
import SwiftUI

/// Confirmation sheet showing dry-run steps before execution and live progress while running.
struct RepairConfirmationSheet: View {
  private static let maxDisplayedAffectedPaths = 25

  let plan: RepairPlan
  let isExecuting: Bool
  let progress: RepairProgress?
  let startedAt: Date?
  let onCancel: () -> Void
  let onConfirm: () -> Void

  private var friendlyActionTitle: String {
    switch plan.request.action {
    case .bounceFileProvider: "Bounce FileProvider"
    case .retriggerUntracked: "Re-trigger Untracked Files"
    case .restartProvider: "Restart Provider"
    case .evictUploaded: "Evict Uploaded Files"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        verbatim: isExecuting
          ? "Running: \(friendlyActionTitle)"
          : "Confirm Repair Plan: \(friendlyActionTitle)"
      )
      .font(.headline)

      if isExecuting {
        RepairExecutionProgressPanel(progress: progress, startedAt: startedAt)
      } else {
        Text(verbatim: "Review the exact dry-run steps below before applying changes.")
          .font(.callout)
          .foregroundStyle(.secondary)
      }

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
            Text(verbatim: "Staging folder: \(abbreviateHomePath(stagingPath))")
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
          }
          if !plan.affectedPaths.isEmpty {
            Text(verbatim: "Affected Paths (\(plan.affectedPaths.count))")
              .font(.subheadline.weight(.semibold))
              .padding(.top, 4)
            ForEach(plan.affectedPaths.prefix(Self.maxDisplayedAffectedPaths), id: \.self) { path in
              Text(verbatim: abbreviateHomePath(path))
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
    .frame(width: 540)
    .interactiveDismissDisabled(isExecuting)
  }
}

/// Live progress indicator shown inside `RepairConfirmationSheet` while a repair is running.
private struct RepairExecutionProgressPanel: View {
  let progress: RepairProgress?
  let startedAt: Date?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        if let progress, progress.total > 0 {
          let percent = Int((Double(progress.completed) / Double(progress.total) * 100).rounded())
          Text(
            verbatim:
              "\(progress.phase) \(progress.completed) of \(progress.total) (\(percent)%)"
          )
          .font(.callout.weight(.medium))
          .monospacedDigit()
        } else {
          ProgressView()
            .controlSize(.small)
          Text(verbatim: progress?.phase ?? "Running repair...")
            .font(.callout.weight(.medium))
        }
        Spacer()
        if let startedAt {
          TimelineView(.periodic(from: startedAt, by: 1.0)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince(startedAt)))
            Text(verbatim: "Elapsed: \(formatElapsedSeconds(elapsed))")
              .font(.caption)
              .foregroundStyle(.secondary)
              .monospacedDigit()
          }
        }
      }

      if let progress, progress.total > 0 {
        ProgressView(value: Double(progress.completed), total: Double(progress.total))
          .progressViewStyle(.linear)
      }

      if let currentItem = progress?.currentItem, !currentItem.isEmpty {
        Text(verbatim: currentItem)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
  }

  private func formatElapsedSeconds(_ seconds: Int) -> String {
    let mins = seconds / 60
    let secs = seconds % 60
    return String(format: "%d:%02d", mins, secs)
  }
}

/// Displays the post-execution verification verdict with a vertically centered Dismiss button.
struct RepairOutcomeBanner: View {
  let outcome: RepairOutcome
  let onDismiss: () -> Void

  private var tint: Color {
    switch outcome.status {
    case .succeeded: .green
    case .previewed: .blue
    case .failed: .red
    }
  }

  var body: some View {
    let actionName = outcome.plan.request.action.rawValue
    return HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: "Last Repair (\(actionName)): \(outcome.status.rawValue)")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(tint)
        Text(verbatim: outcome.verificationMessage)
          .font(.callout)
        if let preserved = outcome.preservedStagingPath {
          Text(verbatim: "Preserved staging folder: \(abbreviateHomePath(preserved))")
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
      }
      Spacer(minLength: 8)
      Button("Dismiss", action: onDismiss)
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.12)))
  }
}

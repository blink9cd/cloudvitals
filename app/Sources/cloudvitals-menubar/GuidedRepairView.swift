// Guided Repair tab and dry-run confirmation sheet for DiagnosticsWindowView.
import CloudVitalsCore
import SwiftUI

/// Tab 3: Guided Repair cards that always preview a dry-run `RepairPlan` before executing.
struct GuidedRepairTabView: View {
  let viewModel: CloudVitalsViewModel

  private var keepStagingBinding: Binding<Bool> {
    Binding(
      get: { viewModel.keepStaging },
      set: { viewModel.keepStaging = $0 }
    )
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if let repairError = viewModel.repairError {
          Text(verbatim: repairError)
            .font(.callout)
            .foregroundStyle(.red)
        }
        if let outcome = viewModel.repairOutcome {
          RepairOutcomeBanner(outcome: outcome)
        }
        RepairActionCard(
          title: "Bounce FileProvider",
          summary:
            "Gracefully sends SIGTERM to fileproviderd so launchd respawns it with a fresh FSEvents stream.",
          buttonTitle: "Preview Bounce Plan...",
          disabled: viewModel.isPlanningRepair || viewModel.isExecutingRepair
        ) {
          viewModel.planRepair(action: .bounceFileProvider)
        }
        VStack(alignment: .leading, spacing: 8) {
          RepairActionCard(
            title: "Re-trigger Untracked Files",
            summary:
              "Moves untracked items in \(viewModel.selectedFolderPath) to staging, APFS "
              + "copy-on-write clones them back, and verifies upload pickup before cleanup.",
            buttonTitle: "Preview Re-trigger Plan...",
            disabled: viewModel.isPlanningRepair || viewModel.isExecutingRepair
          ) {
            viewModel.planRepair(
              action: .retriggerUntracked,
              targetPath: viewModel.selectedFolderPath
            )
          }
          Toggle("Keep staging folder after verification", isOn: keepStagingBinding)
            .font(.caption)
            .padding(.horizontal, 12)
        }
        RepairActionCard(
          title: "Restart Provider",
          summary:
            "Cleanly quits and relaunches the provider application "
            + "(\(viewModel.defaultProviderID)) and verifies a fresh process ID.",
          buttonTitle: "Preview Restart Plan...",
          disabled: viewModel.isPlanningRepair || viewModel.isExecutingRepair
        ) {
          viewModel.planRepair(action: .restartProvider, providerID: viewModel.defaultProviderID)
        }
      }
    }
  }
}

/// Confirmation sheet showing exact dry-run steps and affected paths before execution.
struct RepairConfirmationSheet: View {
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
            ForEach(plan.affectedPaths.prefix(25), id: \.self) { path in
              Text(verbatim: path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            }
          }
        }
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
  }
}

/// Reusable card for one Guided Repair action.
private struct RepairActionCard: View {
  let title: String
  let summary: String
  let buttonTitle: String
  let disabled: Bool
  let action: () -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: title)
          .font(.subheadline.weight(.semibold))
        Text(verbatim: summary)
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Button(buttonTitle, action: action)
        .buttonStyle(.bordered)
        .disabled(disabled)
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
  }
}

/// Displays the post-execution verification verdict for a completed repair run.
private struct RepairOutcomeBanner: View {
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
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.12)))
  }
}

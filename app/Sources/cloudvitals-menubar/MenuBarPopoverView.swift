// Menu-bar popover view built on MenubarKitViews' MenuStack and MenuSection primitives.
import CloudVitalsCore
import CloudVitalsLive
import Foundation
import MenubarKitCore
import MenubarKitViews
import SwiftUI

/// Menu-bar popover displaying diagnostic status, active problems, domains, and actions.
struct MenuBarPopoverView: View {
  let viewModel: CloudVitalsViewModel

  var body: some View {
    let split = viewModel.problemSplit
    return MenuStack {
      TitleRow(title: "CloudVitals", version: CloudVitalsLiveMarker.version)
      statusSection
      attentionSection(split)
      acknowledgedSection(split)
      domainsSection
      actionsGroup
      QuitGroup(title: "Quit CloudVitals")
    }
    .menuBarWindow()
    .onAppear {
      viewModel.refreshIfNeeded()
    }
  }

  private var statusSection: some View {
    MenuSection(header: "STATUS", isEmpty: false, whenEmpty: .hide) {
      StatusRow(label: "Last checked", value: viewModel.lastCheckedText)
      MenuItem(
        title: "Check",
        symbol: "arrow.clockwise",
        trailingText: viewModel.isRefreshing ? "Checking..." : nil,
        closes: false,
        enabled: !viewModel.isRefreshing,
        shortcut: "r"
      ) {
        viewModel.refreshDoctor()
      }
      if let refreshError = viewModel.refreshError {
        NoteLine(text: refreshError)
      }
      if let degraded = viewModel.report?.degradedProbes, !degraded.isEmpty {
        NoteLine(text: "Degraded probes (\(degraded.count)): \(degraded.joined(separator: ", "))")
      }
    }
  }

  private func attentionSection(_ split: ProblemSplit<DiagnosticFinding>) -> some View {
    MenuSection(
      header: "ATTENTION NEEDED",
      isEmpty: split.active.isEmpty,
      whenEmpty: .hide
    ) {
      CappedRows(split.active, id: \.id, light: \.severity.light) { finding in
        ProblemRow(
          light: finding.severity.light,
          name: finding.title,
          detail: finding.detail,
          control: .acknowledge { viewModel.acknowledge(finding) }
        )
      }
      AcknowledgeAllItem(offered: split.offersAcknowledgeAll, count: split.count) {
        viewModel.acknowledgeAll()
      }
    }
  }

  private func acknowledgedSection(_ split: ProblemSplit<DiagnosticFinding>) -> some View {
    AcknowledgedGroup(count: split.acknowledged.count) {
      ForEach(split.acknowledged, id: \.id) { finding in
        ProblemRow(
          light: finding.severity.light,
          name: finding.title,
          detail: finding.detail,
          control: .undo { viewModel.undoAcknowledgment(id: finding.id) }
        )
      }
    }
  }

  private var domainsSection: some View {
    MenuSection(
      header: "CLOUD STORAGE DOMAINS",
      isEmpty: viewModel.domains.isEmpty,
      whenEmpty: .message("No CloudStorage domains detected")
    ) {
      ForEach(viewModel.domains) { domain in
        DomainStatusRow(
          domain: domain,
          light: domainLight(for: domain),
          transferProgress: viewModel.transferProgress(for: domain.id)
        )
      }
    }
  }

  private var actionsGroup: some View {
    MenuGroup {
      MenuItem(
        title: "Open Diagnostics & Guided Repair...",
        symbol: "stethoscope",
        shortcut: "d"
      ) {
        viewModel.requestDiagnosticsWindow()
      }
      if viewModel.isManagedByLaunchAgent {
        StatusRow(label: "Start at Login", value: "Managed by LaunchAgent")
      } else {
        SwitchRow(
          name: "Start at Login",
          isOn: viewModel.startAtLogin,
          pending: viewModel.isUpdatingLoginItem,
          failure: viewModel.loginItemError
        ) {
          viewModel.toggleStartAtLogin()
        }
        if let loginItemError = viewModel.loginItemError {
          NoteLine(text: loginItemError)
        }
      }
    }
  }

  private func domainLight(for domain: DomainInfo) -> Light {
    let activeFindings = viewModel.problemSplit.active
    let domainProblems = activeFindings.filter {
      $0.severity != .ok && ($0.domainID == nil || $0.domainID == domain.id)
    }
    if let worst = Light.worst(domainProblems.map(\.severity.light)) {
      return worst
    }
    if domain.extensionPID == nil {
      return .off
    }
    if (viewModel.transferProgress(for: domain.id)?.activeJobCount ?? 0) > 0 {
      return .finding
    }
    return .good
  }
}

/// Renders one CloudStorage domain row plus a live transfer progress bar when syncing.
private struct DomainStatusRow: View {
  let domain: DomainInfo
  let light: Light
  let transferProgress: TransferProgress?

  private var isSyncing: Bool {
    (transferProgress?.activeJobCount ?? 0) > 0
  }

  private var statusText: String {
    if domain.extensionPID == nil {
      return "Offline"
    }
    if isSyncing {
      return "Syncing"
    }
    switch light {
    case .good: return "Up to date"
    case .attention: return "Needs attention"
    case .failed: return "Sync error"
    case .finding: return "Syncing"
    case .unknown, .off, .waiting: return "Checking..."
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HealthRow(
        light: light,
        name: domain.displayName,
        detail: statusText,
        detailAlignment: .trailing,
        help: domain.mountPath.isEmpty ? domain.id : domain.mountPath
      )
      if let progress = transferProgress, progress.activeJobCount > 0 {
        VStack(alignment: .leading, spacing: 2) {
          ProgressView(value: progress.fractionCompleted)
            .progressViewStyle(.linear)
            .controlSize(.small)
          Text(verbatim: progressSummary(progress))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(.leading, 26)
        .padding(.trailing, 10)
      }
    }
  }

  private func progressSummary(_ progress: TransferProgress) -> String {
    let completed = ByteCountFormatter.string(
      fromByteCount: progress.completedBytes,
      countStyle: .file
    )
    let total = ByteCountFormatter.string(fromByteCount: progress.totalBytes, countStyle: .file)
    return "\(completed) of \(total) (\(progress.activeJobCount) active job(s))"
  }
}

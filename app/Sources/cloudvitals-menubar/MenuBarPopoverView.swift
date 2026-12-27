// Menu-bar popover view built on MenubarKitViews' MenuStack and MenuSection primitives.
import AppKit
import CloudVitalsCore
import CloudVitalsLive
import MenubarKitCore
import MenubarKitViews
import SwiftUI

/// Menu-bar popover displaying diagnostic status, active problems, domains, and actions.
struct MenuBarPopoverView: View {
  let viewModel: CloudVitalsViewModel
  @Environment(\.openWindow) private var openWindow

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
          help: finding.cliCommand.map { "CLI: \($0)" },
          control: .acknowledge { viewModel.acknowledge(finding) },
          actions: rowActions(for: finding)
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
          transferProgress: viewModel.transferProgress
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
        openWindow(id: DiagnosticsWindowID.main)
        NSApp.activate(ignoringOtherApps: true)
      }
      MenuItem(
        title: "Copy CLI Doctor Command",
        symbol: "doc.on.doc",
        closes: false
      ) {
        viewModel.copyToPasteboard("cloudvitals doctor")
      }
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

  private func rowActions(for finding: DiagnosticFinding) -> [RowAction] {
    guard let command = finding.cliCommand else { return [] }
    let copyAction = RowAction(title: "Copy CLI", help: "Copy \(command) to clipboard") {
      viewModel.copyToPasteboard(command)
    }
    return [copyAction]
  }

  private func domainLight(for domain: DomainInfo) -> Light {
    let findings = viewModel.report?.findings ?? []
    let domainProblems = findings.filter {
      $0.severity != .ok && ($0.domainID == nil || $0.domainID == domain.id)
    }
    if let worst = Light.worst(domainProblems.map(\.severity.light)) {
      return worst
    }
    if (viewModel.transferProgress?.activeJobCount ?? 0) > 0 {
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

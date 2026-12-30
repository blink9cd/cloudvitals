// Menu-bar popover view built on MenubarKitViews' MenuStack and MenuSection primitives.
import CloudVitalsCore
import CloudVitalsLive
import Foundation
import MenubarKitCore
import MenubarKitViews
import SwiftUI

/// Menu-bar popover displaying attention items, status, installed providers, actions, and settings.
struct MenuBarPopoverView: View {
  let viewModel: CloudVitalsViewModel
  @State private var settingsOpen = false

  var body: some View {
    let split = viewModel.problemSplit
    return MenuStack {
      TitleRow(title: "CloudVitals", version: CloudVitalsLiveMarker.version)
      attentionSection(split)
      acknowledgedSection(split)
      statusSection
      providersSection
      actionsGroup
      settingsGroup
      QuitGroup(title: "Quit CloudVitals")
    }
    .menuBarWindow()
    .onAppear {
      viewModel.refreshIfNeeded()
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
          name: compactTrayTitle(for: finding),
          detail: compactTrayDetail(
            for: finding,
            canceledUploads: viewModel.report?.canceledUploads
          ),
          help: "\(finding.title)\n\(stripTrailingPeriod(finding.detail))",
          onOpen: { openFinding(finding) },
          compact: true,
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
          name: compactTrayTitle(for: finding),
          detail: compactTrayDetail(
            for: finding,
            canceledUploads: viewModel.report?.canceledUploads
          ),
          help: "\(finding.title)\n\(stripTrailingPeriod(finding.detail))",
          onOpen: { openFinding(finding) },
          compact: true,
          control: .undo { viewModel.undoAcknowledgment(id: finding.id) }
        )
      }
    }
  }

  private var statusSection: some View {
    MenuSection(header: "STATUS", isEmpty: false, whenEmpty: .hide) {
      StatusRow(label: "Overall", value: overallStatusText, warn: overallStatusWarns)
      StatusRow(
        label: "macOS fileproviderd",
        value: fileProviderStatusText,
        warn: fileProviderStatusWarns
      )
      StatusRow(label: "Providers", value: providersSummaryText)
      StatusRow(label: "Last checked", value: viewModel.lastCheckedText)
      if let refreshError = viewModel.refreshError {
        NoteLine(text: refreshError)
      }
      if let degraded = viewModel.report?.degradedProbes, !degraded.isEmpty {
        NoteLine(text: "Degraded probes (\(degraded.count)): \(degraded.joined(separator: ", "))")
      }
    }
  }

  private var providersSection: some View {
    MenuSection(
      header: "PROVIDERS",
      isEmpty: viewModel.installedProviders.isEmpty,
      whenEmpty: .message("No cloud storage providers detected")
    ) {
      ForEach(viewModel.installedProviders) { provider in
        InstalledProviderMenuRow(
          provider: provider,
          light: providerLight(for: provider),
          blockerCount: viewModel.activeSyncBlockerCount(for: provider),
          transferProgress: viewModel.transferProgress(for: provider.id),
          onOpenFolder: { folderPath in
            viewModel.openFolderMonitor(path: folderPath)
          }
        )
      }
    }
  }

  private var actionsGroup: some View {
    MenuGroup {
      MenuItem(
        title: "Open CloudVitals...",
        symbol: "stethoscope",
        shortcut: "o"
      ) {
        viewModel.openWindow(tab: .health)
      }
      MenuItem(
        title: "Check Now",
        symbol: "arrow.clockwise",
        trailingText: viewModel.isRefreshing ? "Checking..." : nil,
        closes: false,
        enabled: !viewModel.isRefreshing,
        shortcut: "r"
      ) {
        viewModel.refreshDoctor()
      }
    }
  }

  private var settingsGroup: some View {
    MenuGroup {
      MenuItem(
        title: "Settings",
        symbol: "gearshape",
        disclosure: settingsOpen,
        closes: false,
        shortcut: ","
      ) {
        settingsOpen.toggle()
      }
      if settingsOpen {
        SwitchRow(
          name: "Start at Login",
          isOn: viewModel.startAtLogin,
          pending: viewModel.isUpdatingLoginItem,
          failure: viewModel.loginItemError
        ) {
          viewModel.toggleStartAtLogin()
        }
        SwitchRow(
          name: "Menu-Bar Icon",
          isOn: viewModel.showMenuBarIcon,
          pending: false,
          failure: nil
        ) {
          viewModel.showMenuBarIcon.toggle()
        }
        MenuItem(
          title: "Open Full Settings...",
          symbol: "slider.horizontal.3"
        ) {
          viewModel.openWindow(tab: .settings)
        }
        if let loginItemError = viewModel.loginItemError {
          NoteLine(text: loginItemError)
        }
      }
    }
  }

  private var overallStatusText: String {
    guard viewModel.report != nil else {
      return viewModel.isRefreshing ? "Checking..." : "Unavailable"
    }
    let count = viewModel.problemSplit.count
    switch viewModel.light {
    case .good: return "Healthy"
    case .finding: return "Syncing"
    case .attention:
      return count > 0 ? "Needs attention (\(pluralize(count, "issue")))" : "Needs attention"
    case .failed:
      return count > 0 ? "Sync error (\(pluralize(count, "issue")))" : "Sync error"
    case .unknown, .off, .waiting: return "Checking..."
    }
  }

  private var overallStatusWarns: Bool {
    viewModel.light == .attention || viewModel.light == .failed
  }

  private var fileProviderStatusText: String {
    guard let report = viewModel.report else {
      return viewModel.isRefreshing ? "Checking..." : "Unavailable"
    }
    if !report.degradedProbes.isEmpty {
      return "Degraded (\(report.degradedProbes.count))"
    }
    let daemonIssues = viewModel.problemSplit.active.filter {
      $0.code == .staleFSEvents || $0.code == .highCPU || $0.code == .snapshotDrift
        || $0.code == .stuckRetry
    }
    if daemonIssues.isEmpty {
      return "Healthy"
    }
    return pluralize(daemonIssues.count, "issue")
  }

  private var fileProviderStatusWarns: Bool {
    guard let report = viewModel.report else { return false }
    if !report.degradedProbes.isEmpty { return true }
    return viewModel.problemSplit.active.contains {
      $0.code == .staleFSEvents || $0.code == .highCPU || $0.code == .snapshotDrift
        || $0.code == .stuckRetry
    }
  }

  private var providersSummaryText: String {
    let providers = viewModel.installedProviders
    guard !providers.isEmpty else {
      return viewModel.report == nil ? "Checking..." : "None"
    }
    let active = providers.filter { $0.state == .active }.count
    let offline = providers.filter { $0.state == .offline }.count
    let disabled = providers.filter { $0.state == .disabled }.count
    var parts = ["\(active) active"]
    if offline > 0 { parts.append("\(offline) offline") }
    if disabled > 0 { parts.append("\(disabled) disabled") }
    return parts.joined(separator: ", ")
  }

  private func providerLight(for provider: InstalledProviderStatus) -> Light {
    switch provider.state {
    case .notConfigured:
      return .off
    case .disabled:
      return .attention
    case .offline:
      return .attention
    case .active:
      let activeFindings = viewModel.problemSplit.active
      let matchingProblems = activeFindings.filter {
        $0.severity != .ok && ($0.domainID == provider.id || $0.code == .staleFSEvents)
      }
      if let worst = Light.worst(matchingProblems.map(\.severity.light)) {
        return worst
      }
      if (viewModel.transferProgress(for: provider.id)?.activeJobCount ?? 0) > 0 {
        return .finding
      }
      return .good
    }
  }
}

extension MenuBarPopoverView {
  private func compactTrayTitle(for finding: DiagnosticFinding) -> String {
    switch finding.code {
    case .stuckRetry: "Stuck retry entries"
    case .canceledUploads: "Canceled uploads"
    case .syncBlockers: "Sync-blocking filenames"
    case .snapshotDrift:
      finding.title == "In-flight snapshot sync" ? "In-flight sync" : "Snapshot drift"
    default: finding.title
    }
  }

  private func openFinding(_ finding: DiagnosticFinding) {
    if finding.code == .syncBlockers || finding.code == .untrackedFiles
      || finding.code == .uploadErrors
    {
      if let domainID = finding.domainID,
        let folderPath = viewModel.installedProviders.first(where: { $0.id == domainID })?
          .folderPath
      {
        viewModel.openFolderMonitor(path: folderPath)
      } else {
        viewModel.openWindow(tab: .folderMonitor)
      }
    } else {
      viewModel.openWindow(tab: .health)
    }
  }
}

/// Renders one installed provider row in the popover, clickable to open Folder Monitor when active.
private struct InstalledProviderMenuRow: View {
  let provider: InstalledProviderStatus
  let light: Light
  let blockerCount: Int
  let transferProgress: TransferProgress?
  let onOpenFolder: (String) -> Void
  @State private var isHovering = false
  @Environment(\.closeMenu) private var closeMenu

  private var isSyncing: Bool {
    (transferProgress?.activeJobCount ?? 0) > 0
  }

  private var statusText: String {
    switch provider.state {
    case .offline: return "Offline"
    case .notConfigured: return "Not configured"
    case .disabled: return "Disabled"
    case .active:
      switch light {
      case .failed: return "Sync error"
      case .attention:
        return blockerCount > 0
          ? "Needs attention (\(pluralize(blockerCount, "blocker")))"
          : "Needs attention"
      case .finding: return "Syncing"
      case .good: return isSyncing ? "Syncing" : "Up to date"
      case .unknown, .off, .waiting: return isSyncing ? "Syncing" : "Checking..."
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if provider.state == .active, let folderPath = provider.folderPath {
        Button {
          closeMenu()
          onOpenFolder(folderPath)
        } label: {
          HealthRow(
            light: light,
            name: provider.displayName,
            detail: statusText,
            detailAlignment: .trailing,
            help: folderPath
          )
          .padding(.vertical, 3)
          .contentShape(Rectangle())
          .background(
            RoundedRectangle(cornerRadius: 4)
              .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
          )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
      } else {
        HealthRow(
          light: light,
          name: provider.displayName,
          detail: statusText,
          detailAlignment: .trailing,
          help: provider.folderPath ?? provider.detail
        )
      }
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
    return "\(completed) of \(total) (\(pluralize(progress.activeJobCount, "active job")))"
  }
}

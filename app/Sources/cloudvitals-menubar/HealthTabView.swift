// Health tab displaying sectioned FileProvider probes, remediation actions, and log errors.
import AppKit
import CloudVitalsCore
import MenubarKitCore
import MenubarKitViews
import SwiftUI

/// Direct remediation action offered on a Health probe card with an active warning or error.
enum ProbeRemediationAction {
  case openGuidedRepair(RepairAction, providerID: String?)
  case openFileProvidersSettings
  case openFolderMonitor

  var buttonTitle: String {
    switch self {
    case .openGuidedRepair: "Open Guided Repair"
    case .openFileProvidersSettings: "Open File Providers Settings"
    case .openFolderMonitor: "Inspect in Folder Monitor"
    }
  }
}

/// Tab 1: Displays sectioned diagnostic probes with severity badges, actions, and log errors.
struct HealthTabView: View {
  private static let fileProvidersSettingsURLString =
    "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"

  let viewModel: CloudVitalsViewModel
  let onOpenGuidedRepair: (RepairAction, String?) -> Void
  let onOpenFolderMonitor: () -> Void

  var body: some View {
    let findings = viewModel.report?.findings ?? []
    let acknowledgedIDs = Set(viewModel.problemSplit.acknowledged.map(\.id))
    VStack(alignment: .leading, spacing: 14) {
      headerRow
      if let refreshError = viewModel.refreshError {
        Text(verbatim: refreshError)
          .font(.caption)
          .foregroundStyle(.red)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          if let degraded = viewModel.report?.degradedProbes, !degraded.isEmpty {
            degradedProbesBanner(degraded)
          }
          probeSection(
            title: "System & Process Health",
            symbolName: "cpu",
            probes: systemProbes(in: findings, acknowledgedIDs: acknowledgedIDs)
          )
          probeSection(
            title: "Sync & Storage Integrity",
            symbolName: "externaldrive.badge.icloud",
            probes: syncProbes(in: findings, acknowledgedIDs: acknowledgedIDs)
          )
          if let errors = viewModel.report?.recentFileProviderErrors, !errors.isEmpty {
            let grouped = FileProviderLogParser.parseAndGroup(errors)
            if !grouped.isEmpty {
              let totalCount = grouped.reduce(0) { $0 + $1.count }
              VStack(alignment: .leading, spacing: 10) {
                HealthSectionHeader(
                  title: "Recent System Log Errors",
                  symbolName: "exclamationmark.bubble",
                  summaryLabel: "\(grouped.count) unique, \(totalCount) total",
                  summaryTint: .orange
                )
                FileProviderLogSectionView(groupedEntries: grouped)
              }
            }
          }
        }
        .padding(.trailing, 14)
      }
    }
  }

  private var headerRow: some View {
    HStack {
      LightDot(light: viewModel.light)
      Text(verbatim: "FileProvider & Sync Health")
        .font(.headline)
      Spacer()
      Text(verbatim: "Last checked: \(viewModel.lastCheckedText)")
        .font(.caption)
        .foregroundStyle(.secondary)
      Button {
        viewModel.refreshDoctor()
      } label: {
        Label(viewModel.isRefreshing ? "Checking..." : "Refresh", systemImage: "arrow.clockwise")
      }
      .disabled(viewModel.isRefreshing)
    }
  }

  private func degradedProbesBanner(_ probes: [String]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
        Text(verbatim: "Incomplete Diagnostic Scan (\(probes.count) degraded probe(s))")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.orange)
      }
      Text(
        verbatim:
          "One or more system probes timed out or failed; OK cards below reflect only completed probes."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      ForEach(probes, id: \.self) { probe in
        Text(verbatim: "• \(probe)")
          .font(.caption.monospaced())
          .foregroundStyle(.primary)
          .textSelection(.enabled)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .stroke(Color.orange.opacity(0.45), lineWidth: 1)
    )
  }
}

extension HealthTabView {
  private func probeSection(
    title: String,
    symbolName: String,
    probes: [ProbeCardModel]
  ) -> some View {
    let summary = sectionSummary(probes: probes)

    return VStack(alignment: .leading, spacing: 10) {
      HealthSectionHeader(
        title: title,
        symbolName: symbolName,
        summaryLabel: summary.label,
        summaryTint: summary.tint
      )
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(probes.enumerated()), id: \.element.id) { index, probe in
          ProbeCardRow(
            probe: probe,
            onRemediate: handleRemediation,
            onAcknowledge: { finding in
              viewModel.acknowledge(finding)
            },
            onUndoAcknowledgment: { findingID in
              viewModel.undoAcknowledgment(id: findingID)
            }
          )
          if index < probes.count - 1 {
            Divider()
              .padding(.leading, 14)
          }
        }
      }
      .background(
        RoundedRectangle(cornerRadius: 10)
          .fill(Color.primary.opacity(0.045))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(Color.primary.opacity(0.10), lineWidth: 1)
      )
    }
  }

  private func sectionSummary(probes: [ProbeCardModel]) -> (label: String, tint: Color) {
    guard viewModel.report != nil else {
      return (viewModel.isRefreshing ? "Checking..." : "Unavailable", .secondary)
    }
    let activeIssues = probes.filter(\.isActiveIssue)
    if activeIssues.isEmpty {
      return ("\(probes.count) OK", .green)
    }
    let hasError = activeIssues.contains { $0.status.severity == .error }
    return ("\(activeIssues.count) Attention", hasError ? .red : .orange)
  }

  private func handleRemediation(_ action: ProbeRemediationAction) {
    switch action {
    case .openGuidedRepair(let repairAction, let providerID):
      onOpenGuidedRepair(repairAction, providerID)
    case .openFileProvidersSettings:
      if let url = URL(string: Self.fileProvidersSettingsURLString) {
        NSWorkspace.shared.open(url)
      }
    case .openFolderMonitor:
      onOpenFolderMonitor()
    }
  }

  private func systemProbes(
    in findings: [DiagnosticFinding],
    acknowledgedIDs: Set<String>
  ) -> [ProbeCardModel] {
    makeProbes(
      baseID: "probe-fsevents",
      title: "FSEvents & fileproviderd Liveness",
      matching: findings.filter { $0.code == .staleFSEvents },
      okDetail:
        "fseventsd and fileproviderd process ages are consistent; event delivery is intact.",
      acknowledgedIDs: acknowledgedIDs
    )
      + makeProbes(
        baseID: "probe-cpu",
        title: "FileProvider CPU & Memory Watchdog",
        matching: findings.filter { $0.code == .highCPU },
        okDetail: "fileproviderd and provider extensions are within normal CPU thresholds.",
        acknowledgedIDs: acknowledgedIDs
      )
      + makeProbes(
        baseID: "probe-extensions",
        title: "FileProvider Extension Registration",
        matching: findings.filter { $0.code == .disabledExtension },
        okDetail: "All detected third-party FileProvider extensions are enabled in PlugInKit.",
        acknowledgedIDs: acknowledgedIDs
      )
  }

  private func syncProbes(
    in findings: [DiagnosticFinding],
    acknowledgedIDs: Set<String>
  ) -> [ProbeCardModel] {
    makeProbes(
      baseID: "probe-snapshot",
      title: "FileProvider Snapshot Integrity",
      matching: findings.filter { $0.code == .snapshotDrift },
      okDetail: "No disk <-> FSSnapshot or FSSnapshot <-> FPSnapshot drift reported.",
      acknowledgedIDs: acknowledgedIDs
    )
      + makeProbes(
        baseID: "probe-retry",
        title: "FileProvider Retry Queue",
        matching: findings.filter { $0.code == .stuckRetry },
        okDetail: "No wedged retry entries (next:'never' or excludedFromSync) detected.",
        acknowledgedIDs: acknowledgedIDs
      )
      + makeProbes(
        baseID: "probe-provider",
        title: "Provider Sync Engine",
        matching: findings.filter {
          $0.code == .providerOffline || $0.code == .providerSyncActive
        },
        okDetail: "Provider extensions and sync engine are healthy with no stalled queues.",
        acknowledgedIDs: acknowledgedIDs
      )
  }

  private func makeProbes(
    baseID: String,
    title: String,
    matching: [DiagnosticFinding],
    okDetail: String,
    acknowledgedIDs: Set<String>
  ) -> [ProbeCardModel] {
    guard viewModel.report != nil else {
      let status: ProbeDisplayStatus = viewModel.isRefreshing ? .checking : .unavailable
      let detail =
        viewModel.isRefreshing
        ? "Running diagnostic probe..."
        : "Waiting for initial diagnostic scan."
      let pending = ProbeCardModel(
        id: baseID,
        title: title,
        status: status,
        explanation: detail,
        finding: nil,
        remediation: nil,
        isAcknowledged: false
      )
      return [pending]
    }
    guard !matching.isEmpty else {
      let healthy = ProbeCardModel(
        id: baseID,
        title: title,
        status: .severity(.ok),
        explanation: okDetail,
        finding: nil,
        remediation: nil,
        isAcknowledged: false
      )
      return [healthy]
    }
    return matching.map { finding in
      let isActionable = finding.severity == .warning || finding.severity == .error
      let rowTitle = matching.count > 1 ? finding.title : title
      return ProbeCardModel(
        id: "\(baseID)-\(finding.id)",
        title: rowTitle,
        status: .severity(finding.severity),
        explanation: finding.detail,
        finding: isActionable ? finding : nil,
        remediation: isActionable ? remediation(for: finding) : nil,
        isAcknowledged: acknowledgedIDs.contains(finding.id)
      )
    }
  }

  private func remediation(for finding: DiagnosticFinding) -> ProbeRemediationAction? {
    switch finding.code {
    case .staleFSEvents, .stuckRetry:
      return .openGuidedRepair(.bounceFileProvider, providerID: nil)
    case .highCPU:
      if finding.recommendedAction == .restartProvider
        || !finding.id.hasPrefix("high-cpu-fileproviderd-")
      {
        return .openGuidedRepair(
          .restartProvider,
          providerID: viewModel.inferredProviderID(for: finding)
        )
      }
      return .openGuidedRepair(.bounceFileProvider, providerID: nil)
    case .providerOffline, .providerSyncActive:
      return .openGuidedRepair(
        .restartProvider,
        providerID: viewModel.inferredProviderID(for: finding)
      )
    case .disabledExtension:
      return .openFileProvidersSettings
    case .snapshotDrift:
      return .openFolderMonitor
    case .untrackedFiles, .healthy:
      return nil
    }
  }
}

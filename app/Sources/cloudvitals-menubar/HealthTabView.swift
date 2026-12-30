// Health tab displaying sectioned FileProvider probes, remediation actions, and log errors.
import AppKit
import CloudVitalsCore
import MenubarKitCore
import MenubarKitViews
import SwiftUI

/// Tab 1: Displays sectioned diagnostic probes with severity badges, actions, and log errors.
struct HealthTabView: View {
  let viewModel: CloudVitalsViewModel
  let onOpenGuidedRepair: (RepairAction, String?) -> Void
  let onOpenFolderMonitor: () -> Void
  let onInspectFolder: (String) -> Void
  @State private var pendingTrashPaths: [String]?

  var body: some View {
    let acknowledgedFindings = viewModel.problemSplit.acknowledged
    let acknowledgedIDs = Set(acknowledgedFindings.map(\.id))
    let allFindings = viewModel.allFindings
    VStack(alignment: .leading, spacing: 14) {
      headerRow
      if let refreshError = viewModel.refreshError {
        Text(verbatim: refreshError)
          .font(.caption)
          .foregroundStyle(.red)
      }
      if let trashError = viewModel.trashError {
        Text(verbatim: trashError)
          .font(.caption)
          .foregroundStyle(.red)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          if let degraded = viewModel.report?.degradedProbes, !degraded.isEmpty {
            HealthDegradedProbesBanner(probes: degraded)
          }
          InstalledProvidersSectionView(
            providers: viewModel.installedProviders,
            isLoading: viewModel.report == nil && viewModel.isRefreshing,
            issueCounts: { viewModel.activeFolderIssueCounts(for: $0) },
            transferProgress: { viewModel.transferProgress(for: $0.id) },
            onInspectFolder: onInspectFolder,
            onOpenGuidedRepair: onOpenGuidedRepair,
            onOpenFileProvidersSettings: {
              handleRemediation(.openFileProvidersSettings)
            }
          )
          probeSection(
            title: "System & Process Health",
            symbolName: "cpu",
            probes: systemProbes(in: allFindings, acknowledgedIDs: acknowledgedIDs)
          )
          probeSection(
            title: "Sync & Storage Integrity",
            symbolName: "externaldrive.badge.icloud",
            probes: syncProbes(in: allFindings, acknowledgedIDs: acknowledgedIDs)
          )
          if !acknowledgedFindings.isEmpty {
            HealthAcknowledgedSection(
              findings: acknowledgedFindings,
              onUndo: { findingID in
                viewModel.undoAcknowledgment(id: findingID)
              }
            )
          }
          if let errors = viewModel.report?.recentFileProviderErrors {
            let grouped = FileProviderLogParser.parseAndGroup(errors)
            let totalCount = grouped.reduce(0) { $0 + $1.count }
            VStack(alignment: .leading, spacing: 10) {
              HealthSectionHeader(
                title: "Recent System Log Errors",
                symbolName: "exclamationmark.bubble",
                summaryLabel: grouped.isEmpty
                  ? "0 in \(viewModel.logWindow)"
                  : "\(grouped.count) unique, \(totalCount) total",
                summaryTint: grouped.isEmpty ? .green : .orange
              )
              FileProviderLogSectionView(groupedEntries: grouped, viewModel: viewModel)
            }
          }
        }
        .padding(.trailing, 14)
      }
    }
    .overlay {
      if viewModel.report == nil && viewModel.isRefreshing {
        HealthInitialLoadingOverlay()
      }
    }
    .confirmationDialog(
      "Move Canceled Uploads to Trash?",
      isPresented: Binding(
        get: { pendingTrashPaths != nil },
        set: { if !$0 { pendingTrashPaths = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Move to Trash", role: .destructive) {
        if let paths = pendingTrashPaths {
          pendingTrashPaths = nil
          recycleCanceledUploads(paths)
        }
      }
      Button("Cancel", role: .cancel) { pendingTrashPaths = nil }
    } message: {
      let count = pendingTrashPaths?.count ?? 0
      Text(
        verbatim:
          "Moves \(pluralize(count, "leftover file")) from DriveFS/canceled_uploads "
          + "to macOS Trash. Verify your copy is safely backed up first; you can "
          + "restore from Trash with Put Back if needed."
      )
    }
  }

  private var headerRow: some View {
    HStack {
      LightDot(light: viewModel.light)
      Text(verbatim: "macOS fileproviderd & Sync Health")
        .font(.headline)
      Spacer()
      Text(verbatim: "Last checked: \(viewModel.lastCheckedText)")
        .font(.caption)
        .foregroundStyle(.secondary)
      Button {
        viewModel.trashError = nil
        viewModel.refreshDoctor()
      } label: {
        Label(viewModel.isRefreshing ? "Checking..." : "Refresh", systemImage: "arrow.clockwise")
      }
      .disabled(viewModel.isRefreshing)
    }
    .padding(.trailing, 14)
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
      let acknowledgedCount = probes.filter {
        $0.status == .acknowledged || $0.isAcknowledged
      }.count
      if acknowledgedCount > 0 {
        let okCount = probes.count - acknowledgedCount
        let label =
          okCount > 0
          ? "\(okCount) OK, \(acknowledgedCount) Acknowledged"
          : "\(acknowledgedCount) Acknowledged"
        return (label, .secondary)
      }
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
      if let url = URL(string: ProbeRemediationAction.fileProvidersSettingsURLString) {
        NSWorkspace.shared.open(url)
      }
    case .openFolderMonitor(let targetPath):
      if let targetPath, !targetPath.isEmpty {
        onInspectFolder(targetPath)
      } else {
        onOpenFolderMonitor()
      }
    case .revealCanceledUploads(let targetPath):
      var isDirectory: ObjCBool = false
      let targetURL = URL(fileURLWithPath: targetPath)
      if FileManager.default.fileExists(atPath: targetPath, isDirectory: &isDirectory),
        isDirectory.boolValue
      {
        NSWorkspace.shared.open(targetURL)
      } else {
        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
      }
    case .openGoogleDrive:
      if let appURL = ProbeRemediationAction.googleDriveAppURL() {
        NSWorkspace.shared.openApplication(
          at: appURL,
          configuration: NSWorkspace.OpenConfiguration()
        )
      }
    case .trashCanceledUploads(let paths):
      pendingTrashPaths = paths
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
        okDetail: "No wedged retry entries detected.",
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
      + canceledUploadsProbes(in: findings, acknowledgedIDs: acknowledgedIDs)
      + syncBlockerProbes(in: findings, acknowledgedIDs: acknowledgedIDs)
      + untrackedProbes(in: findings, acknowledgedIDs: acknowledgedIDs)
  }

  private func untrackedProbes(
    in findings: [DiagnosticFinding],
    acknowledgedIDs: Set<String>
  ) -> [ProbeCardModel] {
    let untracked = findings.filter { $0.code == .untrackedFiles || $0.code == .uploadErrors }
    guard !untracked.isEmpty else { return [] }
    return makeProbes(
      baseID: "probe-untracked-files",
      title: "Untracked & Errored Files",
      matching: untracked,
      okDetail: "No untracked or errored files detected in scanned folders.",
      acknowledgedIDs: acknowledgedIDs
    )
  }

  private func canceledUploadsProbes(
    in findings: [DiagnosticFinding],
    acknowledgedIDs: Set<String>
  ) -> [ProbeCardModel] {
    let canceledFindings = findings.filter { $0.code == .canceledUploads }
    guard viewModel.report?.canceledUploads != nil || !canceledFindings.isEmpty else {
      return []
    }
    return makeProbes(
      baseID: "probe-canceled-uploads",
      title: "Google Drive Canceled Uploads",
      matching: canceledFindings,
      okDetail: "No leftover canceled uploads detected in DriveFS/canceled_uploads.",
      acknowledgedIDs: acknowledgedIDs
    )
  }

  private func syncBlockerProbes(
    in findings: [DiagnosticFinding],
    acknowledgedIDs: Set<String>
  ) -> [ProbeCardModel] {
    let blockerFindings = findings.filter { $0.code == .syncBlockers }
    guard !blockerFindings.isEmpty else { return [] }
    return makeProbes(
      baseID: "probe-sync-blockers",
      title: "Sync-Blocking Filenames",
      matching: blockerFindings,
      okDetail: "No sync-blocking filenames detected in scanned cloud folders.",
      acknowledgedIDs: acknowledgedIDs
    )
  }
}

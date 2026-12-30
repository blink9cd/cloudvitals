// Folder Monitor tab displaying per-folder upload status and disk-vs-cloud breakdown.
import AppKit
import CloudVitalsCore
import SwiftUI

/// Tab 2: Folder picker and per-subfolder upload, on-disk, cloud-only, and error breakdown.
struct FolderMonitorTabView: View {
  let viewModel: CloudVitalsViewModel
  let onOpenGuidedRepair: (RepairAction) -> Void

  private static let metricGridColumns = Array(
    repeating: GridItem(.flexible(), spacing: 10),
    count: 4
  )

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      FolderBreadcrumbBar(
        selectedPath: viewModel.selectedFolderPath,
        cloudStorageRoot: viewModel.cloudStorageRoot,
        installedProviders: viewModel.installedProviders,
        isInspecting: viewModel.isInspectingFolder,
        onSelectPreset: { path in
          viewModel.selectFolder(path: path)
        },
        onNavigatePath: { path in
          viewModel.inspectFolder(path: path)
        },
        onChooseCustomFolder: {
          pickFolder()
        },
        onScan: {
          viewModel.inspectFolder()
        },
        onCancelScan: {
          viewModel.cancelFolderScan()
        }
      )

      if let folderError = viewModel.folderError {
        Text(verbatim: folderError)
          .font(.caption)
          .foregroundStyle(.red)
      }
      if let report = viewModel.folderReport {
        folderSummaryContent(report)
      } else if viewModel.isInspectingFolder {
        scanningProgressView
      } else {
        ContentUnavailableView(
          "No Folder Scanned Yet",
          systemImage: "folder.badge.questionmark",
          description: Text(
            "Choose a cloud folder above and click Scan.\n"
              + "Large folders with tens of thousands of files can take a minute or more. "
              + "Scans keep running if you switch tabs."
          )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var friendlyFolderName: String {
    let normalizedSelected = URL(fileURLWithPath: viewModel.selectedFolderPath)
      .standardizedFileURL.path
    for provider in viewModel.installedProviders {
      guard let folderPath = provider.folderPath else { continue }
      if URL(fileURLWithPath: folderPath).standardizedFileURL.path == normalizedSelected {
        return provider.displayName
      }
    }
    let normalizedRoot = URL(fileURLWithPath: viewModel.cloudStorageRoot).standardizedFileURL.path
    if normalizedSelected == normalizedRoot {
      return "All CloudStorage"
    }
    let name = URL(fileURLWithPath: normalizedSelected).lastPathComponent
    return name.isEmpty ? "/" : name
  }

  private var scanningProgressView: some View {
    let startedAt = viewModel.folderScanStartedAt ?? Date()
    let progress = viewModel.folderScanProgress
    return VStack(spacing: 12) {
      ProgressView()
        .controlSize(.regular)
      Text(verbatim: "Scanning \(friendlyFolderName)...")
        .font(.headline)
      Text(verbatim: abbreviateHomePath(viewModel.selectedFolderPath))
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .textSelection(.enabled)
      if let progress {
        Text(
          verbatim:
            "\(pluralize(progress.filesScanned, "file")) · "
            + "\(pluralize(progress.foldersScanned, "folder")) · "
            + "\(formatFolderBytes(progress.bytesScanned)) scanned"
        )
        .font(.callout.weight(.medium).monospacedDigit())
        if !progress.currentFolder.isEmpty {
          Text(verbatim: "Scanning: \(progress.currentFolder)")
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 460)
        }
      }
      TimelineView(.periodic(from: startedAt, by: 1.0)) { context in
        Text(verbatim: "Elapsed: \(formatElapsedDuration(from: startedAt, to: context.date))")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      Text(
        verbatim:
          "Large folders can take a minute or more. You can switch tabs while this finishes."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
      .frame(maxWidth: 360)
      Button("Cancel Scan") {
        viewModel.cancelFolderScan()
      }
      .buttonStyle(.bordered)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func formatElapsedDuration(from start: Date, to now: Date) -> String {
    let totalSeconds = max(0, Int(now.timeIntervalSince(start)))
    let minutes = totalSeconds / 60
    let seconds = totalSeconds % 60
    return String(format: "%d:%02d", minutes, seconds)
  }

  @ViewBuilder
  private var lastScannedCaption: some View {
    if let scannedText = viewModel.currentFolderScannedText {
      HStack(spacing: 6) {
        Image(systemName: "clock")
          .font(.caption)
          .foregroundStyle(.secondary)
        Text(verbatim: "Last scanned: \(scannedText)")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
      }
    }
  }

  private var largestFilesLimitBinding: Binding<Int> {
    Binding(
      get: { viewModel.largestFilesLimit },
      set: { viewModel.largestFilesLimit = $0 }
    )
  }

  private var syncBlockersLimitBinding: Binding<Int> {
    Binding(
      get: { viewModel.syncBlockersLimit },
      set: { viewModel.syncBlockersLimit = $0 }
    )
  }

  private func folderSummaryContent(_ report: FolderSyncReport) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        lastScannedCaption
        metricTilesGrid(report)
        folderDetailSections(report)
      }
      .padding(.trailing, 14)
    }
  }
}

extension FolderMonitorTabView {
  @ViewBuilder
  private func folderDetailSections(_ report: FolderSyncReport) -> some View {
    FolderSubfoldersSection(
      rootPath: report.rootPath,
      subfolders: report.subfolders,
      isInspecting: viewModel.isInspectingFolder,
      onOpenSubfolder: { subfolderPath in
        viewModel.inspectFolder(path: subfolderPath)
      }
    )
    FolderLargestFilesSection(
      rootPath: report.rootPath,
      files: report.largestLocalFiles,
      allocatedBytes: report.allocatedBytes,
      uploadedCount: report.uploadedCount,
      canFreeUpSpace: viewModel.isPathInsideCloudStorage(report.rootPath),
      limit: largestFilesLimitBinding,
      onFreeUpSpace: {
        onOpenGuidedRepair(.evictUploaded)
      }
    )
    folderIssueSections(report)
  }

  @ViewBuilder
  private func folderIssueSections(_ report: FolderSyncReport) -> some View {
    FolderSyncBlockersSection(
      rootPath: report.rootPath,
      blockers: report.activeSyncBlockers,
      limit: syncBlockersLimitBinding
    )
    FolderSyncBlockersSection(
      rootPath: report.rootPath,
      blockers: report.compatibilityNotes,
      limit: syncBlockersLimitBinding,
      title: "Cross-Platform Compatibility",
      symbolName: "info.circle",
      badgeTint: .secondary,
      isCompatibilityOnly: true
    )
    FolderSamplePathsSection(
      rootPath: report.rootPath,
      title: "Untracked Files",
      symbolName: "questionmark.folder",
      tint: .orange,
      paths: report.sampleUntrackedPaths,
      totalCount: report.untrackedCount,
      remediationNote: untrackedNote(for: report.rootPath),
      actionTitle: untrackedActionTitle(for: report.rootPath),
      onAction: {
        onOpenGuidedRepair(
          viewModel.isPathInsideCloudStorage(report.rootPath)
            ? .retriggerUntracked
            : .bounceFileProvider
        )
      }
    )
    FolderSamplePathsSection(
      rootPath: report.rootPath,
      title: "Sample Errored Paths",
      symbolName: "exclamationmark.octagon",
      tint: .red,
      paths: report.sampleErrorPaths,
      totalCount: report.errorCount
    )
  }

  private func metricTilesGrid(_ report: FolderSyncReport) -> some View {
    LazyVGrid(columns: Self.metricGridColumns, spacing: 10) {
      MetricTile(
        label: "Total",
        value: "\(report.totalFiles)",
        subtitle: formatFolderBytes(report.totalBytes)
      )
      MetricTile(
        label: "On Disk",
        value: formatFolderBytes(report.allocatedBytes),
        subtitle: "Local bytes"
      )
      MetricTile(
        label: "Cloud-Only",
        value: formatFolderBytes(report.cloudOnlyBytes),
        subtitle: "Dataless"
      )
      MetricTile(label: "Uploaded", value: "\(report.uploadedCount)", subtitle: "Synced")
      MetricTile(label: "Uploading", value: "\(report.uploadingCount)", subtitle: "In flight")
      MetricTile(
        label: "Untracked",
        value: "\(report.untrackedCount)",
        subtitle: formatFolderBytes(report.untrackedBytes),
        valueTint: report.untrackedCount > 0 ? .orange : nil
      )
      MetricTile(
        label: "Errors",
        value: "\(report.errorCount)",
        subtitle: "Upload errors",
        valueTint: report.errorCount > 0 ? .red : nil
      )
      MetricTile(
        label: "Blockers",
        value: "\(report.activeSyncBlockers.count)",
        subtitle: "Filename lint",
        valueTint: report.activeSyncBlockers.count > 0 ? .orange : nil
      )
    }
  }

  private func untrackedNote(for path: String) -> String? {
    if FolderStatusAggregator.isICloudPath(path) {
      return "Automatic re-trigger is disabled for Apple-managed iCloud Drive folders to protect "
        + "macOS package bundles. Reveal files in Finder or use Bounce FileProvider if regular files stall."
    }
    return nil
  }

  private func untrackedActionTitle(for path: String) -> String? {
    if viewModel.isPathInsideCloudStorage(path) {
      return "Re-trigger in Guided Repair..."
    }
    if FolderStatusAggregator.isICloudPath(path) {
      return "Bounce FileProvider..."
    }
    return nil
  }

  private func pickFolder() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = URL(fileURLWithPath: viewModel.selectedFolderPath)
    if panel.runModal() == .OK, let url = panel.url {
      viewModel.selectFolder(path: url.standardizedFileURL.path)
    }
  }
}

/// Summary metric tile for Folder Monitor totals.
private struct MetricTile: View {
  let label: String
  let value: String
  let subtitle: String
  var valueTint: Color?

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: label)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(verbatim: value)
        .font(.title3.weight(.semibold).monospacedDigit())
        .foregroundStyle(valueTint ?? .primary)
      Text(verbatim: subtitle)
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(10)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
  }
}

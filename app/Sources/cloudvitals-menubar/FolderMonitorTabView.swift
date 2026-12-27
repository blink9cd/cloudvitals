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

  private var normalizedSelectedPath: String {
    URL(fileURLWithPath: viewModel.selectedFolderPath).standardizedFileURL.path
  }

  private var normalizedCloudStorageRoot: String {
    URL(fileURLWithPath: viewModel.cloudStorageRoot).standardizedFileURL.path
  }

  private var canNavigateUp: Bool {
    let current = normalizedSelectedPath
    return current != "/" && current != normalizedCloudStorageRoot
  }

  private var parentFolderPath: String {
    URL(fileURLWithPath: normalizedSelectedPath)
      .deletingLastPathComponent()
      .standardizedFileURL.path
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 10) {
        Button {
          viewModel.inspectFolder(path: parentFolderPath)
        } label: {
          Label("Up", systemImage: "chevron.left")
        }
        .disabled(viewModel.isInspectingFolder || !canNavigateUp)
        .help("Open parent folder")

        Image(systemName: "folder")
          .foregroundStyle(.secondary)
        Text(verbatim: viewModel.selectedFolderPath)
          .font(.callout.monospaced())
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button("Choose Folder...") {
          pickFolder()
        }
        .disabled(viewModel.isInspectingFolder)
        Button(viewModel.isInspectingFolder ? "Scanning..." : "Scan") {
          viewModel.inspectFolder()
        }
        .buttonStyle(.borderedProminent)
        .disabled(viewModel.isInspectingFolder)
      }
      .padding(10)
      .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))

      if let folderError = viewModel.folderError {
        Text(verbatim: folderError)
          .font(.caption)
          .foregroundStyle(.red)
      }
      if let report = viewModel.folderReport {
        folderSummaryContent(report)
      } else {
        ContentUnavailableView(
          "No Folder Scanned Yet",
          systemImage: "folder.badge.questionmark",
          description: Text("Select a folder under ~/Library/CloudStorage and click Scan.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func folderSummaryContent(_ report: FolderSyncReport) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        metricTilesGrid(report)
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
          onFreeUpSpace: {
            onOpenGuidedRepair(.evictUploaded)
          }
        )
        FolderSyncBlockersSection(
          rootPath: report.rootPath,
          blockers: report.syncBlockers
        )
        FolderSamplePathsSection(
          rootPath: report.rootPath,
          title: "Sample Untracked Paths",
          symbolName: "questionmark.folder",
          tint: .orange,
          paths: report.sampleUntrackedPaths
        )
        FolderSamplePathsSection(
          rootPath: report.rootPath,
          title: "Sample Errored Paths",
          symbolName: "exclamationmark.octagon",
          tint: .red,
          paths: report.sampleErrorPaths
        )
      }
      .padding(.trailing, 14)
    }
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
        subtitle: formatFolderBytes(report.untrackedBytes)
      )
      MetricTile(label: "Errors", value: "\(report.errorCount)", subtitle: "Upload errors")
      MetricTile(
        label: "Blockers",
        value: "\(report.syncBlockers.count)",
        subtitle: "Filename lint"
      )
    }
  }

  private func pickFolder() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = URL(fileURLWithPath: viewModel.selectedFolderPath)
    if panel.runModal() == .OK, let url = panel.url {
      viewModel.inspectFolder(path: url.standardizedFileURL.path)
    }
  }
}

/// Summary metric tile for Folder Monitor totals.
private struct MetricTile: View {
  let label: String
  let value: String
  let subtitle: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: label)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(verbatim: value)
        .font(.title3.weight(.semibold).monospacedDigit())
      Text(verbatim: subtitle)
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(10)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
  }
}

// Folder Monitor tab displaying per-folder upload status and disk-vs-cloud breakdown.
import AppKit
import CloudVitalsCore
import SwiftUI

/// Tab 2: Folder picker and per-subfolder upload, on-disk, cloud-only, and error breakdown.
struct FolderMonitorTabView: View {
  let viewModel: CloudVitalsViewModel

  private static let maxDisplayedBlockers = 50
  private static let metricGridColumns = Array(
    repeating: GridItem(.flexible(), spacing: 10),
    count: 4
  )

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 10) {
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
      VStack(alignment: .leading, spacing: 14) {
        LazyVGrid(columns: Self.metricGridColumns, spacing: 10) {
          MetricTile(
            label: "Total",
            value: "\(report.totalFiles)",
            subtitle: formatBytes(report.totalBytes)
          )
          MetricTile(
            label: "On Disk",
            value: formatBytes(report.allocatedBytes),
            subtitle: "Local bytes"
          )
          MetricTile(
            label: "Cloud-Only",
            value: formatBytes(report.cloudOnlyBytes),
            subtitle: "Dataless"
          )
          MetricTile(label: "Uploaded", value: "\(report.uploadedCount)", subtitle: "Synced")
          MetricTile(label: "Uploading", value: "\(report.uploadingCount)", subtitle: "In flight")
          MetricTile(
            label: "Untracked",
            value: "\(report.untrackedCount)",
            subtitle: formatBytes(report.untrackedBytes)
          )
          MetricTile(label: "Errors", value: "\(report.errorCount)", subtitle: "Upload errors")
          MetricTile(
            label: "Blockers",
            value: "\(report.syncBlockers.count)",
            subtitle: "Filename lint"
          )
        }
        Text(verbatim: "Subfolders (\(report.subfolders.count))")
          .font(.subheadline.weight(.semibold))
        ForEach(report.subfolders) { subfolder in
          subfolderRow(subfolder)
          Divider()
        }
        syncBlockersSection(report.syncBlockers)
        samplePathsSection(title: "Sample Untracked Paths", paths: report.sampleUntrackedPaths)
        samplePathsSection(title: "Sample Errored Paths", paths: report.sampleErrorPaths)
      }
    }
  }

  private func subfolderRow(_ subfolder: SubfolderSummary) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Text(verbatim: subfolder.name)
          .font(.callout.weight(.medium))
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(verbatim: formatBytes(subfolder.totalBytes))
          .font(.callout.weight(.medium).monospacedDigit())
      }
      HStack(spacing: 12) {
        Text(verbatim: "Up: \(subfolder.uploadedCount)")
          .foregroundStyle(.secondary)
        Text(verbatim: "Active: \(subfolder.uploadingCount)")
          .foregroundStyle(subfolder.uploadingCount > 0 ? .blue : .secondary)
        Text(verbatim: "Untracked: \(subfolder.untrackedCount)")
          .foregroundStyle(subfolder.untrackedCount > 0 ? .orange : .secondary)
        Text(verbatim: "Err: \(subfolder.errorCount)")
          .foregroundStyle(subfolder.errorCount > 0 ? .red : .secondary)
        Spacer()
        Text(verbatim: "Disk: \(formatBytes(subfolder.allocatedBytes))")
          .foregroundStyle(.secondary)
        Text(verbatim: "Cloud: \(formatBytes(subfolder.cloudOnlyBytes))")
          .foregroundStyle(.secondary)
      }
      .font(.caption.monospacedDigit())
    }
    .padding(.vertical, 4)
  }

  @ViewBuilder
  private func syncBlockersSection(_ blockers: [SyncBlocker]) -> some View {
    if !blockers.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: "Sync-Blocking Filenames (\(blockers.count))")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.orange)
        ForEach(blockers.prefix(Self.maxDisplayedBlockers)) { blocker in
          Text(verbatim: "[\(blocker.kind.rawValue)] \(blocker.relativePath): \(blocker.detail)")
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
        if blockers.count > Self.maxDisplayedBlockers {
          Text(
            verbatim:
              "Showing first \(Self.maxDisplayedBlockers) of \(blockers.count) items"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.top, 2)
        }
      }
    }
  }

  @ViewBuilder
  private func samplePathsSection(title: String, paths: [String]) -> some View {
    if !paths.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: title)
          .font(.subheadline.weight(.semibold))
        ForEach(paths, id: \.self) { path in
          Text(verbatim: path)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
      }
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

  private func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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

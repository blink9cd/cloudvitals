// Grouped section views for Folder Monitor: subfolders, largest local files, blockers, and paths.
import CloudVitalsCore
import SwiftUI

/// Grouped card displaying per-subfolder sync breakdown with click-to-drill-down and Finder reveal.
struct FolderSubfoldersSection: View {
  let rootPath: String
  let subfolders: [SubfolderSummary]
  let isInspecting: Bool
  let onOpenSubfolder: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HealthSectionHeader(
        title: "Subfolders",
        symbolName: "folder",
        summaryLabel: "\(subfolders.count)",
        summaryTint: .secondary
      )
      FolderGroupedCard {
        ForEach(Array(subfolders.enumerated()), id: \.element.id) { index, subfolder in
          subfolderRow(subfolder)
          if index < subfolders.count - 1 {
            Divider()
              .padding(.leading, 14)
          }
        }
      }
    }
  }

  private func subfolderRow(_ subfolder: SubfolderSummary) -> some View {
    let canDrillDown = subfolder.name != "." && subfolder.name != "(root)"
    let targetPath =
      canDrillDown
      ? URL(fileURLWithPath: rootPath).appendingPathComponent(subfolder.name).standardizedFileURL
        .path
      : rootPath

    return HStack(alignment: .center, spacing: 10) {
      if canDrillDown {
        Button {
          onOpenSubfolder(targetPath)
        } label: {
          subfolderRowDetails(subfolder, showChevron: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isInspecting)
        .help("Open \(subfolder.name)")
      } else {
        subfolderRowDetails(subfolder, showChevron: false)
      }

      RevealInFinderIconButton(
        rootPath: rootPath,
        relativePath: canDrillDown ? subfolder.name : nil
      )
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  private func subfolderRowDetails(
    _ subfolder: SubfolderSummary,
    showChevron: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Text(verbatim: subfolder.name)
          .font(.callout.weight(.medium))
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(verbatim: formatFolderBytes(subfolder.totalBytes))
          .font(.callout.weight(.medium).monospacedDigit())
        if showChevron {
          Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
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
        Text(verbatim: "Disk: \(formatFolderBytes(subfolder.allocatedBytes))")
          .foregroundStyle(.secondary)
        Text(verbatim: "Cloud: \(formatFolderBytes(subfolder.cloudOnlyBytes))")
          .foregroundStyle(.secondary)
      }
      .font(.caption.monospacedDigit())
    }
  }
}

/// Grouped card displaying the largest local files on disk with a Free Up Space shortcut.
struct FolderLargestFilesSection: View {
  let rootPath: String
  let files: [LocalFileEntry]
  let allocatedBytes: Int64
  let uploadedCount: Int
  let onFreeUpSpace: () -> Void

  var body: some View {
    if !files.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        headerRow
        FolderGroupedCard {
          ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
            localFileRow(file)
            if index < files.count - 1 {
              Divider()
                .padding(.leading, 14)
            }
          }
        }
      }
    }
  }

  private var headerRow: some View {
    HStack(spacing: 6) {
      Image(systemName: "internaldrive")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
      Text(verbatim: "Largest Files On Disk")
        .font(.subheadline.weight(.semibold))
      Spacer()
      FolderPillBadge(label: "\(formatFolderBytes(allocatedBytes)) local", tint: .teal)
      if allocatedBytes > 0 && uploadedCount > 0 {
        Button("Free Up Space...") {
          onFreeUpSpace()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
    }
  }

  private func localFileRow(_ file: LocalFileEntry) -> some View {
    let status = statusBadge(for: file)
    let parent = parentFolderPath(for: file.relativePath)

    return HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(verbatim: fileNameComponent(for: file.relativePath))
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .truncationMode(.middle)
          FolderPillBadge(label: status.label, tint: status.tint)
        }
        if let parent {
          Text(verbatim: parent)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      Text(verbatim: formatFolderBytes(file.allocatedBytes))
        .font(.callout.weight(.medium).monospacedDigit())
      RevealInFinderIconButton(rootPath: rootPath, relativePath: file.relativePath)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  private func statusBadge(for file: LocalFileEntry) -> (label: String, tint: Color) {
    if file.isUploaded && !file.isUploading && !file.hasUploadError {
      return ("Uploaded", .green)
    }
    if file.isUploading {
      return ("Uploading", .blue)
    }
    if file.hasUploadError {
      return ("Error", .red)
    }
    return ("Untracked", .orange)
  }
}

/// Grouped card displaying actionable sync-blocking filenames with remediation guidance.
struct FolderSyncBlockersSection: View {
  private static let maxDisplayedBlockers = 50
  private static let googleShortcutExtensions: Set<String> = [
    "gdoc", "gsheet", "gslides", "gdraw",
  ]

  let rootPath: String
  let blockers: [SyncBlocker]

  var body: some View {
    if !blockers.isEmpty {
      let displayed = Array(blockers.prefix(Self.maxDisplayedBlockers))
      VStack(alignment: .leading, spacing: 10) {
        HealthSectionHeader(
          title: "Sync-Blocking Filenames",
          symbolName: "exclamationmark.triangle",
          summaryLabel: "\(blockers.count)",
          summaryTint: .orange
        )
        FolderGroupedCard {
          ForEach(Array(displayed.enumerated()), id: \.element.id) { index, blocker in
            blockerRow(blocker)
            if index < displayed.count - 1 {
              Divider()
                .padding(.leading, 14)
            }
          }
        }
        if blockers.count > Self.maxDisplayedBlockers {
          Text(
            verbatim:
              "Showing first \(Self.maxDisplayedBlockers) of \(blockers.count) items"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
      }
    }
  }

  private func blockerRow(_ blocker: SyncBlocker) -> some View {
    let badge = categoryBadge(for: blocker.kind)
    let name = fileNameComponent(for: blocker.relativePath)
    let parent = parentFolderPath(for: blocker.relativePath)

    return VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .center, spacing: 8) {
        FolderPillBadge(label: badge.label, tint: badge.tint)
        Text(verbatim: name)
          .font(.callout.weight(.semibold))
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
        Spacer()
        Button {
          revealInFinder(rootPath: rootPath, relativePath: blocker.relativePath)
        } label: {
          Label("Reveal in Finder", systemImage: "folder.badge.magnifyingglass")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
      if let parent {
        Text(verbatim: parent)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
      }
      Text(verbatim: guidanceText(for: blocker, fileName: name))
        .font(.caption)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  private func categoryBadge(for kind: SyncBlockerKind) -> (label: String, tint: Color) {
    switch kind {
    case .illegalCharacter: ("Illegal Character", .orange)
    case .trailingWhitespaceOrDot: ("Trailing Space/Dot", .orange)
    case .pathTooLong: ("Path Too Long", .red)
    case .appleDoubleMetadata: ("AppleDouble", .secondary)
    }
  }

  private func guidanceText(for blocker: SyncBlocker, fileName: String) -> String {
    switch blocker.kind {
    case .illegalCharacter:
      let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
      if Self.googleShortcutExtensions.contains(ext) {
        return "\(blocker.detail) Rename to remove the disallowed character "
          + "(or rename in Google Drive web for .gdoc/.gdraw shortcuts)."
      }
      return "\(blocker.detail) Rename the file in Finder to remove the disallowed character."
    case .trailingWhitespaceOrDot:
      return "\(blocker.detail) Rename in Finder to remove the trailing space or dot."
    case .pathTooLong:
      return "\(blocker.detail) Shorten the filename or move it into a shallower folder."
    case .appleDoubleMetadata:
      return "\(blocker.detail) Safe to delete this hidden macOS metadata file."
    }
  }
}

/// Grouped card displaying sample untracked or errored relative paths with Finder reveal.
struct FolderSamplePathsSection: View {
  let rootPath: String
  let title: String
  let symbolName: String
  let tint: Color
  let paths: [String]

  var body: some View {
    if !paths.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        HealthSectionHeader(
          title: title,
          symbolName: symbolName,
          summaryLabel: "\(paths.count)",
          summaryTint: tint
        )
        FolderGroupedCard {
          ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
            HStack(spacing: 8) {
              Text(verbatim: path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
              RevealInFinderIconButton(rootPath: rootPath, relativePath: path)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            if index < paths.count - 1 {
              Divider()
                .padding(.leading, 14)
            }
          }
        }
      }
    }
  }
}

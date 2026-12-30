// Shared visual primitives and Finder/path helpers for Folder Monitor sections.
import AppKit
import SwiftUI

/// Unified macOS Settings-style bordered container for Folder Monitor sections.
struct FolderGroupedCard<Content: View>: View {
  let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      content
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

/// Compact tinted capsule pill used for status and blocker categories.
struct FolderPillBadge: View {
  let label: String
  let tint: Color

  var body: some View {
    Text(verbatim: label)
      .font(.caption.weight(.semibold))
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
      .background(Capsule().fill(tint.opacity(0.18)))
      .foregroundStyle(tint)
  }
}

/// Compact borderless icon button that reveals a file or folder in Finder.
struct RevealInFinderIconButton: View {
  let rootPath: String
  let relativePath: String?

  var body: some View {
    Button {
      revealInFinder(rootPath: rootPath, relativePath: relativePath)
    } label: {
      Image(systemName: "folder.badge.magnifyingglass")
        .foregroundStyle(.secondary)
    }
    .buttonStyle(.borderless)
    .help("Reveal in Finder")
  }
}

/// Formats a byte count using macOS Finder-style decimal units.
func formatFolderBytes(_ bytes: Int64) -> String {
  ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// Extracts the final path component from a relative path.
func fileNameComponent(for relativePath: String) -> String {
  let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
  guard let lastSlash = trimmed.lastIndex(of: "/") else { return trimmed }
  return String(trimmed[trimmed.index(after: lastSlash)...])
}

/// Extracts the relative parent folder path, returning `nil` for root-level items.
func parentFolderPath(for relativePath: String) -> String? {
  let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
  guard let lastSlash = trimmed.lastIndex(of: "/") else { return nil }
  let parent = String(trimmed[..<lastSlash])
  return (parent.isEmpty || parent == ".") ? nil : parent
}

/// Abbreviates the current user's home directory prefix to `~` for display.
func abbreviateHomePath(_ path: String) -> String {
  (path as NSString).abbreviatingWithTildeInPath
}

/// Reveals `relativePath` beneath `rootPath` (or `rootPath` itself) in Finder.
func revealInFinder(rootPath: String, relativePath: String?) {
  let baseURL = URL(fileURLWithPath: rootPath).standardizedFileURL
  let targetURL: URL
  if let relativePath, !relativePath.isEmpty, relativePath != "." {
    let candidate = baseURL.appendingPathComponent(relativePath).standardizedFileURL
    let basePath = baseURL.path
    let basePrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
    guard candidate.path.hasPrefix(basePrefix) else { return }
    targetURL = candidate
  } else {
    targetURL = baseURL
  }
  NSWorkspace.shared.activateFileViewerSelecting([targetURL])
}

/// Grouped card displaying sample untracked or errored relative paths with optional repair action.
struct FolderSamplePathsSection: View {
  let rootPath: String
  let title: String
  let symbolName: String
  let tint: Color
  let paths: [String]
  let totalCount: Int
  var remediationNote: String?
  var actionTitle: String?
  var onAction: (() -> Void)?

  var body: some View {
    if !paths.isEmpty {
      let displayedTotal = max(totalCount, paths.count)
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 6) {
          Image(systemName: symbolName)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
          Text(verbatim: title)
            .font(.subheadline.weight(.semibold))
          Spacer()
          FolderPillBadge(label: "\(displayedTotal)", tint: tint)
          if let actionTitle, let onAction {
            Button(actionTitle, action: onAction)
              .buttonStyle(.bordered)
              .controlSize(.small)
          }
        }
        if let remediationNote {
          Text(verbatim: remediationNote)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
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
        if displayedTotal > paths.count {
          Text(verbatim: "Showing first \(paths.count) of \(displayedTotal) items")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }
}

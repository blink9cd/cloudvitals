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

/// Reveals `relativePath` beneath `rootPath` (or `rootPath` itself) in Finder.
func revealInFinder(rootPath: String, relativePath: String?) {
  let baseURL = URL(fileURLWithPath: rootPath)
  let targetURL: URL
  if let relativePath, !relativePath.isEmpty, relativePath != "." {
    targetURL = baseURL.appendingPathComponent(relativePath)
  } else {
    targetURL = baseURL
  }
  NSWorkspace.shared.activateFileViewerSelecting([targetURL])
}

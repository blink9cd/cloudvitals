import Foundation

/// Category of filename or path issue that can block cloud storage synchronization.
public enum SyncBlockerKind: String, Sendable, Equatable, Codable, CaseIterable {
  /// Filename or path contains a character rejected by common cloud providers.
  case illegalCharacter
  /// Path component ends with a trailing space or trailing dot.
  case trailingWhitespaceOrDot
  /// Relative path exceeds the maximum UTF-16 length or a component exceeds 255 UTF-8 bytes.
  case pathTooLong
  /// Stray macOS AppleDouble (`._*`) resource-fork metadata file.
  case appleDoubleMetadata
}

/// Single filename or path sync blocker detected by `FilenameLint`.
public struct SyncBlocker: Sendable, Equatable, Codable, Identifiable {
  /// Stable identifier combining `kind` and `relativePath`.
  public var id: String { "\(kind.rawValue):\(relativePath)" }
  /// Path relative to the scanned root directory.
  public let relativePath: String
  /// Classification of the sync blocker.
  public let kind: SyncBlockerKind
  /// Human-readable explanation of why the path can block synchronization.
  public let detail: String

  /// Creates a sync blocker record.
  public init(relativePath: String, kind: SyncBlockerKind, detail: String) {
    self.relativePath = relativePath
    self.kind = kind
    self.detail = detail
  }
}

/// Pure scanner detecting filenames and paths that break cross-platform cloud sync providers.
public enum FilenameLint {
  /// Default maximum relative path length (matches OneDrive and SharePoint limits).
  public static let defaultMaxPathLength: Int = 400
  /// Maximum UTF-8 byte length for any single path component on APFS/HFS+ and cloud APIs.
  public static let maxComponentUTF8Bytes: Int = 255

  private static let illegalCharacters: Set<Character> = [
    "<", ">", ":", "\"", "|", "?", "*", "\\",
  ]

  /// Scans filesystem entries (files and directories) and returns deduplicated sync blockers.
  public static func scan(
    entries: [FileSyncMetadata],
    maxPathLength: Int = defaultMaxPathLength
  ) -> [SyncBlocker] {
    var blockers: [SyncBlocker] = []
    var seenIDs: Set<String> = []
    for entry in entries {
      let entryBlockers = inspect(relativePath: entry.relativePath, maxPathLength: maxPathLength)
      for blocker in entryBlockers where seenIDs.insert(blocker.id).inserted {
        blockers.append(blocker)
      }
    }
    return blockers
  }

  private static func inspect(relativePath: String, maxPathLength: Int) -> [SyncBlocker] {
    let components = relativePath.split(separator: "/").map(String.init).filter { $0 != "." }
    var results: [SyncBlocker] = []

    var prefixComponents: [String] = []
    for component in components {
      prefixComponents.append(component)
      let componentPath = prefixComponents.joined(separator: "/")

      let foundIllegal = Set(component.filter { illegalCharacters.contains($0) }).sorted()
      if !foundIllegal.isEmpty {
        let joined = foundIllegal.map(String.init).joined(separator: " ")
        results.append(
          SyncBlocker(
            relativePath: componentPath,
            kind: .illegalCharacter,
            detail: "Contains illegal character(s): \(joined)."
          )
        )
      }

      if hasTrailingSpaceOrDot(component) {
        results.append(
          SyncBlocker(
            relativePath: componentPath,
            kind: .trailingWhitespaceOrDot,
            detail: "Component '\(component)' ends with a trailing space or dot."
          )
        )
      }
    }

    if let lengthDetail = lengthViolationDetail(
      relativePath: relativePath,
      components: components,
      maxPathLength: maxPathLength
    ) {
      results.append(
        SyncBlocker(
          relativePath: relativePath,
          kind: .pathTooLong,
          detail: lengthDetail
        )
      )
    }

    if let last = components.last, last.hasPrefix("._") {
      results.append(
        SyncBlocker(
          relativePath: relativePath,
          kind: .appleDoubleMetadata,
          detail: "Stray AppleDouble metadata file '\(last)'."
        )
      )
    }

    return results
  }

  private static func hasTrailingSpaceOrDot(_ component: String) -> Bool {
    guard component != ".." else { return false }
    return component.hasSuffix(" ") || component.hasSuffix(".")
  }

  private static func lengthViolationDetail(
    relativePath: String,
    components: [String],
    maxPathLength: Int
  ) -> String? {
    var reasons: [String] = []
    let utf16Length = relativePath.utf16.count
    if utf16Length > maxPathLength {
      reasons.append(
        "Relative path UTF-16 length \(utf16Length) exceeds limit of \(maxPathLength)"
      )
    }
    if let oversized = components.first(where: { $0.utf8.count > maxComponentUTF8Bytes }) {
      reasons.append(
        "Path component UTF-8 length \(oversized.utf8.count) exceeds limit of \(maxComponentUTF8Bytes) bytes"
      )
    }
    guard !reasons.isEmpty else { return nil }
    return reasons.joined(separator: "; ") + "."
  }
}

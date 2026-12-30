import Foundation

/// Provider-specific filename lint strictness profile.
public enum LintProfile: String, Sendable, Equatable, Codable, CaseIterable {
  /// Strict cross-platform rules (OneDrive, SharePoint, generic cloud mounts).
  case strictCrossPlatform
  /// macOS-native cloud providers (iCloud Drive, Google Drive on Mac) separating Windows-only chars.
  case macOSCloud
}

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
  /// Stable identifier combining `kind`, compatibility flag, and `relativePath`.
  public var id: String {
    "\(kind.rawValue):\(isCrossPlatformOnly ? "compat:" : "")\(relativePath)"
  }
  /// Path relative to the scanned root directory.
  public let relativePath: String
  /// Classification of the sync blocker.
  public let kind: SyncBlockerKind
  /// Human-readable explanation of why the path can block synchronization.
  public let detail: String
  /// Whether this finding is informational cross-platform compatibility only (not a macOS blocker).
  public let isCrossPlatformOnly: Bool

  /// Creates a sync blocker record.
  public init(
    relativePath: String,
    kind: SyncBlockerKind,
    detail: String,
    isCrossPlatformOnly: Bool = false
  ) {
    self.relativePath = relativePath
    self.kind = kind
    self.detail = detail
    self.isCrossPlatformOnly = isCrossPlatformOnly
  }
}

/// Pure scanner detecting filenames and paths that break cloud sync providers.
public enum FilenameLint {
  /// Default maximum relative path length (matches OneDrive and SharePoint limits).
  public static let defaultMaxPathLength: Int = 400
  /// Maximum UTF-8 byte length for any single path component on APFS/HFS+ and cloud APIs.
  public static let maxComponentUTF8Bytes: Int = 255

  private static let strictIllegalCharacters: Set<Character> = [
    "<", ">", ":", "\"", "|", "?", "*", "\\",
  ]
  private static let windowsOnlyCharacters: Set<Character> = [
    "<", ">", "\"", "|", "?", "*", "\\",
  ]

  /// Infers the appropriate lint profile from the scanned root folder path.
  public static func profile(forRootPath path: String) -> LintProfile {
    let lower = path.lowercased()
    if lower.contains("/library/mobile documents") || lower.contains("googledrive") {
      return .macOSCloud
    }
    return .strictCrossPlatform
  }

  /// Scans filesystem entries (files and directories) and returns deduplicated sync blockers.
  public static func scan(
    entries: [FileSyncMetadata],
    maxPathLength: Int = defaultMaxPathLength,
    profile: LintProfile = .strictCrossPlatform
  ) -> [SyncBlocker] {
    var blockers: [SyncBlocker] = []
    var seenIDs: Set<String> = []
    for entry in entries {
      let entryBlockers = inspect(
        relativePath: entry.relativePath,
        maxPathLength: maxPathLength,
        profile: profile
      )
      for blocker in entryBlockers where seenIDs.insert(blocker.id).inserted {
        blockers.append(blocker)
      }
    }
    return blockers
  }

  private static func inspect(
    relativePath: String,
    maxPathLength: Int,
    profile: LintProfile
  ) -> [SyncBlocker] {
    let components = relativePath.split(separator: "/").map(String.init).filter { $0 != "." }
    var results: [SyncBlocker] = []

    var prefixComponents: [String] = []
    for component in components {
      prefixComponents.append(component)
      let componentPath = prefixComponents.joined(separator: "/")
      results.append(contentsOf: inspectComponent(component, at: componentPath, profile: profile))
    }

    if let lengthDetail = lengthViolationDetail(
      relativePath: relativePath,
      components: components,
      maxPathLength: maxPathLength
    ) {
      results.append(
        SyncBlocker(relativePath: relativePath, kind: .pathTooLong, detail: lengthDetail)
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

  private static func inspectComponent(
    _ component: String,
    at componentPath: String,
    profile: LintProfile
  ) -> [SyncBlocker] {
    var results: [SyncBlocker] = []
    switch profile {
    case .strictCrossPlatform:
      let foundIllegal = Set(component.filter { strictIllegalCharacters.contains($0) }).sorted()
      if !foundIllegal.isEmpty {
        results.append(
          illegalCharacterBlocker(chars: foundIllegal, at: componentPath, compat: false)
        )
      }
    case .macOSCloud:
      if component.contains(":") {
        results.append(illegalCharacterBlocker(chars: [":"], at: componentPath, compat: false))
      }
      let winOnly = Set(component.filter { windowsOnlyCharacters.contains($0) }).sorted()
      if !winOnly.isEmpty {
        results.append(illegalCharacterBlocker(chars: winOnly, at: componentPath, compat: true))
      }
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
    return results
  }

  private static func illegalCharacterBlocker(
    chars: [Character],
    at componentPath: String,
    compat: Bool
  ) -> SyncBlocker {
    let joined = chars.map(String.init).joined(separator: " ")
    let word = chars.count == 1 ? "character" : "characters"
    let detail =
      compat
      ? "Contains Windows-incompatible \(word): \(joined) (syncs on macOS, but blocks Windows/OneDrive)."
      : "Contains illegal \(word): \(joined)."
    return SyncBlocker(
      relativePath: componentPath,
      kind: .illegalCharacter,
      detail: detail,
      isCrossPlatformOnly: compat
    )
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

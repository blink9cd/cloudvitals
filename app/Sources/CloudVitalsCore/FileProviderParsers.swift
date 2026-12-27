import Foundation

/// Pure parsers for `fileproviderctl` (`check`, `evaluate`), `pluginkit`, and unified log outputs.
public enum FileProviderParsers {
  /// Parses `fileproviderctl check -P -v` stdout into a structured snapshot check result.
  public static func parseCheckOutput(_ output: String) -> SnapshotCheckResult {
    var diskFailed = 0
    var diskTotal = 0
    var fsFailed = 0
    var fsTotal = 0
    var onDiskNotInFS: [String] = []
    var untrackedShouldBe: [String] = []
    var sawSucceeded = false

    for rawLine in output.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if let counts = parseFailedCounts(line) {
        if line.contains("disk <-> FSSnapshot") {
          diskFailed = counts.failed
          diskTotal = counts.total
        } else if line.contains("FSSnapshot <-> FPSnapshot") {
          fsFailed = counts.failed
          fsTotal = counts.total
        }
      } else if let total = parseSucceededCount(line) {
        sawSucceeded = true
        if line.contains("FSSnapshot <-> FPSnapshot") {
          fsTotal = total
        } else {
          diskTotal = total
        }
      } else if let path = extractInvariantPath(line, marker: "is_on_disk_but_not_in_FS_Snapshot") {
        onDiskNotInFS.append(path)
      } else if let path = extractInvariantPath(line, marker: "is_untracked_but_should_be") {
        untrackedShouldBe.append(path)
      }
    }

    let succeeded =
      sawSucceeded && diskFailed == 0 && fsFailed == 0 && onDiskNotInFS.isEmpty
      && untrackedShouldBe.isEmpty

    return SnapshotCheckResult(
      diskToFSSnapshotFailedCount: diskFailed,
      diskToFSSnapshotTotalCount: diskTotal,
      fsToFPSnapshotFailedCount: fsFailed,
      fsToFPSnapshotTotalCount: fsTotal,
      onDiskNotInFSSnapshotPaths: onDiskNotInFS,
      untrackedShouldBePaths: untrackedShouldBe,
      succeeded: succeeded
    )
  }

  /// Parses `fileproviderctl evaluate` stdout into an `EvaluatedItem`, or `nil` when required fields are absent.
  public static func parseEvaluateOutput(_ output: String) -> EvaluatedItem? {
    var itemIdentifier: String?
    var isUploaded: Bool?
    var isUploading: Bool?

    for rawLine in output.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard let eqIdx = line.firstIndex(of: "=") else { continue }
      let key = line[..<eqIdx].trimmingCharacters(in: .whitespaces)
      let rawValue = line[line.index(after: eqIdx)...]
        .trimmingCharacters(in: CharacterSet(charactersIn: " \t;\"'"))

      switch key {
      case "itemIdentifier":
        if !rawValue.isEmpty { itemIdentifier = rawValue }
      case "isUploaded":
        isUploaded = parseZeroOneFlag(rawValue)
      case "isUploading":
        isUploading = parseZeroOneFlag(rawValue)
      default:
        break
      }
    }

    guard let itemIdentifier, let isUploaded, let isUploading else { return nil }
    return EvaluatedItem(
      itemIdentifier: itemIdentifier,
      isUploaded: isUploaded,
      isUploading: isUploading
    )
  }

  /// Parses `pluginkit -m -p com.apple.fileprovider-nonui` stdout into extension registration records.
  ///
  /// A leading `-` marks a disabled extension; `+`, `!`, or leading whitespace marks an enabled extension.
  public static func parsePluginkitOutput(_ output: String) -> [ExtensionStatus] {
    let markerTrim = CharacterSet(charactersIn: " \t+-!")
    var statuses: [ExtensionStatus] = []

    for rawLine in output.split(whereSeparator: \.isNewline) {
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty else { continue }
      let isEnabled = !trimmed.hasPrefix("-")
      let stripped = trimmed.trimmingCharacters(in: markerTrim)
      let bundleID =
        stripped.firstIndex(of: "(").map { String(stripped[..<$0]) } ?? stripped
      let cleanID = bundleID.trimmingCharacters(in: .whitespaces)
      guard !cleanID.isEmpty else { continue }
      statuses.append(ExtensionStatus(id: cleanID, isEnabled: isEnabled))
    }

    return statuses
  }

  /// Parses `log show --style compact` output for `com.apple.FileProvider` errors, keeping the
  /// most recent `limit` distinct error groups in chronological order.
  public static func parseUnifiedLogErrors(_ output: String, limit: Int = 20) -> [String] {
    let effectiveLimit = max(0, limit)
    guard effectiveLimit > 0 else { return [] }
    let nonEmptyLines =
      output
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("Timestamp ") }
    guard !nonEmptyLines.isEmpty else { return [] }

    var seenKeys: Set<String> = []
    var recentDistinctReversed: [String] = []
    recentDistinctReversed.reserveCapacity(effectiveLimit)

    for line in nonEmptyLines.reversed() {
      let groupID = FileProviderLogParser.parseAndGroup([line])[0].id
      if seenKeys.insert(groupID).inserted {
        recentDistinctReversed.append(line)
        if recentDistinctReversed.count >= effectiveLimit {
          break
        }
      }
    }
    return recentDistinctReversed.reversed()
  }
}

extension FileProviderParsers {
  fileprivate static func parseFailedCounts(_ line: String) -> (failed: Int, total: Int)? {
    guard let markerRange = line.range(of: "failed on ") else { return nil }
    let token = line[markerRange.upperBound...].split(separator: " ")[0]
    let parts = token.split(separator: "/")
    guard parts.count == 2, let failed = Int(parts[0]), let total = Int(parts[1]) else {
      return nil
    }
    return (failed, total)
  }

  fileprivate static func parseSucceededCount(_ line: String) -> Int? {
    guard let markerRange = line.range(of: "succeeded on ") else { return nil }
    let token = line[markerRange.upperBound...].split(separator: " ")[0]
    return Int(token)
  }

  fileprivate static func extractInvariantPath(_ line: String, marker: String) -> String? {
    guard let markerRange = line.range(of: marker) else { return nil }
    let afterMarker = line[markerRange.upperBound...].trimmingCharacters(in: .whitespaces)
    let quoteTrim = CharacterSet(charactersIn: " \t'\"")

    if afterMarker.hasPrefix("on ") {
      let candidate = afterMarker.dropFirst(3).trimmingCharacters(in: quoteTrim)
      return candidate.isEmpty ? nil : candidate
    }
    if afterMarker.hasPrefix(":") {
      let candidate = afterMarker.dropFirst(1).trimmingCharacters(in: quoteTrim)
      return candidate.isEmpty ? nil : candidate
    }

    let beforeMarker = line[..<markerRange.lowerBound].trimmingCharacters(in: .whitespaces)
    if beforeMarker.hasSuffix(":") {
      let candidate = beforeMarker.dropLast(1).trimmingCharacters(in: quoteTrim)
      return candidate.isEmpty ? nil : candidate
    }
    return nil
  }

  fileprivate static func parseZeroOneFlag(_ value: String) -> Bool? {
    switch value {
    case "0": false
    case "1": true
    default: nil
    }
  }
}

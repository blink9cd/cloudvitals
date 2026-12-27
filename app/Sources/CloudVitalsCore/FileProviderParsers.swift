import Foundation

/// Pure parsers for `fileproviderctl` (`check`, `dump`, and `evaluate`) command outputs.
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

  /// Parses `fileproviderctl dump -l` stdout into discovered domains, transfer progress, and stuck retries.
  public static func parseDumpSummary(_ output: String) -> DumpSummary {
    let lines = output.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    var state = DumpScanState()
    var index = 0

    while index < lines.count {
      if let transition = parseDomainStart(in: lines, at: index) {
        state.startDomain(transition.builder)
        index += transition.consumedLines
        continue
      }
      state.consumeBodyLine(lines[index])
      index += 1
    }

    return state.build()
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
}

private struct DumpScanState {
  var domains: [DomainInfo] = []
  var current: DomainBuilder?
  var completedBytes: Int64 = 0
  var totalBytes: Int64 = 0
  var sawProgress = false
  var activeJobCount = 0
  var stuckRetries: [StuckRetryItem] = []

  mutating func startDomain(_ builder: DomainBuilder) {
    if let finished = current {
      domains.append(finished.build())
    }
    current = builder
  }

  mutating func consumeBodyLine(_ line: String) {
    if var builder = current {
      FileProviderParsers.updateDomainBuilder(&builder, from: line)
      current = builder
    }
    if let progress = FileProviderParsers.parseCompletedBytes(line) {
      completedBytes = progress.completed
      totalBytes = progress.total
      sawProgress = true
    }
    if line.contains("fs→fp:") || line.contains("fs->fp:") {
      activeJobCount += 1
    }
    if let stuck = FileProviderParsers.parseStuckRetry(line) {
      stuckRetries.append(stuck)
    }
  }

  func build() -> DumpSummary {
    var allDomains = domains
    if let finished = current {
      allDomains.append(finished.build())
    }
    let transferProgress: TransferProgress? =
      (sawProgress || activeJobCount > 0)
      ? TransferProgress(
        completedBytes: completedBytes,
        totalBytes: totalBytes,
        activeJobCount: activeJobCount
      )
      : nil
    return DumpSummary(
      domains: allDomains,
      transferProgress: transferProgress,
      stuckRetries: stuckRetries
    )
  }
}

private struct DomainBuilder {
  let id: String
  var displayName: String
  var mountPath: String = ""
  var extensionPID: Int32?
  var fsEventUUID: String?
  var fsEventStreamID: UInt64?

  func build() -> DomainInfo {
    DomainInfo(
      id: id,
      displayName: displayName,
      mountPath: mountPath,
      extensionPID: extensionPID,
      fsEventUUID: fsEventUUID,
      fsEventStreamID: fsEventStreamID
    )
  }
}

extension FileProviderParsers {
  fileprivate static func parseFailedCounts(_ line: String) -> (failed: Int, total: Int)? {
    guard let markerRange = line.range(of: "failed on ") else { return nil }
    // `line` is trimmed of trailing whitespace, so at least one token follows "failed on ".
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

  fileprivate static func parseDomainHeader(_ line: String) -> (id: String, displayName: String)? {
    guard line.hasPrefix("===="), line.hasSuffix("====") else { return nil }
    let inner = line.trimmingCharacters(in: CharacterSet(charactersIn: "= "))
    guard !inner.isEmpty else { return nil }

    if let openParen = inner.firstIndex(of: "("), let closeParen = inner.lastIndex(of: ")"),
      openParen < closeParen
    {
      let id = inner[..<openParen].trimmingCharacters(in: .whitespaces)
      let name = inner[inner.index(after: openParen)..<closeParen]
        .trimmingCharacters(in: .whitespaces)
      return (id, name)
    }
    return (inner, inner)
  }

  fileprivate static func parseDomainStart(
    in lines: [String],
    at index: Int
  ) -> (builder: DomainBuilder, consumedLines: Int)? {
    let line = lines[index]
    if let header = parseDomainHeader(line) {
      return (DomainBuilder(id: header.id, displayName: header.displayName), 1)
    }
    if isBannerSeparator(line),
      index + 2 < lines.count,
      !isBannerSeparator(lines[index + 1]),
      isBannerSeparator(lines[index + 2])
    {
      let providerID = lines[index + 1]
      return (DomainBuilder(id: providerID, displayName: providerID), 3)
    }
    return nil
  }

  fileprivate static func isBannerSeparator(_ line: String) -> Bool {
    line.count >= 4 && line.allSatisfy { $0 == "=" }
  }

  fileprivate static func extractPrefixedValue(_ line: String, prefix: String) -> String? {
    guard line.hasPrefix(prefix) else { return nil }
    let value = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
    return value.isEmpty ? nil : value
  }

  fileprivate static func updateDomainBuilder(_ builder: inout DomainBuilder, from line: String) {
    if line.hasPrefix("mount:") {
      builder.mountPath = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
    } else if let name = extractPrefixedValue(line, prefix: "+ display name:") {
      builder.displayName = name
    } else if let root = extractPrefixedValue(line, prefix: "+ root:") {
      if builder.mountPath.isEmpty {
        builder.mountPath = root
      }
    } else if let pid = parseAlivePID(line) {
      builder.extensionPID = pid
    } else if line.contains("FSEvent:") {
      if let uuid = extractTokenValue(in: line, prefix: "UUID=") {
        builder.fsEventUUID = uuid
      }
      if let streamRaw = extractTokenValue(in: line, prefix: "StreamID="),
        let streamID = UInt64(streamRaw)
      {
        builder.fsEventStreamID = streamID
      }
    }
  }

  fileprivate static func parseAlivePID(_ line: String) -> Int32? {
    guard let aliveRange = line.range(of: "alive (") else { return nil }
    let after = line[aliveRange.upperBound...]
    guard let closeIdx = after.firstIndex(of: ")"),
      let pid = Int32(after[..<closeIdx].trimmingCharacters(in: .whitespaces)),
      pid > 0
    else { return nil }
    return pid
  }

  fileprivate static func extractTokenValue(in line: String, prefix: String) -> String? {
    for token in line.split(whereSeparator: \.isWhitespace) where token.hasPrefix(prefix) {
      return String(token.dropFirst(prefix.count))
    }
    return nil
  }

  fileprivate static func parseCompletedBytes(_ line: String) -> (completed: Int64, total: Int64)? {
    guard let range = line.range(of: "Completed: ") else { return nil }
    let parts = line[range.upperBound...].split(whereSeparator: \.isWhitespace)
    guard parts.count >= 3, parts[1] == "of",
      let completed = Int64(parts[0]), let total = Int64(parts[2])
    else { return nil }
    return (completed, total)
  }

  fileprivate static func parseStuckRetry(_ line: String) -> StuckRetryItem? {
    let hasNever = line.contains("next:'never'")
    let hasExcluded = line.contains("excludedFromSync")
    let hasNotFound = line.contains("itemNotFound")
    guard hasNever || hasExcluded || hasNotFound else { return nil }

    let identifier: String
    if let itemToken = extractTokenValue(in: line, prefix: "item:") {
      identifier = itemToken
    } else {
      identifier = String(line.split(whereSeparator: \.isWhitespace)[0])
    }

    let reason: String
    if hasExcluded {
      reason = "excludedFromSync"
    } else if hasNotFound {
      reason = "itemNotFound"
    } else {
      reason = "retryDeferred"
    }

    let nextRetry = hasNever ? "never" : "unknown"
    return StuckRetryItem(identifier: identifier, reason: reason, nextRetry: nextRetry)
  }

  fileprivate static func parseZeroOneFlag(_ value: String) -> Bool? {
    switch value {
    case "0": false
    case "1": true
    default: nil
    }
  }
}

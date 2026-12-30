import Foundation

/// Pure parsers for `fileproviderctl dump -l` output (domains, per-domain progress, stuck retries).
extension FileProviderParsers {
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

  fileprivate static func parseStuckRetry(_ line: String, domainID: String?) -> StuckRetryItem? {
    // Intentional provider exclusions (deleted or ignored items) persist indefinitely in
    // fileproviderd's retry table and are not stuck sync retries.
    if line.contains("excludedFromSync") { return nil }
    let hasNever = line.contains("next:'never'")
    let hasNotFound = line.contains("itemNotFound")
    guard hasNever || hasNotFound,
      let firstToken = line.split(whereSeparator: \.isWhitespace).first
    else { return nil }
    if line.contains("expired:") && !hasNever {
      return nil
    }

    let identifier = extractTokenValue(in: line, prefix: "item:") ?? String(firstToken)

    let reason = hasNotFound ? "itemNotFound" : "retryDeferred"
    let nextRetry = hasNever ? "never" : "unknown"
    return StuckRetryItem(
      identifier: identifier,
      reason: reason,
      nextRetry: nextRetry,
      domainID: domainID
    )
  }
}

private struct DumpScanState {
  var domains: [DomainInfo] = []
  var current: DomainBuilder?
  var domainTransferProgress: [String: TransferProgress] = [:]
  var orphanCompletedBytes: Int64 = 0
  var orphanTotalBytes: Int64 = 0
  var orphanSawProgress = false
  var orphanActiveJobCount = 0
  var stuckRetries: [StuckRetryItem] = []

  mutating func startDomain(_ builder: DomainBuilder) {
    finalizeCurrentDomain()
    current = builder
  }

  mutating func finalizeCurrentDomain() {
    guard let finished = current else { return }
    domains.append(finished.build())
    if let progress = finished.buildTransferProgress() {
      if let existing = domainTransferProgress[finished.id] {
        domainTransferProgress[finished.id] = TransferProgress(
          completedBytes: Self.saturatingAdd(existing.completedBytes, progress.completedBytes),
          totalBytes: Self.saturatingAdd(existing.totalBytes, progress.totalBytes),
          activeJobCount: existing.activeJobCount + progress.activeJobCount
        )
      } else {
        domainTransferProgress[finished.id] = progress
      }
    }
    current = nil
  }

  mutating func consumeBodyLine(_ line: String) {
    let isActiveJob =
      line.contains("fs→fp:") || line.contains("fs->fp:")
      || line.contains("fp→fs:") || line.contains("fp->fs:")
    let completedProgress = FileProviderParsers.parseCompletedBytes(line)

    if var builder = current {
      FileProviderParsers.updateDomainBuilder(&builder, from: line)
      if let progress = completedProgress {
        builder.completedBytes = Self.saturatingAdd(builder.completedBytes, progress.completed)
        builder.totalBytes = Self.saturatingAdd(builder.totalBytes, progress.total)
        builder.sawProgress = true
      }
      if isActiveJob {
        builder.activeJobCount += 1
      }
      current = builder
    } else {
      if let progress = completedProgress {
        orphanCompletedBytes = Self.saturatingAdd(orphanCompletedBytes, progress.completed)
        orphanTotalBytes = Self.saturatingAdd(orphanTotalBytes, progress.total)
        orphanSawProgress = true
      }
      if isActiveJob {
        orphanActiveJobCount += 1
      }
    }

    if let stuck = FileProviderParsers.parseStuckRetry(line, domainID: current?.id) {
      stuckRetries.append(stuck)
    }
  }

  mutating func build() -> DumpSummary {
    finalizeCurrentDomain()
    var sumCompleted = orphanCompletedBytes
    var sumTotal = orphanTotalBytes
    var sumJobs = orphanActiveJobCount
    var hasAnyProgress = orphanSawProgress || orphanActiveJobCount > 0

    for progress in domainTransferProgress.values {
      sumCompleted = Self.saturatingAdd(sumCompleted, progress.completedBytes)
      sumTotal = Self.saturatingAdd(sumTotal, progress.totalBytes)
      sumJobs += progress.activeJobCount
      hasAnyProgress = true
    }

    let aggregateProgress: TransferProgress? =
      hasAnyProgress
      ? TransferProgress(
        completedBytes: sumCompleted,
        totalBytes: sumTotal,
        activeJobCount: sumJobs
      )
      : nil
    return DumpSummary(
      domains: domains,
      transferProgress: aggregateProgress,
      domainTransferProgress: domainTransferProgress,
      stuckRetries: stuckRetries
    )
  }

  private static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? Int64.max : sum
  }
}

private struct DomainBuilder {
  let id: String
  var displayName: String
  var mountPath: String = ""
  var extensionPID: Int32?
  var fsEventUUID: String?
  var fsEventStreamID: UInt64?
  var completedBytes: Int64 = 0
  var totalBytes: Int64 = 0
  var sawProgress = false
  var activeJobCount = 0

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

  func buildTransferProgress() -> TransferProgress? {
    guard sawProgress || activeJobCount > 0 else { return nil }
    return TransferProgress(
      completedBytes: completedBytes,
      totalBytes: totalBytes,
      activeJobCount: activeJobCount
    )
  }
}

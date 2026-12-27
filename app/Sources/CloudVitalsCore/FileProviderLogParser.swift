import Foundation

/// A grouped summary of one or more identical macOS FileProvider log error lines.
public struct GroupedFileProviderLogEntry: Sendable, Equatable, Identifiable {
  /// Stable identifier derived from the grouping key `(process, domainLabel, message)`.
  public let id: String
  /// Short `HH:MM:SS` timestamp from the most recent occurrence, or empty for unparseable lines.
  public let latestTimestamp: String
  /// Process name extracted from `process[pid:tid]`, or `"log"` for unparseable lines.
  public let process: String
  /// Human-friendly provider or domain label (e.g. `"Google Drive"`, `"OneDrive"`, `"FileProvider"`).
  public let domainLabel: String
  /// Cleaned log message with any leading `[ERROR]` prefix removed.
  public let message: String
  /// Number of occurrences collapsed into this grouped entry.
  public let count: Int
  /// Most recent raw log line for this grouped entry.
  public let rawLine: String

  /// Creates a grouped FileProvider log entry.
  public init(
    id: String,
    latestTimestamp: String,
    process: String,
    domainLabel: String,
    message: String,
    count: Int,
    rawLine: String
  ) {
    self.id = id
    self.latestTimestamp = latestTimestamp
    self.process = process
    self.domainLabel = domainLabel
    self.message = message
    self.count = count
    self.rawLine = rawLine
  }
}

/// Parses and groups `log show --style compact` FileProvider error lines for readable display.
public enum FileProviderLogParser {
  private struct GroupKey: Hashable {
    let process: String
    let domainLabel: String
    let message: String
  }

  private struct ParsedLine {
    let timestamp: String
    let process: String
    let domainLabel: String
    let message: String
    let rawLine: String
  }

  private static let knownDomains: [(needle: String, label: String)] = [
    ("com.google.drivefs", "Google Drive"),
    ("com.microsoft.onedrive", "OneDrive"),
    ("com.apple.clouddocs", "iCloud Drive"),
    ("com.getdropbox", "Dropbox"),
    ("dropbox", "Dropbox"),
  ]

  private static let preservedSeverityTags: [String] = ["[ERROR]", "[WARNING]", "[FAULT]"]

  /// Parses compact `log show` lines and collapses repeated `(process, domainLabel, message)` entries.
  ///
  /// Preserves first-seen group order while updating each group's `latestTimestamp`, `rawLine`,
  /// and `count` as subsequent duplicates appear.
  public static func parseAndGroup(_ lines: [String]) -> [GroupedFileProviderLogEntry] {
    var groups: [GroupedFileProviderLogEntry] = []
    var indexByKey: [GroupKey: Int] = [:]

    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      let parsed = parseLine(trimmed)
      let key = GroupKey(
        process: parsed.process,
        domainLabel: parsed.domainLabel,
        message: parsed.message
      )
      if let existingIndex = indexByKey[key] {
        let existing = groups[existingIndex]
        groups[existingIndex] = GroupedFileProviderLogEntry(
          id: existing.id,
          latestTimestamp: parsed.timestamp,
          process: existing.process,
          domainLabel: existing.domainLabel,
          message: existing.message,
          count: existing.count + 1,
          rawLine: parsed.rawLine
        )
      } else {
        indexByKey[key] = groups.count
        groups.append(
          GroupedFileProviderLogEntry(
            id: "\(parsed.process)\u{0}\(parsed.domainLabel)\u{0}\(parsed.message)",
            latestTimestamp: parsed.timestamp,
            process: parsed.process,
            domainLabel: parsed.domainLabel,
            message: parsed.message,
            count: 1,
            rawLine: parsed.rawLine
          )
        )
      }
    }

    return groups
  }

  private static func parseLine(_ trimmed: String) -> ParsedLine {
    guard let match = parseCompactPrefix(trimmed) else {
      return ParsedLine(
        timestamp: "",
        process: "log",
        domainLabel: "FileProvider",
        message: trimmed,
        rawLine: trimmed
      )
    }

    let (subsystem, bodyAfterSubsystem) = extractOptionalSubsystem(match.remainder)
    let cleanedMessage = stripErrorPrefix(bodyAfterSubsystem)
    let domainLabel = resolveDomainLabel(
      process: match.process,
      subsystem: subsystem,
      message: cleanedMessage
    )
    return ParsedLine(
      timestamp: match.timestamp,
      process: match.process,
      domainLabel: domainLabel,
      message: cleanedMessage,
      rawLine: trimmed
    )
  }

  private struct CompactPrefix {
    let timestamp: String
    let process: String
    let remainder: String
  }

  private static func parseCompactPrefix(_ line: String) -> CompactPrefix? {
    // Expected prefix: "YYYY-MM-DD HH:MM:SS.mmm <level> <process name>[<pid>:<tid>] <rest>"
    let tokens = line.split(
      maxSplits: 3,
      omittingEmptySubsequences: true,
      whereSeparator: \.isWhitespace
    )
    guard tokens.count == 4,
      tokens[0].count == 10,
      tokens[1].count >= 8
    else {
      return nil
    }
    let afterLevel = tokens[3]
    guard let bracketStart = afterLevel.firstIndex(of: "["),
      bracketStart > afterLevel.startIndex,
      let bracketEnd = afterLevel[bracketStart...].firstIndex(of: "]")
    else {
      return nil
    }
    let process = String(afterLevel[..<bracketStart]).trimmingCharacters(in: .whitespaces)
    guard !process.isEmpty else { return nil }
    let afterBracket = afterLevel.index(after: bracketEnd)
    let remainder = String(afterLevel[afterBracket...]).trimmingCharacters(in: .whitespaces)
    guard !remainder.isEmpty else { return nil }
    let timestamp = String(tokens[1].prefix(8))
    return CompactPrefix(timestamp: timestamp, process: process, remainder: remainder)
  }

  private static func extractOptionalSubsystem(
    _ text: String
  ) -> (subsystem: String, body: String) {
    guard text.hasPrefix("["),
      !preservedSeverityTags.contains(where: text.hasPrefix),
      let closeBracket = text.firstIndex(of: "]")
    else {
      return ("", text)
    }
    let afterStart = text.index(after: text.startIndex)
    let subsystem = String(text[afterStart..<closeBracket])
    let afterClose = text.index(after: closeBracket)
    let body = String(text[afterClose...]).trimmingCharacters(in: .whitespaces)
    return (subsystem, body)
  }

  private static func stripErrorPrefix(_ text: String) -> String {
    guard text.hasPrefix("[ERROR]") else { return text }
    return String(text.dropFirst("[ERROR]".count)).trimmingCharacters(in: .whitespaces)
  }

  private static func resolveDomainLabel(
    process: String,
    subsystem: String,
    message: String
  ) -> String {
    let combined = "\(subsystem) \(message)".lowercased()
    for entry in knownDomains where combined.contains(entry.needle) {
      return entry.label
    }
    if process != "fileproviderd" {
      return process
    }
    return "FileProvider"
  }
}

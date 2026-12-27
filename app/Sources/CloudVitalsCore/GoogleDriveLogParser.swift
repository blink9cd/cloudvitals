import Foundation

/// Pure parsers for Google Drive's `drive_fs.txt` diagnostic log tail.
public enum GoogleDriveLogParser {
  private static let activityHeader = "Sync engine activity state:"

  /// Parses the most recent `Sync engine activity state:` block from a `drive_fs.txt` log tail,
  /// still returning `recentErrors` when the activity state block is absent or truncated.
  public static func parseSyncEngineState(_ logTail: String) -> DriveEngineState? {
    let recentErrors = parseRecentErrors(logTail)
    let lines = logTail.split(whereSeparator: \.isNewline).map(String.init)
    guard let headerIndex = lines.lastIndex(where: { $0.contains(activityHeader) }) else {
      return fallbackState(recentErrors: recentErrors)
    }

    var operationQueueSize: Int?
    var allDownloads: Int?
    var changeIDsUpToDate: Bool?
    var largestLocalChangeID: Int64?
    var fetchingChanges: Bool?

    for line in lines[(headerIndex + 1)...] {
      guard let (key, value) = parseKeyValue(line) else { break }
      switch key {
      case "operation_queue_size":
        operationQueueSize = Int(value)
      case "all_downloads":
        allDownloads = Int(value)
      case "change_ids_up_to_date":
        changeIDsUpToDate = parseBool(value)
      case "largest_local_change_id":
        largestLocalChangeID = Int64(value)
      case "fetching_changes":
        fetchingChanges = parseBool(value)
      default:
        break
      }
    }

    guard let operationQueueSize,
      let allDownloads,
      let changeIDsUpToDate,
      let largestLocalChangeID,
      let fetchingChanges
    else {
      return fallbackState(recentErrors: recentErrors)
    }

    return DriveEngineState(
      operationQueueSize: operationQueueSize,
      allDownloads: allDownloads,
      changeIDsUpToDate: changeIDsUpToDate,
      largestLocalChangeID: largestLocalChangeID,
      fetchingChanges: fetchingChanges,
      recentErrors: recentErrors
    )
  }

  private static func fallbackState(recentErrors: [String]) -> DriveEngineState? {
    guard !recentErrors.isEmpty else { return nil }
    return DriveEngineState(
      operationQueueSize: 0,
      allDownloads: 0,
      changeIDsUpToDate: true,
      largestLocalChangeID: 0,
      fetchingChanges: false,
      recentErrors: recentErrors,
      hasActivityState: false
    )
  }

  /// Extracts up to `limit` most recent `ZE ` (error) and `ZW ` (warning) lines from a `drive_fs.txt` log tail.
  public static func parseRecentErrors(_ logTail: String, limit: Int = 20) -> [String] {
    guard limit > 0 else { return [] }
    let matches =
      logTail
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { $0.contains("ZE ") || $0.contains("ZW ") }
    return Array(matches.suffix(limit))
  }

  private static func parseKeyValue(_ line: String) -> (key: String, value: String)? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, !startsWithISO8601Timestamp(trimmed),
      let sepIdx = trimmed.firstIndex(of: ":") ?? trimmed.firstIndex(of: "=")
    else { return nil }
    let key = trimmed[..<sepIdx].trimmingCharacters(in: .whitespaces)
    let value = trimmed[trimmed.index(after: sepIdx)...].trimmingCharacters(in: .whitespaces)
    return (key, value)
  }

  private static func startsWithISO8601Timestamp(_ text: String) -> Bool {
    // Matches "YYYY-MM-DDT..." log line prefixes without rejecting metric values containing "Z".
    let chars = Array(text.prefix(11))
    guard chars.count == 11 else { return false }
    return chars[0].isNumber && chars[1].isNumber && chars[2].isNumber && chars[3].isNumber
      && chars[4] == "-" && chars[5].isNumber && chars[6].isNumber
      && chars[7] == "-" && chars[8].isNumber && chars[9].isNumber
      && chars[10] == "T"
  }

  private static func parseBool(_ raw: String) -> Bool? {
    switch raw.lowercased() {
    case "true", "1": true
    case "false", "0": false
    default: nil
    }
  }
}

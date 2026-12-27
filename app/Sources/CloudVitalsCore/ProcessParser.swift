import Foundation

/// Pure parsers for `ps -eo pid,etime,comm` output and POSIX elapsed time (`etime`) strings.
public enum ProcessParser {
  /// Parses a POSIX `ps` `etime` string (`MM:SS`, `HH:MM:SS`, or `DD-HH:MM:SS`) into total seconds.
  public static func parseElapsedSeconds(_ etime: String) -> Int? {
    let trimmed = etime.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let days: Int
    let timePart: Substring
    if let dashIndex = trimmed.firstIndex(of: "-") {
      let dayPart = trimmed[..<dashIndex]
      timePart = trimmed[trimmed.index(after: dashIndex)...]
      guard !timePart.contains("-"), let parsedDays = Int(dayPart), parsedDays >= 0 else {
        return nil
      }
      days = parsedDays
    } else {
      days = 0
      timePart = Substring(trimmed)
    }

    let components = timePart.split(separator: ":", omittingEmptySubsequences: false)
    let hasDays = trimmed.contains("-")

    switch components.count {
    case 2 where !hasDays:
      return parseMinutesSeconds(components)
    case 3:
      return parseDaysHoursMinutesSeconds(components, days: days, hasDays: hasDays)
    default:
      return nil
    }
  }

  private static func parseMinutesSeconds(_ components: [Substring]) -> Int? {
    guard let minutes = Int(components[0]), let seconds = Int(components[1]),
      minutes >= 0, seconds >= 0, seconds < 60
    else { return nil }
    let (minuteSeconds, mulOverflow) = minutes.multipliedReportingOverflow(by: 60)
    guard !mulOverflow else { return nil }
    let (total, addOverflow) = minuteSeconds.addingReportingOverflow(seconds)
    return addOverflow ? nil : total
  }

  private static func parseDaysHoursMinutesSeconds(
    _ components: [Substring],
    days: Int,
    hasDays: Bool
  ) -> Int? {
    guard let hours = Int(components[0]), let minutes = Int(components[1]),
      let seconds = Int(components[2]),
      hours >= 0, minutes >= 0, minutes < 60, seconds >= 0, seconds < 60
    else { return nil }
    if hasDays && hours >= 24 { return nil }
    let (daySeconds, dayOverflow) = days.multipliedReportingOverflow(by: 86_400)
    let (hourSeconds, hourOverflow) = hours.multipliedReportingOverflow(by: 3_600)
    guard !dayOverflow, !hourOverflow else { return nil }
    let (sum1, add1Overflow) = daySeconds.addingReportingOverflow(hourSeconds)
    guard !add1Overflow else { return nil }
    // `minutes < 60` and `seconds < 60`, so `tailSeconds` is bounded to 0...3599.
    let tailSeconds = minutes * 60 + seconds
    let (total, add2Overflow) = sum1.addingReportingOverflow(tailSeconds)
    return add2Overflow ? nil : total
  }

  /// Parses `ps -eo pid,etime,comm` or `ps -eo pid,pcpu,pmem,etime,comm` stdout into snapshots,
  /// skipping headers and malformed lines.
  public static func parseProcessTable(_ output: String) -> [ProcessSnapshot] {
    var snapshots: [ProcessSnapshot] = []

    for rawLine in output.split(whereSeparator: \.isNewline) {
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty else { continue }

      guard let (pidToken, afterPID) = splitFirstToken(trimmed),
        let pid = Int32(pidToken),
        pid > 0,
        let (secondToken, afterSecond) = splitFirstToken(afterPID)
      else { continue }

      if let elapsed = parseElapsedSeconds(secondToken) {
        snapshots.append(ProcessSnapshot(pid: pid, elapsedSeconds: elapsed, command: afterSecond))
        continue
      }

      guard let cpuPercent = Double(secondToken),
        let (memToken, afterMem) = splitFirstToken(afterSecond),
        let memoryPercent = Double(memToken),
        let (etimeToken, commandPart) = splitFirstToken(afterMem),
        let elapsed = parseElapsedSeconds(etimeToken)
      else { continue }

      snapshots.append(
        ProcessSnapshot(
          pid: pid,
          elapsedSeconds: elapsed,
          command: commandPart,
          cpuPercent: cpuPercent,
          memoryPercent: memoryPercent
        )
      )
    }

    return snapshots
  }

  private static func splitFirstToken(_ text: String) -> (token: String, rest: String)? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    guard let spaceIdx = trimmed.firstIndex(where: \.isWhitespace) else { return nil }
    let token = String(trimmed[..<spaceIdx])
    let rest = String(trimmed[spaceIdx...]).trimmingCharacters(in: .whitespaces)
    return (token, rest)
  }
}

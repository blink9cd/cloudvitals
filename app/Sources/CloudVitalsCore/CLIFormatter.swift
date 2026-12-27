import Foundation

/// Human-readable text and JSON renderers for `cloudvitals` CLI outputs.
public enum CLIFormatter {
  private static let bytesPerKilobyte: Double = 1_000
  private static let bytesPerMegabyte: Double = 1_000_000
  private static let bytesPerGigabyte: Double = 1_000_000_000

  /// Encodes any `Encodable` value as pretty-printed, key-sorted JSON.
  public static func encodeJSON<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard
      let data = try? encoder.encode(value),
      let text = String(bytes: data, encoding: .utf8)
    else {
      return "{}"
    }
    return text
  }

  /// Encodes any `Encodable` value as single-line, key-sorted JSON suitable for NDJSON streams.
  public static func encodeCompactJSON<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard
      let data = try? encoder.encode(value),
      let text = String(bytes: data, encoding: .utf8)
    else {
      return "{}"
    }
    return text
  }

  /// Encodes a CLI error message as a structured JSON object.
  public static func encodeErrorJSON(_ message: String) -> String {
    encodeJSON(["error": message])
  }

  /// Renders discovered FileProvider domains as JSON or plain text.
  public static func renderDomains(_ domains: [DomainInfo], json: Bool) -> String {
    if json {
      return encodeJSON(domains)
    }
    guard !domains.isEmpty else {
      return "No FileProvider domains found."
    }
    var lines = ["FileProvider Domains (\(domains.count)):"]
    for domain in domains {
      let pidLabel = domain.extensionPID.map { "PID \($0)" } ?? "offline"
      let streamLabel = formatStreamInfo(uuid: domain.fsEventUUID, streamID: domain.fsEventStreamID)
      lines.append("- \(domain.displayName) [\(domain.id)] (\(pidLabel))")
      lines.append("  Mount: \(domain.mountPath)")
      if !streamLabel.isEmpty {
        lines.append("  FSEvents: \(streamLabel)")
      }
    }
    return lines.joined(separator: "\n")
  }

  /// Renders a diagnostic report as JSON or plain text.
  public static func renderDiagnosticReport(_ report: DiagnosticReport, json: Bool) -> String {
    if json {
      return encodeJSON(report)
    }
    var lines = [
      "Overall: \(report.overallSeverity.rawValue.uppercased()) (\(report.domains.count) domain(s))"
    ]
    if report.findings.isEmpty {
      lines.append("No findings reported.")
    } else {
      lines.append("Findings:")
      for finding in report.findings {
        lines.append(contentsOf: formatFinding(finding))
      }
    }
    if let progress = report.transferProgress {
      lines.append("Transfer: \(formatTransferProgress(progress))")
    }
    if let drive = report.driveState {
      lines.append(contentsOf: formatDriveState(drive))
    }
    if !report.recentFileProviderErrors.isEmpty {
      lines.append("Recent FileProvider Errors (\(report.recentFileProviderErrors.count)):")
      for errorLine in report.recentFileProviderErrors {
        lines.append("  - \(errorLine)")
      }
    }
    if !report.degradedProbes.isEmpty {
      lines.append("Degraded Probes (\(report.degradedProbes.count)):")
      for probe in report.degradedProbes {
        lines.append("  - \(probe)")
      }
    }
    return lines.joined(separator: "\n")
  }

  /// Renders a folder synchronization status report as JSON or plain text.
  public static func renderFolderStatus(_ report: FolderSyncReport, json: Bool) -> String {
    if json {
      return encodeJSON(report)
    }
    var lines = [
      "Folder: \(report.rootPath)",
      "Files: \(report.totalFiles) total | \(report.uploadedCount) uploaded | "
        + "\(report.uploadingCount) uploading | \(report.untrackedCount) untracked | "
        + "\(report.excludedCount) excluded | \(report.errorCount) errors",
      "Size: \(formatBytes(report.totalBytes)) total | "
        + "\(formatBytes(report.allocatedBytes)) on disk | "
        + "\(formatBytes(report.cloudOnlyBytes)) cloud-only "
        + "(\(formatBytes(report.untrackedBytes)) untracked)",
    ]
    if let progress = report.transferProgress {
      lines.append("Transfer: \(formatTransferProgress(progress))")
    }
    if !report.subfolders.isEmpty {
      lines.append("Subfolders:")
      for subfolder in report.subfolders {
        lines.append(
          "  - \(subfolder.name): \(subfolder.uploadedCount) uploaded, "
            + "\(subfolder.uploadingCount) uploading, \(subfolder.untrackedCount) untracked, "
            + "\(subfolder.errorCount) errors (\(formatBytes(subfolder.totalBytes)) total, "
            + "\(formatBytes(subfolder.allocatedBytes)) on disk, "
            + "\(formatBytes(subfolder.cloudOnlyBytes)) cloud-only)"
        )
      }
    }
    if !report.sampleUntrackedPaths.isEmpty {
      lines.append("Sample Untracked:")
      for path in report.sampleUntrackedPaths {
        lines.append("  - \(path)")
      }
    }
    if !report.sampleErrorPaths.isEmpty {
      lines.append("Sample Errors:")
      for path in report.sampleErrorPaths {
        lines.append("  - \(path)")
      }
    }
    if !report.syncBlockers.isEmpty {
      lines.append("Sync Blockers (\(report.syncBlockers.count)):")
      for blocker in report.syncBlockers {
        lines.append("  - [\(blocker.kind.rawValue)] \(blocker.relativePath): \(blocker.detail)")
      }
    }
    return lines.joined(separator: "\n")
  }

  /// Renders filename and path sync blockers as JSON or plain text.
  public static func renderSyncBlockers(
    _ blockers: [SyncBlocker],
    rootPath: String,
    json: Bool
  ) -> String {
    if json {
      return encodeJSON(blockers)
    }
    guard !blockers.isEmpty else {
      return "No sync-blocking filenames found under \(rootPath)."
    }
    var lines = ["Sync Blockers in \(rootPath) (\(blockers.count)):"]
    for blocker in blockers {
      lines.append("- [\(blocker.kind.rawValue)] \(blocker.relativePath): \(blocker.detail)")
    }
    return lines.joined(separator: "\n")
  }

  /// Renders a repair plan preview or execution outcome as JSON or plain text.
  public static func renderRepairOutcome(_ outcome: RepairOutcome, json: Bool) -> String {
    if json {
      return encodeJSON(outcome)
    }
    let executed = Set(outcome.executedSteps)
    var lines = [
      "Repair: \(outcome.plan.request.action.rawValue) [\(outcome.status.rawValue.uppercased())]",
      "Verification: \(outcome.verificationMessage)",
    ]
    if !outcome.plan.steps.isEmpty {
      lines.append("Steps:")
      for step in outcome.plan.steps {
        let tag = executed.contains(step.id) ? "[ran]" : "[planned]"
        lines.append("  \(tag) \(step.summary): \(step.detail)")
      }
    }
    if !outcome.plan.affectedPaths.isEmpty {
      lines.append("Affected Paths:")
      for path in outcome.plan.affectedPaths {
        lines.append("  - \(path)")
      }
    }
    if let stagingPath = outcome.preservedStagingPath {
      lines.append("Preserved Staging: \(stagingPath)")
    }
    return lines.joined(separator: "\n")
  }

  private static func formatFinding(_ finding: DiagnosticFinding) -> [String] {
    var lines = [
      "- [\(finding.severity.rawValue.uppercased())] \(finding.title) (\(finding.code.rawValue))",
      "  \(finding.detail)",
    ]
    if let domainID = finding.domainID {
      lines.append("  Domain: \(domainID)")
    }
    if let action = finding.recommendedAction {
      lines.append("  Recommended Action: \(action.rawValue)")
    }
    if let cliCommand = finding.cliCommand {
      lines.append("  Command: \(cliCommand)")
    }
    return lines
  }

  private static func formatDriveState(_ drive: DriveEngineState) -> [String] {
    let summary =
      drive.hasActivityState
      ? "Google Drive Engine: queue=\(drive.operationQueueSize), "
        + "downloads=\(drive.allDownloads), "
        + "upToDate=\(drive.changeIDsUpToDate), "
        + "fetching=\(drive.fetchingChanges)"
      : "Google Drive Engine: activity state unavailable"
    var lines = [summary]
    if !drive.recentErrors.isEmpty {
      lines.append("Recent Drive Errors:")
      for errorLine in drive.recentErrors {
        lines.append("  - \(errorLine)")
      }
    }
    return lines
  }

  private static func formatStreamInfo(uuid: String?, streamID: UInt64?) -> String {
    var parts: [String] = []
    if let uuid {
      parts.append("UUID=\(uuid)")
    }
    if let streamID {
      parts.append("StreamID=\(streamID)")
    }
    return parts.joined(separator: " ")
  }

  private static func formatTransferProgress(_ progress: TransferProgress) -> String {
    let percent = Int((progress.fractionCompleted * 100.0).rounded())
    return "\(formatBytes(progress.completedBytes)) / \(formatBytes(progress.totalBytes)) "
      + "(\(percent)%, \(progress.activeJobCount) active job(s))"
  }

  static func formatBytes(_ bytes: Int64) -> String {
    let value = Double(max(0, bytes))
    if value >= bytesPerGigabyte {
      return String(format: "%.1f GB", value / bytesPerGigabyte)
    }
    if value >= bytesPerMegabyte {
      return String(format: "%.1f MB", value / bytesPerMegabyte)
    }
    if value >= bytesPerKilobyte {
      return String(format: "%.1f KB", value / bytesPerKilobyte)
    }
    return "\(max(0, bytes)) B"
  }
}

extension CLIRouter {
  /// Renders self-documenting help text using runtime `programName` and auto-derived defaults.
  public static func helpText(programName: String, topic: String? = nil) -> String {
    switch topic {
    case "domains": return domainsHelp(programName: programName)
    case "doctor": return doctorHelp(programName: programName)
    case "status": return statusHelp(programName: programName)
    case "lint": return lintHelp(programName: programName)
    case "fix": return fixHelp(programName: programName)
    default: return mainHelp(programName: programName)
    }
  }

  private static let safetyEpilog = """
    Prerequisites & Safety:
      - Requires macOS 14+ with FileProvider domains under ~/Library/CloudStorage.
      - Read-only by default: 'fix' previews its plan unless '--yes' is supplied.
      - Passing '--dry-run' always overrides '--yes' to keep execution read-only.
      - Exit codes: 0 = healthy/succeeded, 1 = findings/failure, 2 = usage/prerequisite error.
    """

  private static func mainHelp(programName: String) -> String {
    """
    Usage: \(programName) <command> [options]

    Diagnose macOS FileProvider sync health, monitor folder uploads, and run safe repairs.

    Commands:
      domains    List discovered FileProvider domains under ~/Library/CloudStorage
      doctor     Run read-only FileProvider, FSEvents, and snapshot diagnostics
      status     Monitor per-folder upload status (default interval: \(defaultWatchIntervalSeconds)s)
      lint       Scan a folder for filenames and paths that block cloud sync
      fix        Preview or execute a safe, verified repair (defaults to --dry-run)

    Use '\(programName) <command> --help' for command-specific named options.

    \(safetyEpilog)
    """
  }

  private static func helpSection(usage: String, summary: String, options: String) -> String {
    """
    Usage: \(usage)

    \(summary)

    Options:
    \(options)
      --json             Emit machine-readable JSON output (default: false)
      -h, --help         Show this help message

    \(safetyEpilog)
    """
  }

  private static func domainsHelp(programName: String) -> String {
    helpSection(
      usage: "\(programName) domains [--json]",
      summary: "List discovered FileProvider domains under ~/Library/CloudStorage.",
      options: ""
    )
  }

  private static func doctorHelp(programName: String) -> String {
    helpSection(
      usage: "\(programName) doctor [--path <dir>] [--provider <id>] [--json]",
      summary: "Run read-only FileProvider, FSEvents, snapshot, and provider diagnostics.",
      options: """
          --path <dir>       Target mount or subfolder to check (default: all domains)
          --provider <id>    Filter diagnostics to one provider identifier (default: all)
        """
    )
  }

  private static func statusHelp(programName: String) -> String {
    helpSection(
      usage: "\(programName) status --path <dir> [--watch] [--interval <seconds>] [--json]",
      summary: "Inspect per-folder cloud upload status without materializing dataless files.",
      options: """
          --path <dir>           Target directory inside ~/Library/CloudStorage (required)
          --watch                Continuously refresh status output (default: false)
          --interval <seconds>   Watch refresh interval in seconds (default: \(defaultWatchIntervalSeconds))
        """
    )
  }

  private static func lintHelp(programName: String) -> String {
    helpSection(
      usage: "\(programName) lint --path <dir> [--json]",
      summary: "Scan a folder for filenames and paths that block cloud synchronization.",
      options: """
          --path <dir>       Target directory to scan for sync-blocking filenames (required)
        """
    )
  }

  private static func fixHelp(programName: String) -> String {
    let actions = RepairAction.allCases.map(\.rawValue).joined(separator: "|")
    return helpSection(
      usage: """
        \(programName) fix --action <\(actions)>
               [--path <dir>] [--provider <id>] [--dry-run] [--yes] [--keep-staging] [--json]
        """,
      summary: "Preview or execute a safe, post-condition-verified repair.",
      options: """
          --action <name>    Repair action: \(actions) (required)
          --path <dir>       Target directory (required for retrigger-untracked and evict-uploaded)
          --provider <id>    Provider identifier (required for restart-provider)
          --dry-run          Preview only without mutating host state (default: true unless --yes)
          --yes              Confirm execution of the planned repair (default: false)
          --keep-staging     Preserve staging directory after verification (default: false)
        """
    )
  }
}

import Foundation

/// Self-documenting CLI help text for `CLIRouter` commands.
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
      - Requires macOS 14+; 'status' and 'lint' accept any readable directory,
        while folder repair actions require ~/Library/CloudStorage.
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
          --path <dir>           Target directory to inspect (required)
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

import CloudVitalsCore
import Darwin
import Foundation

/// Errors thrown by `LiveProcessInspector` when inspecting or signaling processes.
public enum LiveProcessError: Error, LocalizedError, Sendable, Equatable, CustomStringConvertible {
  /// `/bin/ps` timed out or exited with a non-zero status code.
  case processListFailed(exitCode: Int32, timedOut: Bool, stderr: String)
  /// `Darwin.kill` returned an error status.
  case signalFailed(pid: Int32, signal: Int32, errnoCode: Int32)
  /// Refused to signal a non-positive PID (0 or negative targets process groups).
  case invalidPID(Int32)

  /// Human-readable description of the process error.
  public var description: String {
    switch self {
    case .processListFailed(let exitCode, let timedOut, let stderr):
      if timedOut {
        return "Timed out while running /bin/ps."
      }
      let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      return "/bin/ps failed with exit code \(exitCode): \(trimmed)"
    case .signalFailed(let pid, let signal, let errnoCode):
      return "Failed to send signal \(signal) to PID \(pid) (errno \(errnoCode))."
    case .invalidPID(let pid):
      return "Refused to signal invalid PID \(pid); PID must be greater than zero."
    }
  }

  /// Localized error description matching `description`.
  public var errorDescription: String? { description }
}

/// Live macOS process inspector backed by `/bin/ps` and `Darwin.kill`.
public struct LiveProcessInspector: ProcessInspecting {
  private let runner: any ProcessRunning
  private let timeoutSeconds: Double
  /// Current user's UID used to scope per-user daemon and extension matches.
  public let currentUID: UInt32

  /// Creates a live process inspector using `runner` for `/bin/ps` execution.
  public init(
    runner: any ProcessRunning = LiveCommandRunner(),
    timeoutSeconds: Double = 10.0,
    currentUID: UInt32 = Darwin.getuid()
  ) {
    self.runner = runner
    let safeTimeout = (timeoutSeconds.isFinite && timeoutSeconds > 0) ? timeoutSeconds : 10.0
    self.timeoutSeconds = max(0.5, safeTimeout)
    self.currentUID = currentUID
  }

  /// Runs `/bin/ps -eo pid,uid,pcpu,pmem,etime,comm` and parses structured process snapshots.
  public func listProcesses() throws -> [ProcessSnapshot] {
    let result = try runner.run(
      executable: "/bin/ps",
      arguments: ["-eo", "pid,uid,pcpu,pmem,etime,comm"],
      timeoutSeconds: timeoutSeconds
    )
    guard result.exitCode == 0 && !result.timedOut else {
      throw LiveProcessError.processListFailed(
        exitCode: result.exitCode,
        timedOut: result.timedOut,
        stderr: result.stderr
      )
    }
    return ProcessParser.parseProcessTable(result.stdout)
  }

  /// Sends a POSIX signal (for example, `SIGTERM`) to `pid` via `Darwin.kill`.
  public func sendSignal(_ signal: Int32, to pid: Int32) throws {
    guard pid > 0 else {
      throw LiveProcessError.invalidPID(pid)
    }
    if Darwin.kill(pid, signal) != 0 {
      throw LiveProcessError.signalFailed(pid: pid, signal: signal, errnoCode: errno)
    }
  }
}

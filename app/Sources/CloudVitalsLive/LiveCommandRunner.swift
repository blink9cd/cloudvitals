import CloudVitalsCore
import Darwin
import Foundation
import os

/// Runs external macOS executables with a mandatory per-call timeout watchdog.
public struct LiveCommandRunner: ProcessRunning {
  private static let gracePeriodSeconds: Double = 0.5
  private static let minimumTimeoutSeconds: Double = 0.01
  private static let fallbackTimeoutSeconds: Double = 30.0

  /// Creates a live command runner backed by `Foundation.Process`.
  public init() {}

  /// Runs `executable` with `arguments`, terminating it if it exceeds `timeoutSeconds`.
  public func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    let exitSemaphore = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in
      exitSemaphore.signal()
    }

    let stdoutBox = OSAllocatedUnfairLock(initialState: Data())
    let stderrBox = OSAllocatedUnfairLock(initialState: Data())
    let drainGroup = DispatchGroup()

    try process.run()

    drainPipe(stdoutPipe, into: stdoutBox, group: drainGroup)
    drainPipe(stderrPipe, into: stderrBox, group: drainGroup)

    let safeTimeout =
      (timeoutSeconds.isFinite && timeoutSeconds > 0)
      ? timeoutSeconds
      : Self.fallbackTimeoutSeconds
    let boundedTimeout = max(Self.minimumTimeoutSeconds, safeTimeout)
    let timedOut = waitOrTerminate(
      process: process,
      semaphore: exitSemaphore,
      timeoutSeconds: boundedTimeout
    )

    _ = drainGroup.wait(timeout: .now() + 2.0)

    let stdout = decodeUTF8Lossy(stdoutBox.withLock { $0 })
    let stderr = decodeUTF8Lossy(stderrBox.withLock { $0 })
    let exitCode: Int32 = timedOut ? -1 : process.terminationStatus
    return ProcessResult(exitCode: exitCode, stdout: stdout, stderr: stderr, timedOut: timedOut)
  }

  private func decodeUTF8Lossy(_ data: Data) -> String {
    // Lossy UTF-8 decoding prevents partial/non-UTF-8 tool output from dropping the whole buffer.
    // swiftlint:disable:next optional_data_string_conversion
    String(decoding: data, as: UTF8.self)
  }

  private func drainPipe(
    _ pipe: Pipe,
    into box: OSAllocatedUnfairLock<Data>,
    group: DispatchGroup
  ) {
    let handle = pipe.fileHandleForReading
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      let data = handle.readDataToEndOfFile()
      box.withLock { $0 = data }
      group.leave()
    }
  }

  private func waitOrTerminate(
    process: Process,
    semaphore: DispatchSemaphore,
    timeoutSeconds: Double
  ) -> Bool {
    if semaphore.wait(timeout: .now() + timeoutSeconds) == .success {
      return false
    }
    process.terminate()
    if semaphore.wait(timeout: .now() + Self.gracePeriodSeconds) == .timedOut,
      process.isRunning
    {
      let pid = process.processIdentifier
      if pid > 0 {
        _ = Darwin.kill(pid, SIGKILL)
        _ = semaphore.wait(timeout: .now() + Self.gracePeriodSeconds)
      }
    }
    return true
  }
}

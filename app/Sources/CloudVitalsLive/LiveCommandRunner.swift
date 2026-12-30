import CloudVitalsCore
import Darwin
import Foundation
import os

/// Runs external macOS executables with a mandatory per-call timeout watchdog and bounded output.
public struct LiveCommandRunner: ProcessRunning {
  private static let gracePeriodSeconds: Double = 0.5
  private static let minimumTimeoutSeconds: Double = 0.01
  private static let fallbackTimeoutSeconds: Double = 30.0
  /// Default per-stream capture limit (16 MiB) preventing unbounded memory growth.
  public static let defaultMaxOutputBytes: Int = 16 * 1024 * 1024
  private static let readChunkSize: Int = 64 * 1024
  private static let truncationNotice = Data("\n[output truncated]".utf8)

  private let maxOutputBytes: Int

  /// Creates a live command runner backed by `Foundation.Process`.
  public init(maxOutputBytes: Int = defaultMaxOutputBytes) {
    self.maxOutputBytes = max(64, maxOutputBytes)
  }

  /// Runs `executable` with `arguments`, terminating it if it exceeds `timeoutSeconds`.
  public func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    var environment = ProcessInfo.processInfo.environment
    environment["LC_NUMERIC"] = "C"
    process.environment = environment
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
    let limit = maxOutputBytes
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      defer {
        try? handle.close()
        group.leave()
      }
      var truncated = false
      var buffer = [UInt8](repeating: 0, count: Self.readChunkSize)
      let fileDescriptor = handle.fileDescriptor
      while true {
        let bytesRead = Darwin.read(fileDescriptor, &buffer, buffer.count)
        if bytesRead <= 0 {
          if bytesRead < 0 && errno == EINTR { continue }
          break
        }
        let chunk = Array(buffer[0..<bytesRead])
        let didTruncate = box.withLock { data -> Bool in
          let remaining = limit - data.count
          guard remaining > 0 else { return true }
          let toAppend = min(remaining, chunk.count)
          data.append(contentsOf: chunk[0..<toAppend])
          return chunk.count > remaining
        }
        if didTruncate {
          truncated = true
        }
      }
      if truncated {
        box.withLock { $0.append(Self.truncationNotice) }
      }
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
    let pid = process.processIdentifier
    if process.isRunning {
      process.terminate()
    }
    // Foundation.Process does not place the child in a new process group (setpgid), so
    // getpgid(pid) == pid only holds if the child created its own group; otherwise we signal
    // only the direct child PID so we never signal CloudVitals's own process group.
    if pid > 0 && Darwin.getpgid(pid) == pid {
      _ = Darwin.kill(-pid, SIGTERM)
    }
    if semaphore.wait(timeout: .now() + Self.gracePeriodSeconds) == .timedOut,
      process.isRunning
    {
      if pid > 0 {
        if Darwin.getpgid(pid) == pid {
          _ = Darwin.kill(-pid, SIGKILL)
        }
        _ = Darwin.kill(pid, SIGKILL)
        _ = semaphore.wait(timeout: .now() + Self.gracePeriodSeconds)
      }
    }
    return true
  }
}

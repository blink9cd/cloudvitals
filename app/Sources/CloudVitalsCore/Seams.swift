import Darwin
import Foundation

/// Output captured from a bounded subprocess execution.
public struct ProcessResult: Sendable, Equatable, Codable {
  /// Process exit status code (`-1` when terminated due to timeout).
  public let exitCode: Int32
  /// Captured standard output decoded as UTF-8.
  public let stdout: String
  /// Captured standard error decoded as UTF-8.
  public let stderr: String
  /// Whether the subprocess exceeded its per-call timeout and was terminated.
  public let timedOut: Bool

  /// Creates a subprocess execution result.
  public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool = false) {
    self.exitCode = exitCode
    self.stdout = stdout
    self.stderr = stderr
    self.timedOut = timedOut
  }
}

/// Seam for running external macOS utilities with a mandatory per-call timeout.
public protocol ProcessRunning: Sendable {
  /// Runs `executable` with `arguments`, terminating it if it exceeds `timeoutSeconds`.
  func run(executable: String, arguments: [String], timeoutSeconds: Double) throws -> ProcessResult
}

/// Live progress snapshot emitted while `FileSystemScanning.scanFolder` traverses a folder.
public struct FolderScanProgress: Sendable, Equatable {
  /// Number of regular files scanned so far.
  public let filesScanned: Int
  /// Number of subdirectories traversed so far.
  public let foldersScanned: Int
  /// Total logical file bytes accumulated so far.
  public let bytesScanned: Int64
  /// Relative path of the folder currently being walked (empty string for root).
  public let currentFolder: String

  /// Creates a folder scan progress snapshot.
  public init(
    filesScanned: Int,
    foldersScanned: Int,
    bytesScanned: Int64,
    currentFolder: String
  ) {
    self.filesScanned = filesScanned
    self.foldersScanned = foldersScanned
    self.bytesScanned = bytesScanned
    self.currentFolder = currentFolder
  }
}

/// Seam for inspecting `~/Library/CloudStorage` and performing safe staging/clone operations.
public protocol FileSystemScanning: Sendable {
  /// Runtime-derived path to `~/Library/CloudStorage`.
  var cloudStorageRoot: String { get }
  /// Runtime-derived path to the current user's home directory.
  var homeDirectory: String { get }

  /// Lists top-level domain mount directories inside `cloudStorageRoot`.
  func listDomainMounts() throws -> [String]
  /// Scans `path` and returns cloud metadata for entries without materializing dataless files.
  func scanFolder(at path: String) throws -> [FileSyncMetadata]
  /// Scans `path` with optional live progress updates and cooperative early-stop checks.
  func scanFolder(
    at path: String,
    onProgress: (@Sendable (FolderScanProgress) -> Void)?,
    shouldStop: (@Sendable () -> Bool)?
  ) throws -> [FileSyncMetadata]
  /// Reads cloud sync metadata for a single filesystem entry.
  func itemMetadata(at path: String) throws -> FileSyncMetadata
  /// Returns available volume capacity in bytes for `path`.
  func availableCapacityBytes(at path: String) throws -> Int64
  /// Moves an item from `sourcePath` to `destinationPath`.
  func moveItem(from sourcePath: String, to destinationPath: String) throws
  /// Performs an APFS copy-on-write clone from `sourcePath` to `destinationPath`.
  func cloneItem(from sourcePath: String, to destinationPath: String) throws
  /// Creates a directory (including intermediate directories) at `path`.
  func createDirectory(at path: String) throws
  /// Removes the file or directory at `path`.
  func removeItem(at path: String) throws
  /// Evicts the local copy of a verified-uploaded ubiquitous item to reclaim disk space.
  func evictItem(at path: String) throws
  /// Returns whether a file or directory currently exists at `path`.
  func fileExists(at path: String) -> Bool
  /// Returns whether `pathA` and `pathB` reside on the same filesystem volume (`st_dev`).
  func sameVolume(pathA: String, pathB: String) -> Bool
}

extension FileSystemScanning {
  /// Default implementation assuming same-volume storage for test doubles.
  public func sameVolume(pathA: String, pathB: String) -> Bool {
    true
  }

  /// Default implementation forwarding progress-aware scans to `scanFolder(at:)`.
  public func scanFolder(
    at path: String,
    onProgress: (@Sendable (FolderScanProgress) -> Void)?,
    shouldStop: (@Sendable () -> Bool)?
  ) throws -> [FileSyncMetadata] {
    try scanFolder(at: path)
  }
}

/// Seam for inspecting running processes and sending POSIX signals.
public protocol ProcessInspecting: Sendable {
  /// Current user's UID used to scope per-user daemon and extension process matches.
  var currentUID: UInt32 { get }
  /// Returns a snapshot of running processes with their PIDs, uptimes, and commands.
  func listProcesses() throws -> [ProcessSnapshot]
  /// Sends a POSIX signal (for example, `SIGTERM`) to `pid`.
  func sendSignal(_ signal: Int32, to pid: Int32) throws
}

extension ProcessInspecting {
  /// Default UID derived from the current process via `Darwin.getuid()`.
  public var currentUID: UInt32 { Darwin.getuid() }
}

/// Seam for deterministic time reads and polling delays during tests.
public protocol ClockProviding: Sendable {
  /// Returns the current wall-clock timestamp.
  func now() -> Date
  /// Sleeps for `seconds` during a bounded polling loop.
  func sleep(seconds: Double)
}

/// Pluggable adapter for provider-specific diagnostics and lifecycle control.
public protocol ProviderAdapter: Sendable {
  /// Canonical provider identifier (for example, `google-drive`).
  var providerID: String { get }
  /// Human-readable provider name (for example, `Google Drive`).
  var displayName: String { get }
  /// macOS application name passed to AppleScript and `open -a`.
  var applicationName: String { get }
  /// FileProvider extension process name to match in process snapshots.
  var extensionProcessName: String { get }

  /// Reads provider-specific sync engine diagnostics, or returns `nil` if unavailable.
  func readEngineState() throws -> DriveEngineState?
  /// Reads leftover canceled upload files for this provider, or returns `nil` if unavailable.
  func readCanceledUploads() -> CanceledUploadsSummary?
}

extension ProviderAdapter {
  /// Default implementation for providers without a local canceled-uploads directory.
  public func readCanceledUploads() -> CanceledUploadsSummary? {
    nil
  }
}

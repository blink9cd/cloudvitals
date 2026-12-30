import Foundation

/// Snapshot of a single running process parsed from `ps`.
public struct ProcessSnapshot: Sendable, Equatable, Codable {
  /// Process identifier.
  public let pid: Int32
  /// Elapsed uptime in seconds.
  public let elapsedSeconds: Int
  /// Command path or executable name.
  public let command: String
  /// Percentage of CPU utilization reported by `ps` (`pcpu`).
  public let cpuPercent: Double
  /// Percentage of resident memory utilization reported by `ps` (`pmem`).
  public let memoryPercent: Double
  /// Real user ID reported by `ps` (`uid`), if available.
  public let uid: UInt32?

  /// Creates a process snapshot.
  public init(
    pid: Int32,
    elapsedSeconds: Int,
    command: String,
    cpuPercent: Double = 0.0,
    memoryPercent: Double = 0.0,
    uid: UInt32? = nil
  ) {
    self.pid = pid
    self.elapsedSeconds = elapsedSeconds
    self.command = command
    self.cpuPercent = cpuPercent
    self.memoryPercent = memoryPercent
    self.uid = uid
  }
}

/// PlugInKit registration status for one FileProvider extension.
public struct ExtensionStatus: Sendable, Equatable, Codable {
  /// Extension bundle identifier (for example, `com.google.drivefs.fpext`).
  public let id: String
  /// Whether the extension is currently enabled (`false` when prefixed with `-` in `pluginkit`).
  public let isEnabled: Bool

  /// Creates an extension registration status record.
  public init(id: String, isEnabled: Bool) {
    self.id = id
    self.isEnabled = isEnabled
  }
}

/// Parsed output of `fileproviderctl check -P -v`.
public struct SnapshotCheckResult: Sendable, Equatable, Codable {
  /// Number of files failing the `disk <-> FSSnapshot` check.
  public let diskToFSSnapshotFailedCount: Int
  /// Total files evaluated by the `disk <-> FSSnapshot` check.
  public let diskToFSSnapshotTotalCount: Int
  /// Number of files failing the `FSSnapshot <-> FPSnapshot` check.
  public let fsToFPSnapshotFailedCount: Int
  /// Total files evaluated by the `FSSnapshot <-> FPSnapshot` check.
  public let fsToFPSnapshotTotalCount: Int
  /// Paths flagged with `is_on_disk_but_not_in_FS_Snapshot`.
  public let onDiskNotInFSSnapshotPaths: [String]
  /// Paths flagged with `is_untracked_but_should_be`.
  public let untrackedShouldBePaths: [String]
  /// Whether the overall check reported success without mismatches.
  public let succeeded: Bool

  /// Creates a parsed snapshot check result.
  public init(
    diskToFSSnapshotFailedCount: Int,
    diskToFSSnapshotTotalCount: Int,
    fsToFPSnapshotFailedCount: Int = 0,
    fsToFPSnapshotTotalCount: Int = 0,
    onDiskNotInFSSnapshotPaths: [String] = [],
    untrackedShouldBePaths: [String] = [],
    succeeded: Bool
  ) {
    self.diskToFSSnapshotFailedCount = diskToFSSnapshotFailedCount
    self.diskToFSSnapshotTotalCount = diskToFSSnapshotTotalCount
    self.fsToFPSnapshotFailedCount = fsToFPSnapshotFailedCount
    self.fsToFPSnapshotTotalCount = fsToFPSnapshotTotalCount
    self.onDiskNotInFSSnapshotPaths = onDiskNotInFSSnapshotPaths
    self.untrackedShouldBePaths = untrackedShouldBePaths
    self.succeeded = succeeded
  }
}

/// A wedged or permanently deferred retry entry from `fileproviderctl dump`.
public struct StuckRetryItem: Sendable, Equatable, Codable {
  /// Item identifier or path fragment.
  public let identifier: String
  /// Reported failure reason (for example, `itemNotFound` or `retryDeferred`).
  public let reason: String
  /// Scheduled next retry value (for example, `never`).
  public let nextRetry: String
  /// Optional FileProvider domain identifier owning this retry entry.
  public let domainID: String?

  /// Creates a stuck retry entry.
  public init(identifier: String, reason: String, nextRetry: String, domainID: String? = nil) {
    self.identifier = identifier
    self.reason = reason
    self.nextRetry = nextRetry
    self.domainID = domainID
  }
}

/// Parsed summary of `fileproviderctl dump -l`.
public struct DumpSummary: Sendable, Equatable, Codable {
  /// Domains discovered in the dump output.
  public let domains: [DomainInfo]
  /// Aggregate active transfer progress across all domains, if present in the dump.
  public let transferProgress: TransferProgress?
  /// Per-domain active transfer progress keyed by domain identifier.
  public let domainTransferProgress: [String: TransferProgress]
  /// Stuck retry entries discovered in the dump.
  public let stuckRetries: [StuckRetryItem]

  /// Creates a parsed dump summary.
  public init(
    domains: [DomainInfo] = [],
    transferProgress: TransferProgress? = nil,
    domainTransferProgress: [String: TransferProgress] = [:],
    stuckRetries: [StuckRetryItem] = []
  ) {
    self.domains = domains
    self.transferProgress = transferProgress
    self.domainTransferProgress = domainTransferProgress
    self.stuckRetries = stuckRetries
  }
}

/// Parsed item state from `fileproviderctl evaluate`.
public struct EvaluatedItem: Sendable, Equatable, Codable {
  /// FileProvider item identifier.
  public let itemIdentifier: String
  /// Whether the item is uploaded.
  public let isUploaded: Bool
  /// Whether the item is currently uploading.
  public let isUploading: Bool

  /// Creates an evaluated item record.
  public init(itemIdentifier: String, isUploaded: Bool, isUploading: Bool) {
    self.itemIdentifier = itemIdentifier
    self.isUploaded = isUploaded
    self.isUploading = isUploading
  }
}

/// Sync engine status parsed from Google Drive's `drive_fs.txt` log.
public struct DriveEngineState: Sendable, Equatable, Codable {
  /// Number of queued sync operations.
  public let operationQueueSize: Int
  /// Number of active downloads.
  public let allDownloads: Int
  /// Whether local and remote change IDs are caught up.
  public let changeIDsUpToDate: Bool
  /// Largest local change ID recorded by DriveFS.
  public let largestLocalChangeID: Int64
  /// Whether DriveFS is actively fetching remote changes.
  public let fetchingChanges: Bool
  /// Recent error or warning lines (`ZE` / `ZW`) extracted from the log tail.
  public let recentErrors: [String]
  /// Whether numeric sync-engine activity counters were parsed (`false` for error-only fallback).
  public let hasActivityState: Bool

  /// Creates a Google Drive sync engine state snapshot.
  public init(
    operationQueueSize: Int,
    allDownloads: Int,
    changeIDsUpToDate: Bool,
    largestLocalChangeID: Int64,
    fetchingChanges: Bool,
    recentErrors: [String] = [],
    hasActivityState: Bool = true
  ) {
    self.operationQueueSize = operationQueueSize
    self.allDownloads = allDownloads
    self.changeIDsUpToDate = changeIDsUpToDate
    self.largestLocalChangeID = largestLocalChangeID
    self.fetchingChanges = fetchingChanges
    self.recentErrors = recentErrors
    self.hasActivityState = hasActivityState
  }
}

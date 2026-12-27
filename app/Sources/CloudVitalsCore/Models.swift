import Foundation
import MenubarKitCore

/// Severity level for a diagnostic finding or overall diagnostic report.
public enum Severity: String, Sendable, Equatable, Codable, CaseIterable {
  // Public API and CLI JSON case name ("ok") shared across callers.
  /// Healthy state with no issues detected.
  case ok  // swiftlint:disable:this identifier_name
  /// Non-fatal issue that warrants user attention.
  case warning
  /// Severe issue blocking or breaking synchronization.
  case error

  /// Corresponding menu-bar status indicator light.
  public var light: Light {
    switch self {
    case .ok: .good
    case .warning: .attention
    case .error: .failed
    }
  }

  /// Numeric priority where lower values indicate worse severity (`error` 0, `warning` 1, `ok` 2).
  public var rank: Int {
    switch self {
    case .error: 0
    case .warning: 1
    case .ok: 2
    }
  }
}

/// Machine-readable identifier for a diagnostic finding.
public enum FindingCode: String, Sendable, Equatable, Codable, CaseIterable {
  /// `fseventsd` restarted more recently than `fileproviderd`, likely breaking event delivery.
  case staleFSEvents
  /// `fileproviderctl check` reported `disk <-> FSSnapshot` or `FSSnapshot <-> FPSnapshot` drift.
  case snapshotDrift
  /// Local files sit on disk with `isUploaded == false` and `isUploading == false`.
  case untrackedFiles
  /// Retry table contains wedged entries (`next:'never'`, `excludedFromSync`, or `itemNotFound`).
  case stuckRetry
  /// A registered FileProvider extension or provider application is not running.
  case providerOffline
  /// Provider is actively uploading or downloading files.
  case providerSyncActive
  /// `fileproviderd` or a FileProvider extension is consuming excessive CPU.
  case highCPU
  /// A third-party FileProvider extension is disabled in PlugInKit.
  case disabledExtension
  /// All diagnostic probes completed cleanly with no issues found.
  case healthy
}

/// A single finding emitted by the diagnostic rules engine.
public struct DiagnosticFinding: Sendable, Equatable, Codable, Identifiable {
  /// Stable identifier for deduplication and acknowledgment tracking.
  public let id: String
  /// Machine-readable finding code.
  public let code: FindingCode
  /// Severity level of the finding.
  public let severity: Severity
  /// Short human-readable summary.
  public let title: String
  /// Plain-English explanation of what was observed and why it matters.
  public let detail: String
  /// Optional domain identifier associated with this finding.
  public let domainID: String?
  /// Optional recommended repair action to resolve this finding.
  public let recommendedAction: RepairAction?
  /// Optional copyable CLI command for resolving or inspecting this finding.
  public let cliCommand: String?

  /// Creates a diagnostic finding.
  public init(
    id: String,
    code: FindingCode,
    severity: Severity,
    title: String,
    detail: String,
    domainID: String? = nil,
    recommendedAction: RepairAction? = nil,
    cliCommand: String? = nil
  ) {
    self.id = id
    self.code = code
    self.severity = severity
    self.title = title
    self.detail = detail
    self.domainID = domainID
    self.recommendedAction = recommendedAction
    self.cliCommand = cliCommand
  }

  /// Converts a non-`ok` finding into a `MenubarKitCore.Problem`; returns `nil` when `.ok`.
  public var problem: Problem? {
    guard severity != .ok else { return nil }
    return Problem(id: id, cause: code.rawValue, light: severity.light)
  }
}

/// Metadata describing one discovered FileProvider domain under `~/Library/CloudStorage`.
public struct DomainInfo: Sendable, Equatable, Codable, Identifiable {
  /// Provider domain identifier (for example, `com.google.drivefs.fpext`).
  public let id: String
  /// User-facing display name for the domain mount.
  public let displayName: String
  /// Mount path on disk.
  public let mountPath: String
  /// Process ID of the FileProvider extension, if currently running.
  public let extensionPID: Int32?
  /// Active FSEvents stream UUID reported by `fileproviderctl dump`, if available.
  public let fsEventUUID: String?
  /// Active FSEvents stream ID reported by `fileproviderctl dump`, if available.
  public let fsEventStreamID: UInt64?

  /// Creates a FileProvider domain record.
  public init(
    id: String,
    displayName: String,
    mountPath: String,
    extensionPID: Int32? = nil,
    fsEventUUID: String? = nil,
    fsEventStreamID: UInt64? = nil
  ) {
    self.id = id
    self.displayName = displayName
    self.mountPath = mountPath
    self.extensionPID = extensionPID
    self.fsEventUUID = fsEventUUID
    self.fsEventStreamID = fsEventStreamID
  }
}

/// Active byte-transfer progress reported by `fileproviderctl dump`.
public struct TransferProgress: Sendable, Equatable, Codable {
  /// Bytes transferred so far.
  public let completedBytes: Int64
  /// Total bytes scheduled for transfer.
  public let totalBytes: Int64
  /// Number of active `fs->fp` or `fp->fs` transfer jobs.
  public let activeJobCount: Int

  /// Creates a transfer progress snapshot.
  public init(completedBytes: Int64, totalBytes: Int64, activeJobCount: Int) {
    self.completedBytes = completedBytes
    self.totalBytes = totalBytes
    self.activeJobCount = activeJobCount
  }

  /// Fraction of bytes completed clamped to `0.0...1.0`; returns `0.0` when `totalBytes <= 0`.
  public var fractionCompleted: Double {
    guard totalBytes > 0 else { return 0.0 }
    let ratio = Double(completedBytes) / Double(totalBytes)
    return min(1.0, max(0.0, ratio))
  }
}

/// Cloud synchronization metadata for a single filesystem entry read via `URLResourceKey`.
public struct FileSyncMetadata: Sendable, Equatable, Codable {
  /// Path relative to the scanned root directory.
  public let relativePath: String
  /// Whether the entry is a directory.
  public let isDirectory: Bool
  /// File size in bytes (`0` for directories or unavailable sizes).
  public let fileSize: Int64
  /// Allocated bytes on local disk (`0` for dataless cloud-only placeholders).
  public let allocatedBytes: Int64
  /// Whether the item is uploaded to the cloud provider.
  public let isUploaded: Bool
  /// Whether the item is currently uploading.
  public let isUploading: Bool
  /// Whether the item is excluded from synchronization.
  public let isExcludedFromSync: Bool
  /// Description of any uploading error reported on the item.
  public let uploadingError: String?

  /// Creates a file sync metadata snapshot.
  public init(
    relativePath: String,
    isDirectory: Bool,
    fileSize: Int64,
    allocatedBytes: Int64? = nil,
    isUploaded: Bool,
    isUploading: Bool,
    isExcludedFromSync: Bool,
    uploadingError: String? = nil
  ) {
    self.relativePath = relativePath
    self.isDirectory = isDirectory
    self.fileSize = fileSize
    self.allocatedBytes = allocatedBytes ?? fileSize
    self.isUploaded = isUploaded
    self.isUploading = isUploading
    self.isExcludedFromSync = isExcludedFromSync
    self.uploadingError = uploadingError
  }
}

/// Aggregated synchronization counts and byte totals for one top-level subfolder.
public struct SubfolderSummary: Sendable, Equatable, Codable, Identifiable {
  /// Stable identifier matching `name`.
  public var id: String { name }
  /// Top-level subfolder name (or `"(root)"` for files directly in the root).
  public let name: String
  /// Number of uploaded files.
  public let uploadedCount: Int
  /// Number of files currently uploading.
  public let uploadingCount: Int
  /// Number of untracked local files (`!isUploaded && !isUploading && !isExcludedFromSync`).
  public let untrackedCount: Int
  /// Number of files excluded from synchronization.
  public let excludedCount: Int
  /// Number of files reporting an uploading error.
  public let errorCount: Int
  /// Total size in bytes across all files in this subfolder.
  public let totalBytes: Int64
  /// Total size in bytes of untracked files in this subfolder.
  public let untrackedBytes: Int64
  /// Total allocated bytes stored on local disk in this subfolder.
  public let allocatedBytes: Int64

  /// Bytes stored cloud-only (dataless) without consuming local disk space.
  public var cloudOnlyBytes: Int64 { max(0, totalBytes - allocatedBytes) }

  /// Creates a subfolder sync summary.
  public init(
    name: String,
    uploadedCount: Int,
    uploadingCount: Int,
    untrackedCount: Int,
    excludedCount: Int,
    errorCount: Int,
    totalBytes: Int64,
    untrackedBytes: Int64,
    allocatedBytes: Int64? = nil
  ) {
    self.name = name
    self.uploadedCount = uploadedCount
    self.uploadingCount = uploadingCount
    self.untrackedCount = untrackedCount
    self.excludedCount = excludedCount
    self.errorCount = errorCount
    self.totalBytes = totalBytes
    self.untrackedBytes = untrackedBytes
    self.allocatedBytes = allocatedBytes ?? totalBytes
  }
}

/// Complete folder synchronization status report produced by `FolderStatusAggregator`.
public struct FolderSyncReport: Sendable, Equatable, Codable {
  /// Scanned root directory path.
  public let rootPath: String
  /// Total number of non-directory files scanned.
  public let totalFiles: Int
  /// Total uploaded files.
  public let uploadedCount: Int
  /// Total uploading files.
  public let uploadingCount: Int
  /// Total untracked files.
  public let untrackedCount: Int
  /// Total excluded files.
  public let excludedCount: Int
  /// Total files with upload errors.
  public let errorCount: Int
  /// Total bytes across all scanned files.
  public let totalBytes: Int64
  /// Total bytes across untracked files.
  public let untrackedBytes: Int64
  /// Total allocated bytes stored on local disk across all scanned files.
  public let allocatedBytes: Int64
  /// Per-top-level-subfolder breakdown.
  public let subfolders: [SubfolderSummary]
  /// Capped list of sample untracked relative paths.
  public let sampleUntrackedPaths: [String]
  /// Capped list of sample errored relative paths.
  public let sampleErrorPaths: [String]
  /// Optional live transfer progress from `fileproviderctl dump`.
  public let transferProgress: TransferProgress?

  /// Bytes stored cloud-only (dataless) without consuming local disk space.
  public var cloudOnlyBytes: Int64 { max(0, totalBytes - allocatedBytes) }

  /// Creates a folder synchronization status report.
  public init(
    rootPath: String,
    totalFiles: Int,
    uploadedCount: Int,
    uploadingCount: Int,
    untrackedCount: Int,
    excludedCount: Int,
    errorCount: Int,
    totalBytes: Int64,
    untrackedBytes: Int64,
    allocatedBytes: Int64? = nil,
    subfolders: [SubfolderSummary],
    sampleUntrackedPaths: [String],
    sampleErrorPaths: [String],
    transferProgress: TransferProgress? = nil
  ) {
    self.rootPath = rootPath
    self.totalFiles = totalFiles
    self.uploadedCount = uploadedCount
    self.uploadingCount = uploadingCount
    self.untrackedCount = untrackedCount
    self.excludedCount = excludedCount
    self.errorCount = errorCount
    self.totalBytes = totalBytes
    self.untrackedBytes = untrackedBytes
    self.allocatedBytes = allocatedBytes ?? totalBytes
    self.subfolders = subfolders
    self.sampleUntrackedPaths = sampleUntrackedPaths
    self.sampleErrorPaths = sampleErrorPaths
    self.transferProgress = transferProgress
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

  /// Creates a Google Drive sync engine state snapshot.
  public init(
    operationQueueSize: Int,
    allDownloads: Int,
    changeIDsUpToDate: Bool,
    largestLocalChangeID: Int64,
    fetchingChanges: Bool,
    recentErrors: [String] = []
  ) {
    self.operationQueueSize = operationQueueSize
    self.allDownloads = allDownloads
    self.changeIDsUpToDate = changeIDsUpToDate
    self.largestLocalChangeID = largestLocalChangeID
    self.fetchingChanges = fetchingChanges
    self.recentErrors = recentErrors
  }
}

/// Combined diagnostic report produced by `DiagnosticsEngine.evaluate`.
public struct DiagnosticReport: Sendable, Equatable, Codable {
  /// Worst severity across all findings.
  public let overallSeverity: Severity
  /// Discovered FileProvider domains.
  public let domains: [DomainInfo]
  /// Diagnostic findings sorted by severity.
  public let findings: [DiagnosticFinding]
  /// Live transfer progress, if available.
  public let transferProgress: TransferProgress?
  /// Optional provider-specific sync engine state.
  public let driveState: DriveEngineState?

  /// Creates a diagnostic report.
  public init(
    overallSeverity: Severity,
    domains: [DomainInfo],
    findings: [DiagnosticFinding],
    transferProgress: TransferProgress? = nil,
    driveState: DriveEngineState? = nil
  ) {
    self.overallSeverity = overallSeverity
    self.domains = domains
    self.findings = findings
    self.transferProgress = transferProgress
    self.driveState = driveState
  }

  /// Menu-bar status light for this report, showing `.finding` (blue) when healthy and syncing.
  public var light: Light {
    if overallSeverity == .ok, (transferProgress?.activeJobCount ?? 0) > 0 {
      return .finding
    }
    return overallSeverity.light
  }
}

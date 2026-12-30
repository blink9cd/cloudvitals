import Foundation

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

/// One leftover user file discovered inside Google Drive's `DriveFS/canceled_uploads` directory.
public struct CanceledUploadItem: Sendable, Equatable, Codable, Identifiable {
  /// Stable identifier matching `fullPath`.
  public var id: String { fullPath }
  /// Base filename on disk.
  public let fileName: String
  /// Standardized absolute path to the leftover file.
  public let fullPath: String
  /// File size in bytes.
  public let sizeBytes: Int64
  /// Account subdirectory name under `canceled_uploads`, or empty if directly inside the root.
  public let accountDirectory: String

  /// Creates a canceled upload item record.
  public init(
    fileName: String,
    fullPath: String,
    sizeBytes: Int64,
    accountDirectory: String
  ) {
    self.fileName = fileName
    self.fullPath = fullPath
    self.sizeBytes = sizeBytes
    self.accountDirectory = accountDirectory
  }
}

/// Summary of leftover files found under Google Drive's `DriveFS/canceled_uploads` directory.
public struct CanceledUploadsSummary: Sendable, Equatable, Codable {
  /// Leftover user files sorted by `sizeBytes` descending, then `fullPath` ascending.
  public let items: [CanceledUploadItem]
  /// Combined size in bytes across `items`.
  public let totalBytes: Int64
  /// Standardized path to the scanned `canceled_uploads` directory.
  public let rootPath: String

  /// Creates a canceled uploads summary.
  public init(items: [CanceledUploadItem], totalBytes: Int64, rootPath: String) {
    self.items = items
    self.totalBytes = totalBytes
    self.rootPath = rootPath
  }
}

/// High-level availability state of an installed cloud storage provider on this Mac.
public enum ProviderInstallState: String, Sendable, Equatable, Codable {
  /// Mounted and active (running FileProvider extension or active Mobile Documents directory).
  case active
  /// Mounted in CloudStorage, but no running FileProvider extension process was detected.
  case offline
  /// Third-party FileProvider extension is disabled in PlugInKit / System Settings.
  case disabled
  /// Third-party FileProvider extension is enabled, but no folder is mounted in CloudStorage.
  case notConfigured
}

/// Summary of one cloud storage provider discovered on this Mac (mounted, iCloud, or PlugInKit).
public struct InstalledProviderStatus: Sendable, Equatable, Codable, Identifiable {
  /// Stable identifier (domain ID, PlugInKit extension ID, or iCloud Drive extension ID).
  public let id: String
  /// User-facing provider display name.
  public let displayName: String
  /// Current installation and mount state.
  public let state: ProviderInstallState
  /// Concise human-readable status detail.
  public let detail: String
  /// Inspectable local folder path on disk, if mounted or present.
  public let folderPath: String?
  /// Optional matching registered `ProviderAdapter.providerID` (for example, `google-drive`).
  public let providerID: String?

  /// Creates an installed provider status record.
  public init(
    id: String,
    displayName: String,
    state: ProviderInstallState,
    detail: String,
    folderPath: String? = nil,
    providerID: String? = nil
  ) {
    self.id = id
    self.displayName = displayName
    self.state = state
    self.detail = detail
    self.folderPath = folderPath
    self.providerID = providerID
  }
}

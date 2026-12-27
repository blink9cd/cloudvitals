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

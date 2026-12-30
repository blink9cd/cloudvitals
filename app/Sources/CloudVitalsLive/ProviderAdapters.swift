import CloudVitalsCore
import Foundation

/// Microsoft OneDrive FileProvider adapter for process discovery and provider restarts.
public struct OneDriveAdapter: ProviderAdapter {
  /// Canonical provider identifier.
  public let providerID: String = "onedrive"
  /// Human-readable provider name.
  public let displayName: String = "OneDrive"
  /// macOS application name passed to AppleScript and `open -a`.
  public let applicationName: String = "OneDrive"
  /// FileProvider extension process name matched in process snapshots.
  public let extensionProcessName: String = "OneDriveFileProvider"

  /// Creates a OneDrive provider adapter.
  public init() {}

  /// OneDrive does not expose a structured local sync-engine log; returns `nil`.
  public func readEngineState() throws -> DriveEngineState? {
    nil
  }
}

/// Dropbox FileProvider adapter for process discovery and provider restarts.
public struct DropboxAdapter: ProviderAdapter {
  /// Canonical provider identifier.
  public let providerID: String = "dropbox"
  /// Human-readable provider name.
  public let displayName: String = "Dropbox"
  /// macOS application name passed to AppleScript and `open -a`.
  public let applicationName: String = "Dropbox"
  /// FileProvider extension process name matched in process snapshots.
  public let extensionProcessName: String = "DropboxFileProvider"

  /// Creates a Dropbox provider adapter.
  public init() {}

  /// Dropbox does not expose a structured local sync-engine log; returns `nil`.
  public func readEngineState() throws -> DriveEngineState? {
    nil
  }
}

extension CloudVitalsService {
  func matchingAdapters(for providerID: String?) -> [any ProviderAdapter] {
    if let providerID, !providerID.isEmpty {
      let needle = providerID.lowercased()
      return adapters.filter { $0.providerID.lowercased() == needle }
    }
    return adapters
  }

  func readProviderEngineState(providerID: String?) -> DriveEngineState? {
    for adapter in matchingAdapters(for: providerID) {
      if let state = try? adapter.readEngineState() {
        return state
      }
    }
    return nil
  }

  func readCanceledUploads(providerID: String?) -> CanceledUploadsSummary? {
    for adapter in matchingAdapters(for: providerID) {
      if let summary = adapter.readCanceledUploads() {
        return summary
      }
    }
    return nil
  }
}

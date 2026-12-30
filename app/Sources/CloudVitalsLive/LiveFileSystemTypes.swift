// Error types and progress accumulator for LiveFileSystemScanner.
import CloudVitalsCore
import Foundation

/// Errors thrown by `LiveFileSystemScanner` when host filesystem operations fail.
public enum LiveFileSystemError: Error, LocalizedError, Sendable, Equatable,
  CustomStringConvertible
{
  /// Target path does not exist or is not a readable directory.
  case unreadableDirectory(String)
  /// Available disk capacity could not be queried for the given path.
  case unavailableCapacity(String)
  /// Both `Darwin.clonefile` and `/bin/cp -c -R` fallback failed.
  case cloneFailed(source: String, destination: String, detail: String)
  /// Refused to reuse a directory path that already exists.
  case directoryAlreadyExists(String)
  /// Refused to operate on a symbolic link.
  case symlinkNotAllowed(String)
  /// Refused to evict an item that is not verified as uploaded.
  case itemNotUploaded(String)
  /// Folder scan was stopped early by the caller.
  case scanStopped

  /// Human-readable description of the filesystem error.
  public var description: String {
    switch self {
    case .unreadableDirectory(let path):
      return "Directory does not exist or cannot be enumerated: \(path)"
    case .unavailableCapacity(let path):
      return "Unable to determine available volume capacity for: \(path)"
    case .cloneFailed(let source, let destination, let detail):
      return "APFS clone failed from '\(source)' to '\(destination)': \(detail)"
    case .directoryAlreadyExists(let path):
      return "Directory already exists at: \(path)"
    case .symlinkNotAllowed(let path):
      return "Refused to operate on symbolic link: \(path)"
    case .itemNotUploaded(let path):
      return "Refused to evict item that is not verified as uploaded: \(path)"
    case .scanStopped:
      return "Folder scan was stopped."
    }
  }

  /// Localized error description matching `description`.
  public var errorDescription: String? { description }
}

/// Internal throttled progress and cooperative stop tracker for directory walks.
struct WalkProgressState {
  private static let reportStride = 100
  let onProgress: (@Sendable (FolderScanProgress) -> Void)?
  let shouldStop: (@Sendable () -> Bool)?
  var filesScanned = 0
  var foldersScanned = 0
  var bytesScanned: Int64 = 0
  var currentFolder = ""
  var entriesSinceReport = 0

  mutating func checkStop() throws {
    if shouldStop?() == true {
      throw LiveFileSystemError.scanStopped
    }
  }

  mutating func enterFolder(_ relativePath: String) {
    currentFolder = relativePath
    emitNow()
  }

  mutating func record(_ meta: FileSyncMetadata) {
    if meta.isDirectory {
      foldersScanned += 1
    } else {
      filesScanned += 1
      bytesScanned += meta.fileSize
    }
    entriesSinceReport += 1
    if entriesSinceReport >= Self.reportStride {
      emitNow()
    }
  }

  mutating func emitFinal() {
    emitNow()
  }

  private mutating func emitNow() {
    entriesSinceReport = 0
    onProgress?(
      FolderScanProgress(
        filesScanned: filesScanned,
        foldersScanned: foldersScanned,
        bytesScanned: bytesScanned,
        currentFolder: currentFolder
      )
    )
  }
}

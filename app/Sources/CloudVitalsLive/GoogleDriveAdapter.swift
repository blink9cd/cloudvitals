import CloudVitalsCore
import Darwin
import Foundation

/// Google Drive for Desktop adapter reading sync engine telemetry from `drive_fs.txt`.
public struct GoogleDriveAdapter: ProviderAdapter {
  private static let relativeLogPath =
    "Library/Application Support/Google/DriveFS/Logs/drive_fs.txt"
  private static let defaultTailByteLimit: UInt64 = 131_072

  /// Canonical provider identifier.
  public let providerID: String = "google-drive"
  /// Human-readable provider name.
  public let displayName: String = "Google Drive"
  /// macOS application name passed to AppleScript and `open -a`.
  public let applicationName: String = "Google Drive"
  /// FileProvider extension process name matched in process snapshots.
  public let extensionProcessName: String = "DFSFileProviderExtension"

  private let logFilePath: String
  private let tailByteLimit: UInt64

  /// Creates a Google Drive adapter deriving the log path from `homeDirectory` (or current user's home).
  public init(homeDirectory: String? = nil, tailByteLimit: UInt64 = 131_072) {
    let resolvedHome: String
    if let homeDirectory {
      resolvedHome = URL(fileURLWithPath: homeDirectory).standardizedFileURL.path
    } else {
      resolvedHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }
    self.logFilePath =
      URL(fileURLWithPath: resolvedHome)
      .appendingPathComponent(Self.relativeLogPath)
      .standardizedFileURL.path
    self.tailByteLimit = max(1_024, tailByteLimit)
  }

  /// Reads the tail of `drive_fs.txt` safely (`O_NOFOLLOW`) and parses the most recent sync engine state.
  public func readEngineState() throws -> DriveEngineState? {
    let fileDescriptor = Darwin.open(logFilePath, O_RDONLY | O_NOFOLLOW)
    guard fileDescriptor >= 0 else {
      let code = errno
      if code == ENOENT || code == ELOOP {
        return nil
      }
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
    let handle = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
    defer { try? handle.close() }

    let fileSize = try handle.seekToEnd()
    let offset = fileSize > tailByteLimit ? (fileSize - tailByteLimit) : 0
    try handle.seek(toOffset: offset)
    let rawData = try handle.readToEnd() ?? Data()
    let data: Data
    if offset > 0, let newlineIndex = rawData.firstIndex(of: 0x0A) {
      data = rawData.suffix(from: rawData.index(after: newlineIndex))
    } else {
      data = rawData
    }
    // Lossy UTF-8 decoding preserves the log tail when seeking mid-codepoint.
    // swiftlint:disable:next optional_data_string_conversion
    let logTail = String(decoding: data, as: UTF8.self)
    return GoogleDriveLogParser.parseSyncEngineState(logTail)
  }
}

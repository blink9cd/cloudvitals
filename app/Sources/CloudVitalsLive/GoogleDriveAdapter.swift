import CloudVitalsCore
import Darwin
import Foundation

/// Google Drive for Desktop adapter reading sync engine telemetry from `drive_fs.txt`.
public struct GoogleDriveAdapter: ProviderAdapter {
  private static let relativeLogPath =
    "Library/Application Support/Google/DriveFS/Logs/drive_fs.txt"
  private static let relativeCanceledUploadsPath =
    "Library/Application Support/Google/DriveFS/canceled_uploads"
  private static let defaultTailByteLimit: UInt64 = 131_072
  private static let maxCanceledUploadItems = 200
  private static let maxCanceledUploadDepth = 4
  private static let skippedCanceledUploadFiles: Set<String> = [
    "cancel_upload_data.txt",
    ".DS_Store",
  ]

  /// Canonical provider identifier.
  public let providerID: String = "google-drive"
  /// Human-readable provider name.
  public let displayName: String = "Google Drive"
  /// macOS application name passed to AppleScript and `open -a`.
  public let applicationName: String = "Google Drive"
  /// FileProvider extension process name matched in process snapshots.
  public let extensionProcessName: String = "DFSFileProviderExtension"

  private let logFilePath: String
  private let canceledUploadsDirectory: String
  private let tailByteLimit: UInt64

  /// Creates a Google Drive adapter deriving paths from `homeDirectory` (or current user's home).
  public init(
    homeDirectory: String? = nil,
    tailByteLimit: UInt64 = 131_072,
    canceledUploadsDirectory: String? = nil
  ) {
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
    if let canceledUploadsDirectory {
      self.canceledUploadsDirectory =
        URL(fileURLWithPath: canceledUploadsDirectory).standardizedFileURL.path
    } else {
      self.canceledUploadsDirectory =
        URL(fileURLWithPath: resolvedHome)
        .appendingPathComponent(Self.relativeCanceledUploadsPath)
        .standardizedFileURL.path
    }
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
    let maxReadBytes = Int(min(tailByteLimit, UInt64(Int.max)))
    let rawData = try handle.read(upToCount: maxReadBytes) ?? Data()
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

  /// Safely scans `DriveFS/canceled_uploads` (read-only, no-follow, max depth 4, capped at 200 items).
  public func readCanceledUploads() -> CanceledUploadsSummary? {
    var items: [CanceledUploadItem] = []
    scanCanceledDirectory(
      at: canceledUploadsDirectory,
      accountDirectory: "",
      depth: 0,
      into: &items
    )
    guard !items.isEmpty else { return nil }
    items.sort { lhs, rhs in
      if lhs.sizeBytes != rhs.sizeBytes {
        return lhs.sizeBytes > rhs.sizeBytes
      }
      return lhs.fullPath < rhs.fullPath
    }
    let totalBytes = items.reduce(Int64(0)) { total, item in
      let (sum, overflow) = total.addingReportingOverflow(item.sizeBytes)
      return overflow ? Int64.max : sum
    }
    return CanceledUploadsSummary(
      items: items,
      totalBytes: totalBytes,
      rootPath: canceledUploadsDirectory
    )
  }

  private func scanCanceledDirectory(
    at directoryPath: String,
    accountDirectory: String,
    depth: Int,
    into items: inout [CanceledUploadItem]
  ) {
    guard items.count < Self.maxCanceledUploadItems else { return }
    let fileDescriptor = Darwin.open(directoryPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fileDescriptor >= 0 else { return }
    guard let dirPointer = Darwin.fdopendir(fileDescriptor) else {
      Darwin.close(fileDescriptor)
      return
    }
    defer { Darwin.closedir(dirPointer) }

    while items.count < Self.maxCanceledUploadItems, let entry = Darwin.readdir(dirPointer) {
      let name = Self.entryName(from: entry)
      processCanceledEntry(
        name: name,
        in: directoryPath,
        accountDirectory: accountDirectory,
        depth: depth,
        into: &items
      )
    }
  }

  private func processCanceledEntry(
    name: String,
    in directoryPath: String,
    accountDirectory: String,
    depth: Int,
    into items: inout [CanceledUploadItem]
  ) {
    guard name != ".", name != ".." else { return }
    let fullPath =
      URL(fileURLWithPath: directoryPath)
      .appendingPathComponent(name)
      .standardizedFileURL.path
    var fileStat = stat()
    guard Darwin.lstat(fullPath, &fileStat) == 0 else { return }
    let modeType = fileStat.st_mode & S_IFMT
    if modeType == S_IFDIR {
      if depth < Self.maxCanceledUploadDepth && !name.hasPrefix(".") {
        let nextAccount = depth == 0 ? name : accountDirectory
        scanCanceledDirectory(
          at: fullPath,
          accountDirectory: nextAccount,
          depth: depth + 1,
          into: &items
        )
      }
      return
    }
    guard modeType == S_IFREG else { return }
    guard !name.hasPrefix("."), !Self.skippedCanceledUploadFiles.contains(name) else { return }
    items.append(
      CanceledUploadItem(
        fileName: name,
        fullPath: fullPath,
        sizeBytes: max(0, Int64(fileStat.st_size)),
        accountDirectory: accountDirectory
      )
    )
  }

  private static func entryName(from entry: UnsafeMutablePointer<dirent>) -> String {
    let capacity = MemoryLayout.size(ofValue: entry.pointee.d_name)
    return withUnsafePointer(to: &entry.pointee.d_name) { namePtr in
      namePtr.withMemoryRebound(to: CChar.self, capacity: capacity) { cString in
        String(cString: cString)
      }
    }
  }
}

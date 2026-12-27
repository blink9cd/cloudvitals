import CloudVitalsCore
import Darwin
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
    }
  }

  /// Localized error description matching `description`.
  public var errorDescription: String? { description }
}

/// Live macOS filesystem scanner reading `URLResourceKey` metadata and cloning via APFS.
public struct LiveFileSystemScanner: FileSystemScanning {
  private static let cloneTimeoutSeconds: Double = 120.0
  private static let metadataKeys: [URLResourceKey] = [
    .isDirectoryKey,
    .fileSizeKey,
    .totalFileAllocatedSizeKey,
    .ubiquitousItemIsUploadedKey,
    .ubiquitousItemIsUploadingKey,
    .ubiquitousItemIsExcludedFromSyncKey,
    .ubiquitousItemUploadingErrorKey,
    .ubiquitousItemDownloadingStatusKey,
  ]
  private static let metadataKeySet: Set<URLResourceKey> = Set(metadataKeys)

  /// Runtime-derived path to the current user's home directory.
  public let homeDirectory: String
  /// Runtime-derived path to `~/Library/CloudStorage`.
  public let cloudStorageRoot: String

  private let runner: any ProcessRunning

  /// Creates a live filesystem scanner rooted at `homeDirectory` (defaults to current user's home).
  public init(
    homeDirectory: String? = nil,
    runner: any ProcessRunning = LiveCommandRunner()
  ) {
    let resolvedHome: String
    if let homeDirectory {
      resolvedHome = URL(fileURLWithPath: homeDirectory).standardizedFileURL.path
    } else {
      resolvedHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }
    self.homeDirectory = resolvedHome
    self.cloudStorageRoot =
      URL(fileURLWithPath: resolvedHome)
      .appendingPathComponent("Library/CloudStorage", isDirectory: true)
      .standardizedFileURL.path
    self.runner = runner
  }

  /// Lists top-level domain mount directories inside `cloudStorageRoot`.
  public func listDomainMounts() throws -> [String] {
    let manager = FileManager.default
    var isDir: ObjCBool = false
    guard manager.fileExists(atPath: cloudStorageRoot, isDirectory: &isDir), isDir.boolValue else {
      return []
    }
    let rootURL = URL(fileURLWithPath: cloudStorageRoot, isDirectory: true)
    let children = try manager.contentsOfDirectory(
      at: rootURL,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    )
    return children.compactMap { url -> String? in
      let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
      guard values?.isDirectory == true else { return nil }
      return url.standardizedFileURL.path
    }.sorted()
  }

  /// Scans `path` using POSIX `readdir` and `URLResourceKey` without materializing dataless files.
  ///
  /// Uses `opendir`/`readdir` instead of `FileManager.enumerator` because Foundation silently hides
  /// stray AppleDouble (`._*`) files on macOS.
  public func scanFolder(at path: String) throws -> [FileSyncMetadata] {
    let manager = FileManager.default
    var isDir: ObjCBool = false
    let rootURL = URL(fileURLWithPath: path).standardizedFileURL
    guard manager.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
      throw LiveFileSystemError.unreadableDirectory(path)
    }

    var results: [FileSyncMetadata] = []
    try walkDirectory(dirURL: rootURL, relativePrefix: "", into: &results)
    return results
  }

  /// Reads cloud sync metadata for a single filesystem entry without opening its contents.
  public func itemMetadata(at path: String) throws -> FileSyncMetadata {
    let url = URL(fileURLWithPath: path).standardizedFileURL
    let values = try url.resourceValues(forKeys: Self.metadataKeySet)
    return makeMetadata(relativePath: url.lastPathComponent, from: values)
  }

  /// Returns available volume capacity in bytes for `path`.
  public func availableCapacityBytes(at path: String) throws -> Int64 {
    let url = URL(fileURLWithPath: path).standardizedFileURL
    let values = try url.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey,
      .volumeAvailableCapacityKey,
    ])
    if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
      return important
    }
    if let available = values.volumeAvailableCapacity, available > 0 {
      return Int64(available)
    }
    if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
      let freeSize = (attrs[.systemFreeSize] as? NSNumber)?.int64Value,
      freeSize > 0
    {
      return freeSize
    }
    throw LiveFileSystemError.unavailableCapacity(path)
  }

  /// Moves an item from `sourcePath` to `destinationPath`.
  public func moveItem(from sourcePath: String, to destinationPath: String) throws {
    try FileManager.default.moveItem(atPath: sourcePath, toPath: destinationPath)
  }

  /// Performs an APFS copy-on-write clone via `Darwin.clonefile` with `/bin/cp -c -R` fallback.
  public func cloneItem(from sourcePath: String, to destinationPath: String) throws {
    if Darwin.clonefile(sourcePath, destinationPath, UInt32(CLONE_NOFOLLOW)) == 0 {
      return
    }
    let cloneErrorCode = errno
    let result = try runner.run(
      executable: "/bin/cp",
      arguments: ["-c", "-R", "--", sourcePath, destinationPath],
      timeoutSeconds: Self.cloneTimeoutSeconds
    )
    guard result.exitCode == 0 && !result.timedOut else {
      let reason =
        result.timedOut
        ? "cp -c -R timed out (clonefile errno \(cloneErrorCode))"
        : "\(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) (clonefile errno \(cloneErrorCode))"
      throw LiveFileSystemError.cloneFailed(
        source: sourcePath,
        destination: destinationPath,
        detail: reason
      )
    }
  }

  /// Creates a new `0o700` directory exclusively at `path`, refusing if it already exists.
  public func createDirectory(at path: String) throws {
    let manager = FileManager.default
    var isDir: ObjCBool = false
    if manager.fileExists(atPath: path, isDirectory: &isDir) {
      throw LiveFileSystemError.directoryAlreadyExists(path)
    }
    let parentURL = URL(fileURLWithPath: path).deletingLastPathComponent()
    if !manager.fileExists(atPath: parentURL.path) {
      try manager.createDirectory(at: parentURL, withIntermediateDirectories: true)
    }
    try manager.createDirectory(
      atPath: path,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
    )
  }

  /// Removes the file or directory at `path`.
  public func removeItem(at path: String) throws {
    try FileManager.default.removeItem(atPath: path)
  }

  /// Evicts the local copy of a verified-uploaded file, rejecting symlinks and unsafe items.
  public func evictItem(at path: String) throws {
    let attrs = try FileManager.default.attributesOfItem(atPath: path)
    if (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
      throw LiveFileSystemError.symlinkNotAllowed(path)
    }
    let meta = try itemMetadata(at: path)
    guard meta.isSafeToEvict else {
      throw LiveFileSystemError.itemNotUploaded(path)
    }
    try FileManager.default.evictUbiquitousItem(at: URL(fileURLWithPath: path))
  }

  /// Returns whether a file or directory currently exists at `path`.
  public func fileExists(at path: String) -> Bool {
    FileManager.default.fileExists(atPath: path)
  }

  /// Returns whether `pathA` and `pathB` reside on the same filesystem volume (`st_dev`).
  public func sameVolume(pathA: String, pathB: String) -> Bool {
    var statA = Darwin.stat()
    var statB = Darwin.stat()
    guard stat(pathA, &statA) == 0, stat(pathB, &statB) == 0 else {
      return false
    }
    return statA.st_dev == statB.st_dev
  }
}

extension LiveFileSystemScanner {
  private func readDirectoryEntries(at dirURL: URL) throws -> [String] {
    let dirFD = Darwin.open(dirURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard dirFD >= 0 else {
      throw LiveFileSystemError.unreadableDirectory(dirURL.path)
    }
    guard let dir = Darwin.fdopendir(dirFD) else {
      _ = Darwin.close(dirFD)
      throw LiveFileSystemError.unreadableDirectory(dirURL.path)
    }
    defer { Darwin.closedir(dir) }

    var childNames: [String] = []
    while let entry = Darwin.readdir(dir) {
      let nameCapacity = MemoryLayout.size(ofValue: entry.pointee.d_name)
      let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: nameCapacity) { String(cString: $0) }
      }
      if name == "." || name == ".." { continue }
      if name.hasPrefix(".") && !name.hasPrefix("._") { continue }
      childNames.append(name)
    }
    return childNames.sorted()
  }

  private func walkDirectory(
    dirURL: URL,
    relativePrefix: String,
    into results: inout [FileSyncMetadata]
  ) throws {
    let childNames = try readDirectoryEntries(at: dirURL)
    let keys = Self.metadataKeySet.union([.isSymbolicLinkKey])
    for name in childNames {
      let itemURL = dirURL.appendingPathComponent(name)
      let relative = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
      let values: URLResourceValues
      do {
        values = try itemURL.resourceValues(forKeys: keys)
      } catch {
        if Self.isSkippableEntryError(error) {
          continue
        }
        throw error
      }
      if values.isSymbolicLink == true {
        continue
      }
      let meta = makeMetadata(relativePath: relative, from: values)
      results.append(meta)
      if meta.isDirectory {
        do {
          try walkDirectory(dirURL: itemURL, relativePrefix: relative, into: &results)
        } catch LiveFileSystemError.unreadableDirectory {
          continue
        }
      }
    }
  }

  private static func isSkippableEntryError(_ error: Error) -> Bool {
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain {
      return nsError.code == NSFileReadNoSuchFileError
        || nsError.code == NSFileNoSuchFileError
        || nsError.code == NSFileReadNoPermissionError
    }
    if nsError.domain == NSPOSIXErrorDomain {
      return nsError.code == Int(ENOENT)
        || nsError.code == Int(EACCES)
        || nsError.code == Int(EPERM)
    }
    return false
  }

  private func makeMetadata(
    relativePath: String,
    from values: URLResourceValues
  ) -> FileSyncMetadata {
    let isDirectory = values.isDirectory ?? false
    let size = isDirectory ? 0 : Int64(values.fileSize ?? 0)
    let isUploaded = values.ubiquitousItemIsUploaded ?? false
    let isDataless = values.ubiquitousItemDownloadingStatus == .notDownloaded
    let allocated = Self.resolvedAllocatedBytes(
      isDirectory: isDirectory,
      fileSize: size,
      reportedAllocatedSize: values.totalFileAllocatedSize,
      isUploaded: isUploaded,
      isDataless: isDataless
    )
    return FileSyncMetadata(
      relativePath: relativePath,
      isDirectory: isDirectory,
      fileSize: size,
      allocatedBytes: allocated,
      isUploaded: isUploaded,
      isUploading: values.ubiquitousItemIsUploading ?? false,
      isExcludedFromSync: values.ubiquitousItemIsExcludedFromSync ?? false,
      uploadingError: values.ubiquitousItemUploadingError?.localizedDescription
    )
  }

  static func resolvedAllocatedBytes(
    isDirectory: Bool,
    fileSize: Int64,
    reportedAllocatedSize: Int?,
    isUploaded: Bool,
    isDataless: Bool
  ) -> Int64 {
    if isDirectory { return 0 }
    if let reported = reportedAllocatedSize { return Int64(reported) }
    return (isUploaded || isDataless) ? 0 : fileSize
  }
}

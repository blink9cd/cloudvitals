import CloudVitalsCore
import Darwin
import Foundation

/// Errors thrown by `LiveFileSystemScanner` when host filesystem operations fail.
public enum LiveFileSystemError: Error, Sendable, Equatable, CustomStringConvertible {
  /// Target path does not exist or is not a readable directory.
  case unreadableDirectory(String)
  /// Available disk capacity could not be queried for the given path.
  case unavailableCapacity(String)
  /// Both `Darwin.clonefile` and `/bin/cp -c -R` fallback failed.
  case cloneFailed(source: String, destination: String, detail: String)
  /// Refused to reuse a directory path that already exists.
  case directoryAlreadyExists(String)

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
    }
  }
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

  /// Scans `path` using `URLResourceKey` metadata without opening or materializing file contents.
  public func scanFolder(at path: String) throws -> [FileSyncMetadata] {
    let manager = FileManager.default
    var isDir: ObjCBool = false
    let rootURL = URL(fileURLWithPath: path).standardizedFileURL
    guard manager.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
      throw LiveFileSystemError.unreadableDirectory(path)
    }

    guard
      let enumerator = manager.enumerator(
        at: rootURL,
        includingPropertiesForKeys: Self.metadataKeys,
        options: [.skipsHiddenFiles]
      )
    else {
      throw LiveFileSystemError.unreadableDirectory(path)
    }

    let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
    var results: [FileSyncMetadata] = []
    for case let itemURL as URL in enumerator {
      let standardized = itemURL.standardizedFileURL
      let relative = relativePath(of: standardized.path, under: rootPrefix)
      let values = try standardized.resourceValues(forKeys: Self.metadataKeySet)
      results.append(makeMetadata(relativePath: relative, from: values))
    }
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

  /// Returns whether a file or directory currently exists at `path`.
  public func fileExists(at path: String) -> Bool {
    FileManager.default.fileExists(atPath: path)
  }

  private func relativePath(of fullPath: String, under rootPrefix: String) -> String {
    if fullPath.hasPrefix(rootPrefix) {
      return String(fullPath.dropFirst(rootPrefix.count))
    }
    return URL(fileURLWithPath: fullPath).lastPathComponent
  }

  private func makeMetadata(
    relativePath: String,
    from values: URLResourceValues
  ) -> FileSyncMetadata {
    let isDirectory = values.isDirectory ?? false
    let size = isDirectory ? 0 : Int64(values.fileSize ?? 0)
    let allocated = isDirectory ? 0 : (values.totalFileAllocatedSize.map(Int64.init) ?? size)
    return FileSyncMetadata(
      relativePath: relativePath,
      isDirectory: isDirectory,
      fileSize: size,
      allocatedBytes: allocated,
      isUploaded: values.ubiquitousItemIsUploaded ?? false,
      isUploading: values.ubiquitousItemIsUploading ?? false,
      isExcludedFromSync: values.ubiquitousItemIsExcludedFromSync ?? false,
      uploadingError: values.ubiquitousItemUploadingError?.localizedDescription
    )
  }
}

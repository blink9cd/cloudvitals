import Foundation

/// Aggregates per-file cloud synchronization metadata into a folder-level summary report.
public enum FolderStatusAggregator {
  private struct SubfolderAccumulator {
    var uploadedCount = 0
    var uploadingCount = 0
    var untrackedCount = 0
    var excludedCount = 0
    var errorCount = 0
    var totalBytes: Int64 = 0
    var untrackedBytes: Int64 = 0
    var allocatedBytes: Int64 = 0

    mutating func record(_ entry: FileSyncMetadata, isUntracked: Bool) {
      if entry.isUploaded { uploadedCount += 1 }
      if entry.isUploading { uploadingCount += 1 }
      if isUntracked {
        untrackedCount += 1
        untrackedBytes += entry.fileSize
      }
      if entry.isExcludedFromSync { excludedCount += 1 }
      if entry.uploadingError != nil { errorCount += 1 }
      totalBytes += entry.fileSize
      allocatedBytes += entry.allocatedBytes
    }

    func summary(named name: String) -> SubfolderSummary {
      SubfolderSummary(
        name: name,
        uploadedCount: uploadedCount,
        uploadingCount: uploadingCount,
        untrackedCount: untrackedCount,
        excludedCount: excludedCount,
        errorCount: errorCount,
        totalBytes: totalBytes,
        untrackedBytes: untrackedBytes,
        allocatedBytes: allocatedBytes
      )
    }
  }

  /// Aggregates `entries` beneath `rootPath`, grouping non-directory files by first path component.
  public static func aggregate(
    rootPath: String,
    entries: [FileSyncMetadata],
    transferProgress: TransferProgress? = nil,
    sampleLimit: Int = 20,
    maxLargestLocalFiles: Int = 20
  ) -> FolderSyncReport {
    let effectiveLimit = max(0, sampleLimit)
    var totals = SubfolderAccumulator()
    var totalFiles = 0
    var buckets: [String: SubfolderAccumulator] = [:]
    var sampleUntrackedPaths: [String] = []
    var sampleErrorPaths: [String] = []

    for entry in entries where !entry.isDirectory {
      totalFiles += 1
      let isUntracked = !entry.isUploaded && !entry.isUploading && !entry.isExcludedFromSync
      totals.record(entry, isUntracked: isUntracked)

      let bucketName = topLevelSubfolder(for: entry.relativePath)
      buckets[bucketName, default: SubfolderAccumulator()].record(entry, isUntracked: isUntracked)

      if isUntracked, sampleUntrackedPaths.count < effectiveLimit {
        sampleUntrackedPaths.append(entry.relativePath)
      }
      if entry.uploadingError != nil, sampleErrorPaths.count < effectiveLimit {
        sampleErrorPaths.append(entry.relativePath)
      }
    }

    let subfolders =
      buckets
      .map { name, accumulator in accumulator.summary(named: name) }
      .sorted { $0.name < $1.name }

    return FolderSyncReport(
      rootPath: rootPath,
      totalFiles: totalFiles,
      uploadedCount: totals.uploadedCount,
      uploadingCount: totals.uploadingCount,
      untrackedCount: totals.untrackedCount,
      excludedCount: totals.excludedCount,
      errorCount: totals.errorCount,
      totalBytes: totals.totalBytes,
      untrackedBytes: totals.untrackedBytes,
      allocatedBytes: totals.allocatedBytes,
      subfolders: subfolders,
      sampleUntrackedPaths: sampleUntrackedPaths,
      sampleErrorPaths: sampleErrorPaths,
      transferProgress: transferProgress,
      syncBlockers: FilenameLint.scan(entries: entries),
      largestLocalFiles: selectLargestLocalFiles(from: entries, limit: maxLargestLocalFiles)
    )
  }

  private static func selectLargestLocalFiles(
    from entries: [FileSyncMetadata],
    limit: Int
  ) -> [LocalFileEntry] {
    let effectiveLimit = max(0, limit)
    let localFiles = entries.compactMap { entry -> LocalFileEntry? in
      guard !entry.isDirectory, entry.allocatedBytes > 0 else { return nil }
      return LocalFileEntry(
        relativePath: entry.relativePath,
        allocatedBytes: entry.allocatedBytes,
        totalBytes: entry.fileSize,
        isUploaded: entry.isUploaded,
        isUploading: entry.isUploading,
        hasUploadError: entry.uploadingError != nil,
        isSafeToEvict: entry.isSafeToEvict
      )
    }
    return Array(
      localFiles
        .sorted { lhs, rhs in
          if lhs.allocatedBytes != rhs.allocatedBytes {
            return lhs.allocatedBytes > rhs.allocatedBytes
          }
          return lhs.relativePath < rhs.relativePath
        }
        .prefix(effectiveLimit)
    )
  }

  private static func topLevelSubfolder(for relativePath: String) -> String {
    let components = relativePath.split(separator: "/").filter { $0 != "." }
    return components.count > 1 ? String(components[0]) : "(root)"
  }
}

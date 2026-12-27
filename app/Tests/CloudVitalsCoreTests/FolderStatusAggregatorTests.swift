import CloudVitalsCore
import Testing

@Test func aggregateHandlesEmptyFolderCleanly() {
  let report = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/CloudStorage/Example",
    entries: []
  )

  #expect(report.rootPath == "/Volumes/Test/CloudStorage/Example")
  #expect(report.totalFiles == 0)
  #expect(report.uploadedCount == 0)
  #expect(report.uploadingCount == 0)
  #expect(report.untrackedCount == 0)
  #expect(report.excludedCount == 0)
  #expect(report.errorCount == 0)
  #expect(report.totalBytes == 0)
  #expect(report.untrackedBytes == 0)
  #expect(report.subfolders.isEmpty)
  #expect(report.sampleUntrackedPaths.isEmpty)
  #expect(report.sampleErrorPaths.isEmpty)
  #expect(report.transferProgress == nil)
}

private func makeEntry(
  _ path: String,
  isDirectory: Bool = false,
  size: Int64 = 0,
  allocatedBytes: Int64? = nil,
  uploaded: Bool = false,
  uploading: Bool = false,
  excluded: Bool = false,
  error: String? = nil
) -> FileSyncMetadata {
  FileSyncMetadata(
    relativePath: path,
    isDirectory: isDirectory,
    fileSize: size,
    allocatedBytes: allocatedBytes,
    isUploaded: uploaded,
    isUploading: uploading,
    isExcludedFromSync: excluded,
    uploadingError: error
  )
}

private func makeSampleEntries() -> [FileSyncMetadata] {
  [
    makeEntry("Photos", isDirectory: true),
    makeEntry("Photos/2026/a.jpg", size: 1_000, uploaded: true),
    makeEntry("Photos/2026/b.jpg", size: 2_500),
    makeEntry("Archive/video.mov", size: 4_000, uploading: true),
    makeEntry("Archive/.DS_Store", size: 100, excluded: true),
    makeEntry("notes.txt", size: 500, error: "network timeout"),
  ]
}

@Test func aggregateSkipsDirectoriesGroupsByTopLevelSubfolderAndSumsBytes() {
  let progress = TransferProgress(completedBytes: 1_000, totalBytes: 4_000, activeJobCount: 1)
  let report = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/CloudStorage/Example",
    entries: makeSampleEntries(),
    transferProgress: progress
  )

  #expect(report.totalFiles == 5)
  #expect(report.uploadedCount == 1)
  #expect(report.uploadingCount == 1)
  #expect(report.untrackedCount == 2)
  #expect(report.excludedCount == 1)
  #expect(report.errorCount == 1)
  #expect(report.totalBytes == 8_100)
  #expect(report.untrackedBytes == 3_000)
  #expect(report.transferProgress == progress)
  #expect(report.sampleUntrackedPaths == ["Photos/2026/b.jpg", "notes.txt"])
  #expect(report.sampleErrorPaths == ["notes.txt"])
  #expect(report.subfolders.map(\.name) == ["(root)", "Archive", "Photos"])
}

@Test func aggregateComputesPerSubfolderCountsAndBytes() {
  let report = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/CloudStorage/Example",
    entries: makeSampleEntries()
  )

  let rootSummary = report.subfolders[0]
  #expect(rootSummary.untrackedCount == 1)
  #expect(rootSummary.errorCount == 1)
  #expect(rootSummary.totalBytes == 500)
  #expect(rootSummary.untrackedBytes == 500)

  let archiveSummary = report.subfolders[1]
  #expect(archiveSummary.uploadingCount == 1)
  #expect(archiveSummary.excludedCount == 1)
  #expect(archiveSummary.untrackedCount == 0)
  #expect(archiveSummary.totalBytes == 4_100)
  #expect(archiveSummary.untrackedBytes == 0)

  let photosSummary = report.subfolders[2]
  #expect(photosSummary.uploadedCount == 1)
  #expect(photosSummary.untrackedCount == 1)
  #expect(photosSummary.totalBytes == 3_500)
  #expect(photosSummary.untrackedBytes == 2_500)
}

@Test func aggregateCapsSampleUntrackedAndErrorListsAtSampleLimit() {
  let entries = (1...25).map { index in
    FileSyncMetadata(
      relativePath: "Batch/file-\(index).dat",
      isDirectory: false,
      fileSize: 10,
      isUploaded: false,
      isUploading: false,
      isExcludedFromSync: false,
      uploadingError: "error-\(index)"
    )
  }

  let defaultReport = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/CloudStorage/Example",
    entries: entries
  )

  #expect(defaultReport.totalFiles == 25)
  #expect(defaultReport.untrackedCount == 25)
  #expect(defaultReport.errorCount == 25)
  #expect(defaultReport.sampleUntrackedPaths.count == 20)
  #expect(defaultReport.sampleErrorPaths.count == 20)
  #expect(defaultReport.sampleUntrackedPaths.first == "Batch/file-1.dat")
  #expect(defaultReport.sampleUntrackedPaths.last == "Batch/file-20.dat")

  let customReport = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/CloudStorage/Example",
    entries: entries,
    sampleLimit: 3
  )

  #expect(customReport.sampleUntrackedPaths.count == 3)
  #expect(customReport.sampleErrorPaths.count == 3)
}

@Test func aggregateCollectsLargestLocalFilesSortedAndExcludesDatalessAndDirectories() {
  let entries: [FileSyncMetadata] = [
    makeEntry("Videos", isDirectory: true, size: 9_000, allocatedBytes: 9_000),
    makeEntry("CloudOnly/movie.mov", size: 5_000, allocatedBytes: 0, uploaded: true),
    makeEntry("Docs/beta.pdf", size: 2_000, allocatedBytes: 2_000, uploaded: true),
    makeEntry("Docs/alpha.pdf", size: 2_000, allocatedBytes: 2_000, uploading: true),
    makeEntry("Media/clip.mp4", size: 8_000, allocatedBytes: 6_000, uploaded: true),
    makeEntry("Media/broken.zip", size: 4_000, allocatedBytes: 4_000, error: "timeout"),
    makeEntry(
      "Media/excluded.tmp",
      size: 1_000,
      allocatedBytes: 1_000,
      uploaded: true,
      excluded: true
    ),
  ]

  let report = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/CloudStorage/Example",
    entries: entries
  )

  #expect(
    report.largestLocalFiles.map(\.relativePath) == [
      "Media/clip.mp4",
      "Media/broken.zip",
      "Docs/alpha.pdf",
      "Docs/beta.pdf",
      "Media/excluded.tmp",
    ]
  )
  #expect(report.largestLocalFiles[0].id == "Media/clip.mp4")
  #expect(report.largestLocalFiles[0].allocatedBytes == 6_000)
  #expect(report.largestLocalFiles[0].totalBytes == 8_000)
  #expect(report.largestLocalFiles[0].isUploaded)
  #expect(!report.largestLocalFiles[0].isUploading)
  #expect(!report.largestLocalFiles[0].hasUploadError)
  #expect(report.largestLocalFiles[0].isSafeToEvict)

  #expect(report.largestLocalFiles[1].hasUploadError)
  #expect(!report.largestLocalFiles[1].isSafeToEvict)

  #expect(report.largestLocalFiles[2].isUploading)
  #expect(!report.largestLocalFiles[2].isSafeToEvict)

  #expect(report.largestLocalFiles[3].isSafeToEvict)
  #expect(!report.largestLocalFiles[4].isSafeToEvict)
}

@Test func aggregateCapsLargestLocalFilesAtMaxLimit() {
  let entries = (1...25).map { index in
    makeEntry(
      "Files/item-\(String(format: "%02d", index)).bin",
      size: Int64(index * 100),
      allocatedBytes: Int64(index * 100),
      uploaded: true
    )
  }

  let defaultReport = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/CloudStorage/Example",
    entries: entries
  )
  #expect(defaultReport.largestLocalFiles.count == 20)
  #expect(defaultReport.largestLocalFiles.first?.relativePath == "Files/item-25.bin")
  #expect(defaultReport.largestLocalFiles.last?.relativePath == "Files/item-06.bin")

  let customReport = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/CloudStorage/Example",
    entries: entries,
    maxLargestLocalFiles: 3
  )
  #expect(customReport.largestLocalFiles.count == 3)
  #expect(
    customReport.largestLocalFiles.map(\.relativePath) == [
      "Files/item-25.bin",
      "Files/item-24.bin",
      "Files/item-23.bin",
    ]
  )
}

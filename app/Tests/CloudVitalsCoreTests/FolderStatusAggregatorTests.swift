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
  uploaded: Bool = false,
  uploading: Bool = false,
  excluded: Bool = false,
  error: String? = nil
) -> FileSyncMetadata {
  FileSyncMetadata(
    relativePath: path,
    isDirectory: isDirectory,
    fileSize: size,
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

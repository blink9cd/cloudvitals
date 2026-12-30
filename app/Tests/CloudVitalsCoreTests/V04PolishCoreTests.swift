// Unit tests for Apple media bundle exclusions, provider-aware filename linting, and in-flight snapshot churn.
import CloudVitalsCore
import Foundation
import Testing

@Test func appleMediaLibraryBundlesCountAsExcludedInICloudDrive() {
  let entries = [
    FileSyncMetadata(
      relativePath: "Movies/TV/TV Library.tvlibrary/._Library?.tvdb",
      isDirectory: false, fileSize: 1_024, allocatedBytes: 1_024, isUploaded: true,
      isUploading: false, isExcludedFromSync: false
    ),
    FileSyncMetadata(
      relativePath: "Movies/iMovie Library.imovielibrary/CurrentVersion.imovieevent",
      isDirectory: false, fileSize: 2_048, allocatedBytes: 2_048, isUploaded: false,
      isUploading: false, isExcludedFromSync: false
    ),
    FileSyncMetadata(
      relativePath: "Movies/Regular.mp4",
      isDirectory: false, fileSize: 4_096, allocatedBytes: 4_096, isUploaded: false,
      isUploading: false, isExcludedFromSync: false
    ),
  ]

  let iCloudReport = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/Library/Mobile Documents/com~apple~CloudDocs",
    entries: entries
  )
  #expect(iCloudReport.excludedCount == 2)
  #expect(iCloudReport.untrackedCount == 1)
  #expect(iCloudReport.sampleUntrackedPaths == ["Movies/Regular.mp4"])
  #expect(iCloudReport.syncBlockers.isEmpty)
  let tvBundleEntry = iCloudReport.largestLocalFiles.first {
    $0.relativePath.contains("TV Library.tvlibrary")
  }
  #expect(tvBundleEntry?.isSafeToEvict == false)

  let cloudStorageReport = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/Library/CloudStorage/GoogleDrive-example",
    entries: entries
  )
  #expect(cloudStorageReport.excludedCount == 0)
  #expect(cloudStorageReport.untrackedCount == 2)
  #expect(!cloudStorageReport.syncBlockers.isEmpty)
  let nonICloudTVEntry = cloudStorageReport.largestLocalFiles.first {
    $0.relativePath.contains("TV Library.tvlibrary")
  }
  #expect(nonICloudTVEntry?.isSafeToEvict == true)
}

@Test func filenameLintIsProviderAwareForMacOSCloudVsOneDrive() {
  let entries = [
    FileSyncMetadata(
      relativePath: "Music/Who Is Who?.mp3",
      isDirectory: false, fileSize: 100, isUploaded: true, isUploading: false,
      isExcludedFromSync: false
    ),
    FileSyncMetadata(
      relativePath: "Docs/Trailing ",
      isDirectory: false, fileSize: 100, isUploaded: true, isUploading: false,
      isExcludedFromSync: false
    ),
    FileSyncMetadata(
      relativePath: "Docs/Notes:.gdoc",
      isDirectory: false, fileSize: 100, isUploaded: true, isUploading: false,
      isExcludedFromSync: false
    ),
  ]

  let iCloudReport = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/Library/Mobile Documents/com~apple~CloudDocs",
    entries: entries
  )
  #expect(iCloudReport.activeSyncBlockers.count == 2)
  #expect(iCloudReport.compatibilityNotes.count == 1)
  #expect(iCloudReport.compatibilityNotes[0].isCrossPlatformOnly == true)

  let oneDriveReport = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/Library/CloudStorage/OneDrive-Personal",
    entries: entries
  )
  #expect(oneDriveReport.activeSyncBlockers.count == 3)
  #expect(oneDriveReport.compatibilityNotes.isEmpty)
}

@Test func snapshotDriftDowngradesDuringActiveCopyAndStaysErrorWhenIdle() {
  let check = SnapshotCheckResult(
    diskToFSSnapshotFailedCount: 327,
    diskToFSSnapshotTotalCount: 2_256,
    fsToFPSnapshotFailedCount: 0,
    fsToFPSnapshotTotalCount: 2_256,
    onDiskNotInFSSnapshotPaths: ["a.mp4"],
    succeeded: false
  )
  let activeDump = DumpSummary(
    transferProgress: TransferProgress(completedBytes: 100, totalBytes: 1_000, activeJobCount: 4)
  )

  let activeReport = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [],
    snapshotCheck: check,
    dumpSummary: activeDump,
    driveState: nil
  )
  let activeFinding = activeReport.findings.first { $0.code == .snapshotDrift }
  #expect(activeFinding?.severity == .warning)
  #expect(activeFinding?.recommendedAction == nil)
  #expect(activeFinding?.detail.contains("while sync is active") == true)

  let idleReport = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [],
    snapshotCheck: check,
    dumpSummary: nil,
    driveState: nil
  )
  let idleFinding = idleReport.findings.first { $0.code == .snapshotDrift }
  #expect(idleFinding?.severity == .error)
  #expect(idleFinding?.recommendedAction == .retriggerUntracked)
}

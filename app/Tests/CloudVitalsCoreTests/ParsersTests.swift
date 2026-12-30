import CloudVitalsCore
import Foundation
import Testing

@Test func parseCheckOutputWithMismatchesAndInvariants() {
  let sample = """
    Running snapshot check...
    disk <-> FSSnapshot failed on 1728/2793 files
    FSSnapshot <-> FPSnapshot failed on 4/2793 files
    broken invariant is_on_disk_but_not_in_FS_Snapshot on 'Photos/2026/img1.jpg'
    is_on_disk_but_not_in_FS_Snapshot: Photos/2026/img2.jpg
    Docs/draft.txt: is_untracked_but_should_be
    broken invariant is_untracked_but_should_be on "Docs/final.txt"
    broken invariant is_on_disk_but_not_in_FS_Snapshot on
    """

  let result = FileProviderParsers.parseCheckOutput(sample)
  #expect(result.diskToFSSnapshotFailedCount == 1728)
  #expect(result.diskToFSSnapshotTotalCount == 2793)
  #expect(result.fsToFPSnapshotFailedCount == 4)
  #expect(result.fsToFPSnapshotTotalCount == 2793)
  #expect(result.onDiskNotInFSSnapshotPaths == ["Photos/2026/img1.jpg", "Photos/2026/img2.jpg"])
  #expect(result.untrackedShouldBePaths == ["Docs/draft.txt", "Docs/final.txt"])
  #expect(result.succeeded == false)
}

@Test func parseCheckOutputCleanAndMalformed() {
  let clean = """
    disk <-> FSSnapshot succeeded on 2793 files
    FSSnapshot <-> FPSnapshot succeeded on 2793 files
    """
  let cleanResult = FileProviderParsers.parseCheckOutput(clean)
  #expect(cleanResult.diskToFSSnapshotFailedCount == 0)
  #expect(cleanResult.diskToFSSnapshotTotalCount == 2793)
  #expect(cleanResult.fsToFPSnapshotFailedCount == 0)
  #expect(cleanResult.fsToFPSnapshotTotalCount == 2793)
  #expect(cleanResult.onDiskNotInFSSnapshotPaths.isEmpty)
  #expect(cleanResult.untrackedShouldBePaths.isEmpty)
  #expect(cleanResult.succeeded == true)

  let genericClean = "succeeded on 42 files"
  let genericResult = FileProviderParsers.parseCheckOutput(genericClean)
  #expect(genericResult.succeeded == true)
  #expect(genericResult.diskToFSSnapshotTotalCount == 42)

  let emptyResult = FileProviderParsers.parseCheckOutput("")
  #expect(emptyResult.succeeded == false)
  #expect(emptyResult.diskToFSSnapshotTotalCount == 0)

  let malformed =
    "disk <-> FSSnapshot failed on bad/count files\n"
    + "disk <-> FSSnapshot failed on \n"
    + "FSSnapshot <-> FPSnapshot failed on 5/NaN files\n"
    + "disk <-> FSSnapshot succeeded on nope files\n"
    + "disk <-> FSSnapshot succeeded on \n"
    + "is_on_disk_but_not_in_FS_Snapshot\n"
    + "is_on_disk_but_not_in_FS_Snapshot on ''\n"
    + "is_on_disk_but_not_in_FS_Snapshot:\n"
    + ": is_untracked_but_should_be\n"
  let malformedResult = FileProviderParsers.parseCheckOutput(malformed)
  #expect(malformedResult.succeeded == false)
  #expect(malformedResult.onDiskNotInFSSnapshotPaths.isEmpty)
}

@Test func parseDumpSummaryWithDomainsProgressAndStuckRetries() {
  let sample = """
    ==== com.example.drive.fpext (Example Drive) ====
      mount: /Volumes/Test/CloudStorage/ExampleDrive
      extension: alive (4812)
      FSEvent: UUID=11111111-2222-3333-4444-555555555555 StreamID=987654321
      NSProgress Completed: 1189842480 of 20512182565
      fs→fp: upload item-100
      fs->fp: upload item-101
      item:item-200 error:excludedFromSync next:'never'
      item:item-201 error:itemNotFound next:'never'
      item:item-202 next:'never'
    ==== com.example.box.fpext (Example Box) ====
      extension: dead
      FSEvent: UUID=AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE StreamID=bad
    """

  let summary = FileProviderParsers.parseDumpSummary(sample)
  #expect(summary.domains.count == 2)
  #expect(summary.domains[0].id == "com.example.drive.fpext")
  #expect(summary.domains[0].displayName == "Example Drive")
  #expect(summary.domains[0].mountPath == "/Volumes/Test/CloudStorage/ExampleDrive")
  #expect(summary.domains[0].extensionPID == 4812)
  #expect(summary.domains[0].fsEventUUID == "11111111-2222-3333-4444-555555555555")
  #expect(summary.domains[0].fsEventStreamID == 987_654_321)
  #expect(summary.domains[1].id == "com.example.box.fpext")
  #expect(summary.domains[1].displayName == "Example Box")
  #expect(summary.domains[1].mountPath == "")
  #expect(summary.domains[1].extensionPID == nil)
  #expect(summary.domains[1].fsEventUUID == "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
  #expect(summary.domains[1].fsEventStreamID == nil)
  #expect(
    summary.transferProgress
      == TransferProgress(
        completedBytes: 1_189_842_480,
        totalBytes: 20_512_182_565,
        activeJobCount: 2
      )
  )
  let driveID = "com.example.drive.fpext"
  #expect(
    summary.stuckRetries == [
      StuckRetryItem(
        identifier: "item-201", reason: "itemNotFound", nextRetry: "never", domainID: driveID),
      StuckRetryItem(
        identifier: "item-202", reason: "retryDeferred", nextRetry: "never", domainID: driveID),
    ]
  )
}

@Test func parseDumpSummaryEdgeAndEmptyInputs() {
  let empty = FileProviderParsers.parseDumpSummary("")
  #expect(empty.domains.isEmpty)
  #expect(empty.transferProgress == nil)
  #expect(empty.stuckRetries.isEmpty)

  let jobsOnly = """
    ========
    ==== com.example.solo ====
      fs→fp: sync job
      bare-item itemNotFound
      Completed: bad of data
      extension: alive (notapid)
      extension: alive (unclosed
    """
  let summary = FileProviderParsers.parseDumpSummary(jobsOnly)
  #expect(summary.domains.count == 1)
  #expect(summary.domains[0].id == "com.example.solo")
  #expect(summary.domains[0].displayName == "com.example.solo")
  #expect(summary.domains[0].extensionPID == nil)
  #expect(
    summary.transferProgress
      == TransferProgress(completedBytes: 0, totalBytes: 0, activeJobCount: 1)
  )
  let expectedStuck = StuckRetryItem(
    identifier: "bare-item",
    reason: "itemNotFound",
    nextRetry: "unknown",
    domainID: "com.example.solo"
  )
  #expect(summary.stuckRetries == [expectedStuck])
}

@Test func parseDumpSummaryIgnoresHistoricalExpiredItemNotFound() {
  let sample = """
    ==== com.example.drive.fpext (Example Drive) ====
      item:item-old expired:'1798265244 (-15h53min)' error:itemNotFound
      item:item-live-missing error:itemNotFound
      item:item-expired-never expired:'1798265244 (-15h53min)' error:itemNotFound next:'never'
      item:item-expired-excluded expired:'1798265244 (-15h53min)' error:excludedFromSync
    """

  let summary = FileProviderParsers.parseDumpSummary(sample)
  #expect(
    summary.stuckRetries == [
      StuckRetryItem(
        identifier: "item-live-missing",
        reason: "itemNotFound",
        nextRetry: "unknown",
        domainID: "com.example.drive.fpext"
      ),
      StuckRetryItem(
        identifier: "item-expired-never",
        reason: "itemNotFound",
        nextRetry: "never",
        domainID: "com.example.drive.fpext"
      ),
    ]
  )
}

@Test func parseDumpSummaryThreeLineBannerFormat() {
  let sample = """
    =====================================================
    com.google.drivefs.fpext
    =====================================================
      + display name: Google Drive
      + display name:
    -----------------------------------------------------
    domain: d{8}1 (e{6}m)
    -----------------------------------------------------
     alive (43927) via ExtensionKit for:
      + root: <FPFS>/E{8}e
      + root:
      + FSEvent: UUID=A1B2C3D4-E5F6-4A7B-8C9D-0123456789AB StreamID=173173622
    =====================================================
    com.example.sync.fpext
    =====================================================
      + display name: Example Sync
      mount: /Volumes/Test/CloudStorage/ExampleSync
      + root: <FPFS>/ignored
     alive (51200) via ExtensionKit for:
    =====================================================
    """

  let summary = FileProviderParsers.parseDumpSummary(sample)
  #expect(summary.domains.count == 2)
  #expect(summary.domains[0].id == "com.google.drivefs.fpext")
  #expect(summary.domains[0].displayName == "Google Drive")
  #expect(summary.domains[0].mountPath == "<FPFS>/E{8}e")
  #expect(summary.domains[0].extensionPID == 43_927)
  #expect(summary.domains[0].fsEventUUID == "A1B2C3D4-E5F6-4A7B-8C9D-0123456789AB")
  #expect(summary.domains[0].fsEventStreamID == 173_173_622)

  #expect(summary.domains[1].id == "com.example.sync.fpext")
  #expect(summary.domains[1].displayName == "Example Sync")
  #expect(summary.domains[1].mountPath == "/Volumes/Test/CloudStorage/ExampleSync")
  #expect(summary.domains[1].extensionPID == 51_200)
}

@Test func parseDumpSummaryAccumulatesMultipleCompletedLines() {
  let sample = """
    Completed: 100 of 300
    Completed: 50 of 200
    ==== com.example.drive.fpext (Example Drive) ====
      NSProgress Completed: 1000 of 4000
      NSProgress Completed: 250 of 1000
    """
  let summary = FileProviderParsers.parseDumpSummary(sample)
  #expect(
    summary.domainTransferProgress["com.example.drive.fpext"]
      == TransferProgress(completedBytes: 1_250, totalBytes: 5_000, activeJobCount: 0)
  )
  #expect(
    summary.transferProgress
      == TransferProgress(completedBytes: 1_400, totalBytes: 5_500, activeJobCount: 0)
  )
}

@Test func parseEvaluateOutputValidAndInvalid() {
  let valid = """
    header without equals
    filename = report.pdf
    itemIdentifier = 24568;
    isUploaded = 0;
    isUploading = 1;
    """
  #expect(
    FileProviderParsers.parseEvaluateOutput(valid)
      == EvaluatedItem(itemIdentifier: "24568", isUploaded: false, isUploading: true)
  )

  let quoted = """
    itemIdentifier = "doc-99"
    isUploaded = 1
    isUploading = 0
    """
  #expect(
    FileProviderParsers.parseEvaluateOutput(quoted)
      == EvaluatedItem(itemIdentifier: "doc-99", isUploaded: true, isUploading: false)
  )

  let missingFlags = "itemIdentifier = 24568"
  #expect(FileProviderParsers.parseEvaluateOutput(missingFlags) == nil)

  let badFlag = """
    itemIdentifier = 24568
    isUploaded = maybe
    isUploading = 0
    """
  #expect(FileProviderParsers.parseEvaluateOutput(badFlag) == nil)

  #expect(FileProviderParsers.parseEvaluateOutput("") == nil)
}

@Test func parseElapsedSecondsFormatsAndMalformed() {
  #expect(ProcessParser.parseElapsedSeconds("00:12") == 12)
  #expect(ProcessParser.parseElapsedSeconds("05:30") == 330)
  #expect(ProcessParser.parseElapsedSeconds("04:46:49") == 17_209)
  #expect(ProcessParser.parseElapsedSeconds("03-22:05:47") == 338_747)
  #expect(ProcessParser.parseElapsedSeconds("  01-00:00:00  ") == 86_400)

  #expect(ProcessParser.parseElapsedSeconds("") == nil)
  #expect(ProcessParser.parseElapsedSeconds("1-2-3:00:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("-1-00:00:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("bad-00:00:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("01-10:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("10") == nil)
  #expect(ProcessParser.parseElapsedSeconds("10:60") == nil)
  #expect(ProcessParser.parseElapsedSeconds("00:60:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("01-24:00:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("aa:bb") == nil)
}

@Test func parseProcessTableValidAndMalformedLines() {
  let table = """
      PID     ELAPSED COMM
      101    04:46:49 /System/Library/Frameworks/FileProvider.framework/Support/fileproviderd
      202 03-22:05:47 /System/Library/Frameworks/CoreServices.framework/fseventsd
      303       00:12 /Applications/Google Drive.app/Contents/MacOS/Google Drive
    notapid     00:10 /bin/ignored
      404     badtime /bin/ignored
      505
    """

  let snapshots = ProcessParser.parseProcessTable(table)
  #expect(
    snapshots == [
      ProcessSnapshot(
        pid: 101,
        elapsedSeconds: 17_209,
        command: "/System/Library/Frameworks/FileProvider.framework/Support/fileproviderd"
      ),
      ProcessSnapshot(
        pid: 202,
        elapsedSeconds: 338_747,
        command: "/System/Library/Frameworks/CoreServices.framework/fseventsd"
      ),
      ProcessSnapshot(
        pid: 303,
        elapsedSeconds: 12,
        command: "/Applications/Google Drive.app/Contents/MacOS/Google Drive"
      ),
    ]
  )
  #expect(ProcessParser.parseProcessTable("").isEmpty)
  #expect(ProcessParser.parseProcessTable("   \n").isEmpty)
}

@Test func parseGoogleDriveSyncEngineStateAndErrors() {
  let log = """
    2026-12-26T09:00:00.000ZI [100] Sync engine activity state:
      operation_queue_size: 9
      all_downloads: 3
      change_ids_up_to_date: false
      largest_local_change_id: 100
      fetching_changes: true
    2026-12-26T09:01:00.000ZE [100] Upload failed: transient network error
    2026-12-26T09:02:00.000ZW [100] Retry scheduled
    2026-12-26T09:03:00.000ZI [100] Sync engine activity state:
      operation_queue_size: 2
      all_downloads: 0
      change_ids_up_to_date: true
      largest_local_change_id: 45678
      fetching_changes: false
      extra_metric: ignored
    2026-12-26T09:04:00.000ZI [100] Heartbeat
    """

  let state = GoogleDriveLogParser.parseSyncEngineState(log)
  #expect(
    state
      == DriveEngineState(
        operationQueueSize: 2,
        allDownloads: 0,
        changeIDsUpToDate: true,
        largestLocalChangeID: 45_678,
        fetchingChanges: false,
        recentErrors: [
          "2026-12-26T09:01:00.000ZE [100] Upload failed: transient network error",
          "2026-12-26T09:02:00.000ZW [100] Retry scheduled",
        ]
      )
  )
}

@Test func parseGoogleDriveLogMalformedAndLimit() {
  #expect(GoogleDriveLogParser.parseSyncEngineState("") == nil)

  let incomplete = """
    Sync engine activity state:
      operation_queue_size: 1
      all_downloads: bad
      change_ids_up_to_date: invalid
      footer without separator
    """
  #expect(GoogleDriveLogParser.parseSyncEngineState(incomplete) == nil)

  let numericBools = """
    Sync engine activity state:
      operation_queue_size = 0
      all_downloads = 1
      change_ids_up_to_date = 1
      largest_local_change_id = 77
      fetching_changes = 0
    """
  #expect(
    GoogleDriveLogParser.parseSyncEngineState(numericBools)
      == DriveEngineState(
        operationQueueSize: 0,
        allDownloads: 1,
        changeIDsUpToDate: true,
        largestLocalChangeID: 77,
        fetchingChanges: false,
        recentErrors: []
      )
  )

  let manyErrors = (1...25).map { "2026-12-26T10:00:\(String(format: "%02d", $0))ZE error-\($0)" }
    .joined(separator: "\n")
  let limited = GoogleDriveLogParser.parseRecentErrors(manyErrors, limit: 3)
  #expect(limited.count == 3)
  #expect(limited.first?.hasSuffix("error-23") == true)
  #expect(limited.last?.hasSuffix("error-25") == true)
  #expect(GoogleDriveLogParser.parseRecentErrors(manyErrors, limit: 0).isEmpty)
}

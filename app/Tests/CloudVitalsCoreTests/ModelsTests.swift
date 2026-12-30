import CloudVitalsCore
import Foundation
import MenubarKitCore
import Testing

@Test func severityMapsToMenubarLightAndRank() {
  #expect(Severity.ok.light == .good)
  #expect(Severity.warning.light == .attention)
  #expect(Severity.error.light == .failed)

  #expect(Severity.error.rank == 0)
  #expect(Severity.warning.rank == 1)
  #expect(Severity.ok.rank == 2)
  #expect(Severity.allCases.count == 3)
}

@Test func transferProgressComputesFractionSafely() {
  let active = TransferProgress(completedBytes: 500, totalBytes: 1000, activeJobCount: 2)
  #expect(active.fractionCompleted == 0.5)
  let zero = TransferProgress(completedBytes: 0, totalBytes: 0, activeJobCount: 0)
  #expect(zero.fractionCompleted == 0.0)
  let over = TransferProgress(completedBytes: 1500, totalBytes: 1000, activeJobCount: 1)
  #expect(over.fractionCompleted == 1.0)
  let negative = TransferProgress(completedBytes: -50, totalBytes: 1000, activeJobCount: 1)
  #expect(negative.fractionCompleted == 0.0)
}

@Test func diagnosticFindingMapsToProblemOnlyWhenNotOK() {
  let healthy = DiagnosticFinding(
    id: "healthy-1",
    code: .healthy,
    severity: .ok,
    title: "All clear",
    detail: "No issues found."
  )
  #expect(healthy.problem == nil)

  let stale = DiagnosticFinding(
    id: "stale-fsevents",
    code: .staleFSEvents,
    severity: .error,
    title: "Stale FSEvents stream",
    detail: "fseventsd restarted after fileproviderd.",
    domainID: "com.example.drive",
    recommendedAction: .bounceFileProvider,
    cliCommand: "cloudvitals fix --action bounce-fileprovider --yes"
  )
  #expect(
    stale.problem == Problem(id: "stale-fsevents", cause: "staleFSEvents", light: .failed)
  )
}

@Test func findingCodeSyncBlockersRoundTripsAndMapsToProblem() throws {
  let encoder = JSONEncoder()
  let decoder = JSONDecoder()

  #expect(FindingCode.allCases.contains(.syncBlockers))
  let encodedCode = try encoder.encode(FindingCode.syncBlockers)
  let decodedCode = try decoder.decode(FindingCode.self, from: encodedCode)
  #expect(decodedCode == .syncBlockers)
  #expect(decodedCode.rawValue == "syncBlockers")

  let finding = DiagnosticFinding(
    id: "sync-blockers-com.example.drive",
    code: .syncBlockers,
    severity: .warning,
    title: "Sync-blocking filenames found",
    detail: "2 sync-blocking filenames detected in Example Drive",
    domainID: "com.example.drive",
    cliCommand: "cloudvitals lint --path '/Volumes/Test/CloudStorage/Example'"
  )
  let decodedFinding = try decoder.decode(DiagnosticFinding.self, from: encoder.encode(finding))
  #expect(decodedFinding == finding)
  #expect(
    finding.problem
      == Problem(id: "sync-blockers-com.example.drive", cause: "syncBlockers", light: .attention)
  )
}

@Test func diagnosticReportLightReflectsSyncingAndSeverity() {
  let domain = DomainInfo(
    id: "com.example.drive",
    displayName: "Example Drive",
    mountPath: "/Volumes/Test/CloudStorage/Example",
    extensionPID: 4242,
    fsEventUUID: "UUID-1234",
    fsEventStreamID: 99
  )
  let idleReport = DiagnosticReport(
    overallSeverity: .ok,
    domains: [domain],
    findings: [],
    transferProgress: TransferProgress(completedBytes: 0, totalBytes: 0, activeJobCount: 0)
  )
  #expect(idleReport.light == .good)

  let syncingReport = DiagnosticReport(
    overallSeverity: .ok,
    domains: [domain],
    findings: [],
    transferProgress: TransferProgress(completedBytes: 100, totalBytes: 200, activeJobCount: 3)
  )
  #expect(syncingReport.light == .finding)

  let nilProgressReport = DiagnosticReport(
    overallSeverity: .ok,
    domains: [domain],
    findings: [],
    transferProgress: nil
  )
  #expect(nilProgressReport.light == .good)

  let warningReport = DiagnosticReport(
    overallSeverity: .warning,
    domains: [domain],
    findings: [],
    transferProgress: nil
  )
  #expect(warningReport.light == .attention)
}

@Test func folderAndDriveModelsRoundTripJSON() throws {
  let encoder = JSONEncoder()
  let decoder = JSONDecoder()

  let subfolder = SubfolderSummary(
    name: "Photos",
    uploadedCount: 10,
    uploadingCount: 1,
    untrackedCount: 2,
    excludedCount: 0,
    errorCount: 1,
    totalBytes: 2048,
    untrackedBytes: 512
  )
  #expect(subfolder.id == "Photos")

  let localFile = LocalFileEntry(
    relativePath: "Photos/a.jpg",
    allocatedBytes: 1024,
    totalBytes: 1024,
    isUploaded: true,
    isUploading: false,
    hasUploadError: false,
    isSafeToEvict: true
  )
  #expect(localFile.id == "Photos/a.jpg")

  let folderReport = FolderSyncReport(
    rootPath: "/Volumes/Test/CloudStorage/Example",
    totalFiles: 14,
    uploadedCount: 10,
    uploadingCount: 1,
    untrackedCount: 2,
    excludedCount: 0,
    errorCount: 1,
    totalBytes: 2048,
    untrackedBytes: 512,
    subfolders: [subfolder],
    sampleUntrackedPaths: ["Photos/a.jpg"],
    sampleErrorPaths: ["Photos/b.jpg"],
    transferProgress: TransferProgress(completedBytes: 1024, totalBytes: 2048, activeJobCount: 1),
    largestLocalFiles: [localFile]
  )
  let decodedFolder = try decoder.decode(FolderSyncReport.self, from: encoder.encode(folderReport))
  #expect(decodedFolder == folderReport)
}

@Test func fileMetadataAndDriveStateRoundTripJSON() throws {
  let encoder = JSONEncoder()
  let decoder = JSONDecoder()

  let fileMeta = FileSyncMetadata(
    relativePath: "Photos/a.jpg",
    isDirectory: false,
    fileSize: 256,
    isUploaded: false,
    isUploading: false,
    isExcludedFromSync: false,
    uploadingError: "timeout"
  )
  let decodedMeta = try decoder.decode(FileSyncMetadata.self, from: encoder.encode(fileMeta))
  #expect(decodedMeta == fileMeta)

  let driveState = DriveEngineState(
    operationQueueSize: 4,
    allDownloads: 1,
    changeIDsUpToDate: true,
    largestLocalChangeID: 12345,
    fetchingChanges: false,
    recentErrors: ["ZE sample error"]
  )
  let decodedDrive = try decoder.decode(DriveEngineState.self, from: encoder.encode(driveState))
  #expect(decodedDrive == driveState)
}

@Test func parserModelsRoundTripJSON() throws {
  let encoder = JSONEncoder()
  let decoder = JSONDecoder()

  let proc = ProcessSnapshot(pid: 101, elapsedSeconds: 3600, command: "fileproviderd")
  #expect(try decoder.decode(ProcessSnapshot.self, from: encoder.encode(proc)) == proc)

  let check = SnapshotCheckResult(
    diskToFSSnapshotFailedCount: 3,
    diskToFSSnapshotTotalCount: 10,
    fsToFPSnapshotFailedCount: 0,
    fsToFPSnapshotTotalCount: 10,
    onDiskNotInFSSnapshotPaths: ["a.txt"],
    untrackedShouldBePaths: ["b.txt"],
    succeeded: false
  )
  #expect(try decoder.decode(SnapshotCheckResult.self, from: encoder.encode(check)) == check)

  let dump = DumpSummary(
    domains: [DomainInfo(id: "d1", displayName: "D1", mountPath: "/Volumes/Test/D1")],
    transferProgress: TransferProgress(completedBytes: 10, totalBytes: 20, activeJobCount: 1),
    stuckRetries: [
      StuckRetryItem(identifier: "item-1", reason: "excludedFromSync", nextRetry: "never")
    ]
  )
  #expect(try decoder.decode(DumpSummary.self, from: encoder.encode(dump)) == dump)

  let evaluated = EvaluatedItem(itemIdentifier: "24568", isUploaded: false, isUploading: true)
  #expect(try decoder.decode(EvaluatedItem.self, from: encoder.encode(evaluated)) == evaluated)
}

@Test func repairAndProcessModelsRoundTripJSON() throws {
  let encoder = JSONEncoder()
  let decoder = JSONDecoder()

  let request = RepairRequest(
    action: .retriggerUntracked,
    targetPath: "/Volumes/Test/D1/Folder",
    providerID: "google-drive",
    keepStaging: true
  )
  let step = RepairStep(id: "step-1", summary: "Stage", detail: "Move untracked files.")
  let plan = RepairPlan(
    request: request,
    steps: [step],
    affectedPaths: ["/Volumes/Test/D1/Folder/a.txt"],
    stagingPath: "/Volumes/Test/Staging"
  )
  let outcome = RepairOutcome(
    status: .previewed,
    plan: plan,
    executedSteps: [],
    verificationMessage: "Dry run preview only.",
    preservedStagingPath: nil
  )
  #expect(try decoder.decode(RepairOutcome.self, from: encoder.encode(outcome)) == outcome)

  let procResult = ProcessResult(exitCode: 0, stdout: "ok", stderr: "", timedOut: false)
  #expect(try decoder.decode(ProcessResult.self, from: encoder.encode(procResult)) == procResult)
}

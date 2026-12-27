import CloudVitalsCore
import Foundation
import Testing

private struct ReviewTestError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

private final class ReviewFakeRunner: ProcessRunning, @unchecked Sendable {
  var results: [ProcessResult] = []
  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    guard !results.isEmpty else { return ProcessResult(exitCode: 0, stdout: "", stderr: "") }
    return results.removeFirst()
  }
}

private final class ReviewFakeProcesses: ProcessInspecting, @unchecked Sendable {
  var currentUID: UInt32 = 501
  var snapshotsQueue: [[ProcessSnapshot]] = []
  var fallbackSnapshots: [ProcessSnapshot] = []
  var sentSignals: [(Int32, Int32)] = []

  func listProcesses() throws -> [ProcessSnapshot] {
    if !snapshotsQueue.isEmpty { return snapshotsQueue.removeFirst() }
    return fallbackSnapshots
  }

  func sendSignal(_ signal: Int32, to pid: Int32) throws {
    sentSignals.append((signal, pid))
  }
}

private struct ReviewFakeClock: ClockProviding {
  func now() -> Date { Date(timeIntervalSince1970: 1_700_000_000) }
  func sleep(seconds: Double) {}
}

private final class ReviewFakeFileSystem: FileSystemScanning, @unchecked Sendable {
  var cloudStorageRoot = "/Volumes/Test/Library/CloudStorage"
  var homeDirectory = "/Volumes/Test"
  var scanEntries: [FileSyncMetadata] = []
  var metadataByPath: [String: FileSyncMetadata] = [:]
  var postEvictMetadataByPath: [String: FileSyncMetadata] = [:]
  var failPostEvictMetadata = false
  var isSameVolume = true
  var existingPaths: Set<String> = []
  var createdDirs: [String] = []
  var movedItems: [(from: String, to: String)] = []
  var clonedItems: [(from: String, to: String)] = []
  var failMoveOnSource: String?
  var failRollbackOnSource: String?
  var failCloneOnDestination: String?
  var failEvictOnPath: String?
  var evictedPaths: [String] = []
  var scanCallCount = 0

  func listDomainMounts() throws -> [String] { [] }
  func availableCapacityBytes(at path: String) throws -> Int64 { 500 * 1024 * 1024 }
  func removeItem(at path: String) throws { existingPaths.remove(path) }
  func fileExists(at path: String) -> Bool { existingPaths.contains(path) }
  func sameVolume(pathA: String, pathB: String) -> Bool { isSameVolume }

  func scanFolder(at path: String) throws -> [FileSyncMetadata] {
    scanCallCount += 1
    return scanEntries
  }

  func itemMetadata(at path: String) throws -> FileSyncMetadata {
    if evictedPaths.contains(path) {
      if failPostEvictMetadata { throw ReviewTestError(message: "post-check unavailable") }
      if let post = postEvictMetadataByPath[path] { return post }
    }
    if let meta = metadataByPath[path] { return meta }
    return FileSyncMetadata(
      relativePath: URL(fileURLWithPath: path).lastPathComponent,
      isDirectory: false,
      fileSize: 1_000,
      allocatedBytes: 1_000,
      isUploaded: true,
      isUploading: false,
      isExcludedFromSync: false
    )
  }

  func createDirectory(at path: String) throws {
    createdDirs.append(path)
    existingPaths.insert(path)
  }

  func moveItem(from sourcePath: String, to destinationPath: String) throws {
    if failMoveOnSource == sourcePath || failRollbackOnSource == sourcePath {
      throw ReviewTestError(message: "move failed on \(sourcePath)")
    }
    movedItems.append((sourcePath, destinationPath))
  }

  func cloneItem(from sourcePath: String, to destinationPath: String) throws {
    if failCloneOnDestination == destinationPath {
      throw ReviewTestError(message: "clone failed on \(destinationPath)")
    }
    clonedItems.append((sourcePath, destinationPath))
  }

  func evictItem(at path: String) throws {
    if failEvictOnPath == path {
      throw ReviewTestError(message: "evict failed on \(path)")
    }
    evictedPaths.append(path)
  }
}

private struct ReviewFakeAdapter: ProviderAdapter {
  let providerID = "google-drive"
  let displayName = "Google Drive"
  let applicationName = "Google Drive"
  let extensionProcessName = "DFSFileProviderExtension"
  func readEngineState() throws -> DriveEngineState? { nil }
}

private func makeRepairMeta(
  _ path: String,
  uploaded: Bool = false,
  uploading: Bool = false,
  excluded: Bool = false,
  error: String? = nil,
  allocated: Int64 = 1_000
) -> FileSyncMetadata {
  FileSyncMetadata(
    relativePath: path,
    isDirectory: false,
    fileSize: 1_000,
    allocatedBytes: allocated,
    isUploaded: uploaded,
    isUploading: uploading,
    isExcludedFromSync: excluded,
    uploadingError: error
  )
}

@Test func retriggerStagesOnlyUntrackedFilesAndChecksSameVolume() throws {
  let fileSystem = ReviewFakeFileSystem()
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Work"
  fileSystem.scanEntries = [
    makeRepairMeta("Mixed/uploaded.pdf", uploaded: true, allocated: 0),
    makeRepairMeta("Mixed/nested/untracked.txt"),
  ]
  let engine = RepairEngine(
    runner: ReviewFakeRunner(),
    fileSystem: fileSystem,
    processes: ReviewFakeProcesses(),
    clock: ReviewFakeClock(),
    pollAttempts: 1,
    pollIntervalSeconds: 0.0
  )

  fileSystem.isSameVolume = false
  #expect(
    throws: RepairError.differentVolumes(target: target, stagingParent: "/Volumes/Test")
  ) {
    try engine.buildPlan(request: RepairRequest(action: .retriggerUntracked, targetPath: target))
  }

  fileSystem.isSameVolume = true
  let plan = try engine.buildPlan(
    request: RepairRequest(action: .retriggerUntracked, targetPath: target)
  )
  #expect(plan.affectedPaths == ["\(target)/Mixed/nested/untracked.txt"])
  let staging = try #require(plan.stagingPath)

  fileSystem.isSameVolume = false
  let crossVol = engine.execute(plan: plan, dryRun: false)
  #expect(crossVol.status == .failed)
  #expect(crossVol.verificationMessage.contains("different volumes"))

  fileSystem.isSameVolume = true
  let scansBefore = fileSystem.scanCallCount
  let outcome = engine.execute(plan: plan, dryRun: false)
  #expect(outcome.status == .succeeded)
  #expect(fileSystem.scanCallCount == scansBefore)
  #expect(fileSystem.createdDirs.contains("\(staging)/Mixed/nested"))
  #expect(
    fileSystem.movedItems.contains {
      $0.from == "\(target)/Mixed/nested/untracked.txt"
        && $0.to == "\(staging)/Mixed/nested/untracked.txt"
    }
  )
}

@Test func retriggerRollsBackOnMidFlightMoveAndCloneFailures() throws {
  let fileSystem = ReviewFakeFileSystem()
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Work"
  fileSystem.scanEntries = [makeRepairMeta("a.txt"), makeRepairMeta("b.txt")]
  let engine = RepairEngine(
    runner: ReviewFakeRunner(),
    fileSystem: fileSystem,
    processes: ReviewFakeProcesses(),
    clock: ReviewFakeClock(),
    pollAttempts: 1,
    pollIntervalSeconds: 0.0
  )
  let plan = try engine.buildPlan(
    request: RepairRequest(action: .retriggerUntracked, targetPath: target)
  )
  let staging = try #require(plan.stagingPath)

  fileSystem.failMoveOnSource = "\(target)/b.txt"
  let moveFail = engine.execute(plan: plan, dryRun: false)
  #expect(moveFail.status == .failed)
  #expect(moveFail.verificationMessage.contains("rolled back"))
  #expect(moveFail.preservedStagingPath == nil)
  #expect(!fileSystem.fileExists(at: staging))
  #expect(
    fileSystem.movedItems.contains { $0.from == "\(staging)/a.txt" && $0.to == "\(target)/a.txt" }
  )

  fileSystem.failRollbackOnSource = "\(staging)/a.txt"
  let stranded = engine.execute(plan: plan, dryRun: false)
  #expect(stranded.status == .failed)
  #expect(stranded.verificationMessage.contains("remaining in staging"))
  #expect(stranded.preservedStagingPath == staging)

  fileSystem.failMoveOnSource = nil
  fileSystem.failRollbackOnSource = nil
  fileSystem.failCloneOnDestination = "\(target)/b.txt"
  let cloneFail = engine.execute(plan: plan, dryRun: false)
  #expect(cloneFail.status == .failed)
  #expect(cloneFail.verificationMessage.contains("APFS clone"))
}

@Test func evictGuardsUnsafeStatesAndReportsReclaimedSpace() throws {
  let fileSystem = ReviewFakeFileSystem()
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Work"
  fileSystem.scanEntries = [
    makeRepairMeta("uploading.bin", uploaded: true, uploading: true),
    makeRepairMeta("errored.bin", uploaded: true, error: "quota exceeded"),
    makeRepairMeta("excluded.bin", uploaded: true, excluded: true),
  ]
  let engine = RepairEngine(
    runner: ReviewFakeRunner(),
    fileSystem: fileSystem,
    processes: ReviewFakeProcesses(),
    clock: ReviewFakeClock()
  )
  #expect(throws: RepairError.nothingToEvict(target)) {
    try engine.buildPlan(request: RepairRequest(action: .evictUploaded, targetPath: target))
  }

  let fileA = "\(target)/a.bin"
  fileSystem.postEvictMetadataByPath[fileA] = makeRepairMeta("a.bin", uploaded: true, allocated: 0)
  let singlePlan = RepairPlan(
    request: RepairRequest(action: .evictUploaded, targetPath: target),
    steps: [],
    affectedPaths: [fileA]
  )
  let okOutcome = engine.execute(plan: singlePlan, dryRun: false)
  #expect(okOutcome.status == .succeeded)
  #expect(okOutcome.verificationMessage.contains("reclaiming 1.0 KB"))

  // Post-eviction metadata throw tracks unverifiedCount instead of assuming 0 bytes.
  fileSystem.evictedPaths.removeAll()
  fileSystem.failPostEvictMetadata = true
  let unverifiedOutcome = engine.execute(plan: singlePlan, dryRun: false)
  #expect(unverifiedOutcome.status == .succeeded)
  #expect(unverifiedOutcome.verificationMessage.contains("verified 0 B reclaimed"))
  #expect(unverifiedOutcome.verificationMessage.contains("1 file(s) could not be re-verified"))
}

@Test func evictReportsPartialCountsOnMidBatchFailure() {
  let fileSystem = ReviewFakeFileSystem()
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Work"
  let fileA = "\(target)/a.bin"
  let fileB = "\(target)/b.bin"
  let engine = RepairEngine(
    runner: ReviewFakeRunner(),
    fileSystem: fileSystem,
    processes: ReviewFakeProcesses(),
    clock: ReviewFakeClock()
  )
  let twoPlan = RepairPlan(
    request: RepairRequest(action: .evictUploaded, targetPath: target),
    steps: [],
    affectedPaths: [fileA, fileB]
  )

  fileSystem.metadataByPath[fileB] = makeRepairMeta("b.bin", uploaded: true, uploading: true)
  let guardFail = engine.execute(plan: twoPlan, dryRun: false)
  #expect(guardFail.status == .failed)
  #expect(guardFail.verificationMessage.contains("evicted 1 earlier file(s)"))

  fileSystem.evictedPaths.removeAll()
  fileSystem.metadataByPath.removeValue(forKey: fileB)
  fileSystem.failEvictOnPath = fileB
  let throwFail = engine.execute(plan: twoPlan, dryRun: false)
  #expect(throwFail.status == .failed)
  #expect(throwFail.verificationMessage.contains("after evicting 1 file(s)"))
}

@Test func repairErrorLocalizedDescriptionsCoverAllCases() {
  let cases: [RepairError] = [
    .missingTargetPath,
    .pathOutsideCloudStorage("/tmp/foo"),
    .differentVolumes(target: "/Volumes/Ext/Drive", stagingParent: "/Volumes/Test"),
    .nothingUntracked("/tmp/a"),
    .nothingToEvict("/tmp/b"),
    .insufficientDiskSpace(requiredBytes: 100_000_000, availableBytes: 5_000),
    .missingProviderID,
    .unknownProvider("box"),
    .processNotFound("fileproviderd"),
  ]
  for err in cases {
    #expect(!(err.errorDescription ?? "").isEmpty)
  }
  #expect(
    RepairError.pathOutsideCloudStorage("/tmp/foo").localizedDescription
      .contains("~/Library/CloudStorage")
  )
}

@Test func bounceAndRestartScopeProcessesByCurrentUID() throws {
  let runner = ReviewFakeRunner()
  runner.results = [
    ProcessResult(exitCode: 0, stdout: "", stderr: ""),
    ProcessResult(exitCode: 0, stdout: "", stderr: ""),
  ]
  let processes = ReviewFakeProcesses()
  processes.currentUID = 501
  processes.fallbackSnapshots = [
    ProcessSnapshot(pid: 888, elapsedSeconds: 60, command: "fileproviderd", uid: 502),
    ProcessSnapshot(pid: 101, elapsedSeconds: 60, command: "fileproviderd", uid: 501),
  ]
  let engine = RepairEngine(
    runner: runner,
    fileSystem: ReviewFakeFileSystem(),
    processes: processes,
    clock: ReviewFakeClock(),
    adapters: [ReviewFakeAdapter()],
    pollAttempts: 1,
    pollIntervalSeconds: 0.0
  )
  let bouncePlan = try engine.buildPlan(request: RepairRequest(action: .bounceFileProvider))
  #expect(bouncePlan.steps[0].detail.contains("101"))

  processes.snapshotsQueue = [
    [
      ProcessSnapshot(pid: 300, elapsedSeconds: 60, command: "DFSFileProviderExtension", uid: 501),
      ProcessSnapshot(pid: 999, elapsedSeconds: 60, command: "DFSFileProviderExtension", uid: 502),
    ],
    [ProcessSnapshot(pid: 300, elapsedSeconds: 61, command: "DFSFileProviderExtension", uid: 501)],
    [],
    [ProcessSnapshot(pid: 400, elapsedSeconds: 1, command: "DFSFileProviderExtension", uid: 501)],
  ]
  let restartPlan = try engine.buildPlan(
    request: RepairRequest(action: .restartProvider, providerID: "google-drive")
  )
  #expect(engine.execute(plan: restartPlan, dryRun: false).status == .succeeded)
  #expect(processes.sentSignals.count == 1)
  #expect(processes.sentSignals[0] == (15, 300))
}

@Test func restartProviderFallbackSigtermWaitsForExit() throws {
  let runner = ReviewFakeRunner()
  runner.results = [
    ProcessResult(exitCode: 1, stdout: "", stderr: "osascript failed"),
    ProcessResult(exitCode: 0, stdout: "", stderr: ""),
  ]
  let processes = ReviewFakeProcesses()
  processes.currentUID = 501
  processes.snapshotsQueue = [
    [ProcessSnapshot(pid: 500, elapsedSeconds: 60, command: "DFSFileProviderExtension", uid: 501)],
    [],
    [ProcessSnapshot(pid: 600, elapsedSeconds: 1, command: "DFSFileProviderExtension", uid: 501)],
  ]
  let engine = RepairEngine(
    runner: runner,
    fileSystem: ReviewFakeFileSystem(),
    processes: processes,
    clock: ReviewFakeClock(),
    adapters: [ReviewFakeAdapter()],
    pollAttempts: 1,
    pollIntervalSeconds: 0.0
  )
  let restartPlan = try engine.buildPlan(
    request: RepairRequest(action: .restartProvider, providerID: "google-drive")
  )
  let outcome = engine.execute(plan: restartPlan, dryRun: false)
  #expect(outcome.status == .succeeded)
  #expect(outcome.verificationMessage.contains("PID 600"))
  #expect(processes.sentSignals.count == 1)
  #expect(processes.sentSignals[0] == (15, 500))
}

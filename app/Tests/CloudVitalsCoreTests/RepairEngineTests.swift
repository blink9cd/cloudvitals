import CloudVitalsCore
import Foundation
import Testing

private struct TestSeamError: Error, Equatable { let message: String }

private struct RunnerCall: Equatable {
  let executable: String
  let arguments: [String]
}

private final class FakeRunner: ProcessRunning, @unchecked Sendable {
  var results: [Result<ProcessResult, Error>] = []
  var calls: [RunnerCall] = []

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    calls.append(RunnerCall(executable: executable, arguments: arguments))
    guard !results.isEmpty else { return ProcessResult(exitCode: 0, stdout: "", stderr: "") }
    return try results.removeFirst().get()
  }
}

private final class FakeProcesses: ProcessInspecting, @unchecked Sendable {
  var snapshotsQueue: [Result<[ProcessSnapshot], Error>] = []
  var fallbackSnapshots: [ProcessSnapshot] = []
  var sentSignals: [(signal: Int32, pid: Int32)] = []
  var sendSignalError: Error?

  func listProcesses() throws -> [ProcessSnapshot] {
    if !snapshotsQueue.isEmpty { return try snapshotsQueue.removeFirst().get() }
    return fallbackSnapshots
  }

  func sendSignal(_ signal: Int32, to pid: Int32) throws {
    sentSignals.append((signal, pid))
    if let sendSignalError { throw sendSignalError }
  }
}

private final class FakeClock: ClockProviding, @unchecked Sendable {
  var currentDate = Date(timeIntervalSince1970: 1_700_000_000)
  var sleeps: [Double] = []
  func now() -> Date { currentDate }
  func sleep(seconds: Double) { sleeps.append(seconds) }
}

private final class FakeFileSystem: FileSystemScanning, @unchecked Sendable {
  var cloudStorageRoot = "/Volumes/Test/Library/CloudStorage"
  var homeDirectory = "/Volumes/Test"
  var scanEntries: [FileSyncMetadata] = []
  var metadataSequence: [String: [FileSyncMetadata]] = [:]
  var availableBytes: Int64 = 500 * 1024 * 1024
  var existingPaths: Set<String> = []
  var movedItems: [(from: String, to: String)] = []
  var clonedItems: [(from: String, to: String)] = []
  var removedItems: [String] = []
  var createDirError: Error?
  var cloneError: Error?

  func listDomainMounts() throws -> [String] { [] }
  func scanFolder(at path: String) throws -> [FileSyncMetadata] { scanEntries }
  func availableCapacityBytes(at path: String) throws -> Int64 { availableBytes }
  func fileExists(at path: String) -> Bool { existingPaths.contains(path) }
  func evictItem(at path: String) throws {}

  func itemMetadata(at path: String) throws -> FileSyncMetadata {
    if var queue = metadataSequence[path], !queue.isEmpty {
      let next = queue.removeFirst()
      metadataSequence[path] = queue
      return next
    }
    return makeMeta(URL(fileURLWithPath: path).lastPathComponent)
  }

  func moveItem(from sourcePath: String, to destinationPath: String) throws {
    movedItems.append((sourcePath, destinationPath))
  }

  func cloneItem(from sourcePath: String, to destinationPath: String) throws {
    clonedItems.append((sourcePath, destinationPath))
    if let cloneError { throw cloneError }
  }

  func createDirectory(at path: String) throws {
    if let createDirError { throw createDirError }
    existingPaths.insert(path)
  }

  func removeItem(at path: String) throws {
    removedItems.append(path)
    existingPaths.remove(path)
  }
}

private struct FakeAdapter: ProviderAdapter {
  let providerID: String
  let displayName: String
  let applicationName: String
  let extensionProcessName: String
  func readEngineState() throws -> DriveEngineState? { nil }
}

private func makeMeta(
  _ path: String,
  isDir: Bool = false,
  uploaded: Bool = false,
  uploading: Bool = false
) -> FileSyncMetadata {
  FileSyncMetadata(
    relativePath: path,
    isDirectory: isDir,
    fileSize: isDir ? 0 : 128,
    isUploaded: uploaded,
    isUploading: uploading,
    isExcludedFromSync: false
  )
}

private func makeEngine(
  runner: FakeRunner = FakeRunner(),
  fileSystem: FakeFileSystem = FakeFileSystem(),
  processes: FakeProcesses = FakeProcesses(),
  clock: FakeClock = FakeClock(),
  adapters: [any ProviderAdapter] = [],
  pollAttempts: Int = 3
) -> RepairEngine {
  RepairEngine(
    runner: runner,
    fileSystem: fileSystem,
    processes: processes,
    clock: clock,
    adapters: adapters,
    pollAttempts: pollAttempts,
    pollIntervalSeconds: 0.25
  )
}

@Test func dryRunPerformsZeroMutationsAndReturnsPreviewed() throws {
  let runner = FakeRunner()
  let fileSystem = FakeFileSystem()
  let processes = FakeProcesses()
  let clock = FakeClock()
  let daemon = ProcessSnapshot(pid: 101, elapsedSeconds: 300, command: "/usr/sbin/fileproviderd")
  processes.fallbackSnapshots = [daemon]
  let engine = makeEngine(
    runner: runner,
    fileSystem: fileSystem,
    processes: processes,
    clock: clock
  )

  let plan = try engine.buildPlan(request: RepairRequest(action: .bounceFileProvider))
  let outcome = engine.execute(plan: plan, dryRun: true)

  #expect(outcome.status == .previewed)
  #expect(outcome.executedSteps.isEmpty)
  #expect(processes.sentSignals.isEmpty)
  #expect(runner.calls.isEmpty)
  #expect(clock.sleeps.isEmpty)
  #expect(fileSystem.movedItems.isEmpty)
}

@Test func bounceFileProviderValidatesSignalsAndVerifiesRespawn() throws {
  let processes = FakeProcesses()
  let clock = FakeClock()
  let engine = makeEngine(processes: processes, clock: clock)

  #expect(throws: RepairError.processNotFound("fileproviderd")) {
    try engine.buildPlan(request: RepairRequest(action: .bounceFileProvider))
  }

  processes.snapshotsQueue = [
    .success([ProcessSnapshot(pid: 101, elapsedSeconds: 300, command: "fileproviderd")]),
    .success([ProcessSnapshot(pid: 101, elapsedSeconds: 300, command: "fileproviderd")]),
    .success([ProcessSnapshot(pid: 101, elapsedSeconds: 301, command: "fileproviderd")]),
    .success([ProcessSnapshot(pid: 202, elapsedSeconds: 1, command: "fileproviderd")]),
  ]
  let plan = try engine.buildPlan(request: RepairRequest(action: .bounceFileProvider))
  let outcome = engine.execute(plan: plan, dryRun: false)

  #expect(outcome.status == .succeeded)
  #expect(outcome.executedSteps == ["signal-fileproviderd", "verify-fileproviderd-respawn"])
  #expect(processes.sentSignals.count == 1)
  #expect(processes.sentSignals[0] == (15, 101))
  #expect(clock.sleeps == [0.25, 0.25])
}

@Test func bounceFileProviderHandlesTimeoutMissingAndSignalError() {
  let processes = FakeProcesses()
  let engine = makeEngine(processes: processes, pollAttempts: 2)
  let plan = RepairPlan(request: RepairRequest(action: .bounceFileProvider), steps: [])

  #expect(engine.execute(plan: plan, dryRun: false).status == .failed)

  let daemon = ProcessSnapshot(pid: 101, elapsedSeconds: 50, command: "fileproviderd")
  processes.fallbackSnapshots = [daemon]
  let timeoutOutcome = engine.execute(plan: plan, dryRun: false)
  #expect(timeoutOutcome.status == .failed)
  #expect(timeoutOutcome.executedSteps == ["signal-fileproviderd"])

  processes.sendSignalError = TestSeamError(message: "EPERM")
  #expect(engine.execute(plan: plan, dryRun: false).status == .failed)
}

@Test func retriggerUntrackedValidationErrors() {
  let fileSystem = FakeFileSystem()
  let engine = makeEngine(fileSystem: fileSystem)
  let spoof = "/Volumes/Test/Library/CloudStorageOther/Folder"
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Work"

  #expect(throws: RepairError.missingTargetPath) {
    try engine.buildPlan(request: RepairRequest(action: .retriggerUntracked, targetPath: nil))
  }
  #expect(throws: RepairError.missingTargetPath) {
    try engine.buildPlan(request: RepairRequest(action: .retriggerUntracked, targetPath: "   "))
  }
  #expect(throws: RepairError.pathOutsideCloudStorage(spoof)) {
    try engine.buildPlan(request: RepairRequest(action: .retriggerUntracked, targetPath: spoof))
  }

  fileSystem.scanEntries = [makeMeta("Done/a.txt", uploaded: true), makeMeta("Dir", isDir: true)]
  #expect(throws: RepairError.nothingUntracked(target)) {
    try engine.buildPlan(request: RepairRequest(action: .retriggerUntracked, targetPath: target))
  }

  fileSystem.scanEntries = [makeMeta("Photos/a.jpg")]
  fileSystem.availableBytes = 1024
  let expected = RepairError.insufficientDiskSpace(
    requiredBytes: 100 * 1024 * 1024,
    availableBytes: 1024
  )
  #expect(throws: expected) {
    try engine.buildPlan(request: RepairRequest(action: .retriggerUntracked, targetPath: target))
  }
}

@Test func retriggerUntrackedStagesClonesVerifiesAndCleansUp() throws {
  let fileSystem = FakeFileSystem()
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Work"
  fileSystem.scanEntries = [makeMeta("Photos/a.jpg"), makeMeta("Docs/b.pdf")]
  fileSystem.metadataSequence["\(target)/Photos/a.jpg"] = [
    makeMeta("a.jpg"),
    makeMeta("a.jpg", uploading: true),
  ]
  fileSystem.metadataSequence["\(target)/Docs/b.pdf"] = [
    makeMeta("b.pdf", uploaded: true),
    makeMeta("b.pdf", uploaded: true),
  ]

  let engine = makeEngine(fileSystem: fileSystem)
  let plan = try engine.buildPlan(
    request: RepairRequest(action: .retriggerUntracked, targetPath: target, keepStaging: false)
  )
  #expect(plan.affectedPaths == ["\(target)/Docs/b.pdf", "\(target)/Photos/a.jpg"])
  let staging = try #require(plan.stagingPath)
  #expect(staging.hasPrefix("/Volumes/Test/CloudVitals-Staging-1700000000-"))
  #expect(staging.count == "/Volumes/Test/CloudVitals-Staging-1700000000-".count + 8)

  let outcome = engine.execute(plan: plan, dryRun: false)
  #expect(outcome.status == .succeeded)
  #expect(outcome.preservedStagingPath == nil)
  #expect(
    outcome.executedSteps == [
      "stage-untracked", "clone-back", "verify-upload", "cleanup-staging",
    ]
  )
  #expect(fileSystem.removedItems == [staging])
}

@Test func retriggerUntrackedPreservesStagingOnKeepTimeoutAndError() throws {
  let fileSystem = FakeFileSystem()
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Work"
  fileSystem.scanEntries = [makeMeta("a.jpg")]
  fileSystem.metadataSequence["\(target)/a.jpg"] = [makeMeta("a.jpg", uploaded: true)]
  let engine = makeEngine(fileSystem: fileSystem, pollAttempts: 2)

  let keepPlan = try engine.buildPlan(
    request: RepairRequest(action: .retriggerUntracked, targetPath: target, keepStaging: true)
  )
  let keepOutcome = engine.execute(plan: keepPlan, dryRun: false)
  #expect(keepOutcome.status == .succeeded)
  #expect(keepOutcome.preservedStagingPath == keepPlan.stagingPath)

  fileSystem.metadataSequence.removeAll()
  let timeoutOutcome = engine.execute(plan: keepPlan, dryRun: false)
  #expect(timeoutOutcome.status == .failed)
  #expect(timeoutOutcome.preservedStagingPath == keepPlan.stagingPath)

  fileSystem.cloneError = TestSeamError(message: "EXDEV")
  let cloneFail = engine.execute(plan: keepPlan, dryRun: false)
  #expect(cloneFail.status == .failed)
  #expect(cloneFail.preservedStagingPath == nil)

  fileSystem.existingPaths.removeAll()
  fileSystem.cloneError = nil
  fileSystem.createDirError = TestSeamError(message: "EACCES")
  let mkdirFail = engine.execute(plan: keepPlan, dryRun: false)
  #expect(mkdirFail.status == .failed)
  #expect(mkdirFail.preservedStagingPath == nil)

  let invalidPlan = RepairPlan(request: RepairRequest(action: .retriggerUntracked), steps: [])
  #expect(engine.execute(plan: invalidPlan, dryRun: false).status == .failed)
}

@Test func restartProviderAppleScriptAndSigtermFallback() throws {
  let adapter = FakeAdapter(
    providerID: "google-drive", displayName: "Google Drive",
    applicationName: "Google Drive", extensionProcessName: "GoogleDriveFPExt"
  )
  let runner = FakeRunner()
  let processes = FakeProcesses()
  let engine = makeEngine(
    runner: runner,
    processes: processes,
    adapters: [adapter],
    pollAttempts: 2
  )

  #expect(throws: RepairError.missingProviderID) {
    try engine.buildPlan(request: RepairRequest(action: .restartProvider, providerID: nil))
  }
  #expect(throws: RepairError.unknownProvider("dropbox")) {
    try engine.buildPlan(request: RepairRequest(action: .restartProvider, providerID: "dropbox"))
  }

  let plan = try engine.buildPlan(
    request: RepairRequest(action: .restartProvider, providerID: "google-drive")
  )
  processes.snapshotsQueue = [
    .success([ProcessSnapshot(pid: 300, elapsedSeconds: 90, command: "GoogleDriveFPExt")]),
    .success([]),
    .success([ProcessSnapshot(pid: 400, elapsedSeconds: 1, command: "Google Drive")]),
  ]
  runner.results = [
    .success(ProcessResult(exitCode: 0, stdout: "", stderr: "")),
    .success(ProcessResult(exitCode: 0, stdout: "", stderr: "")),
  ]
  #expect(engine.execute(plan: plan, dryRun: false).status == .succeeded)
  #expect(processes.sentSignals.isEmpty)

  processes.snapshotsQueue = [
    .success([ProcessSnapshot(pid: 400, elapsedSeconds: 90, command: "GoogleDriveFPExt")]),
    .success([]),
    .success([ProcessSnapshot(pid: 500, elapsedSeconds: 1, command: "GoogleDriveFPExt")]),
  ]
  runner.results = [
    .success(ProcessResult(exitCode: 1, stdout: "", stderr: "User canceled. (-128)")),
    .success(ProcessResult(exitCode: 0, stdout: "", stderr: "")),
  ]
  #expect(engine.execute(plan: plan, dryRun: false).status == .succeeded)
  #expect(processes.sentSignals.count == 1)
  #expect(processes.sentSignals[0] == (15, 400))
}

@Test func restartProviderFailurePaths() throws {
  let adapter = FakeAdapter(
    providerID: "google-drive", displayName: "Google Drive",
    applicationName: "Google Drive", extensionProcessName: "GoogleDriveFPExt"
  )
  let runner = FakeRunner()
  let processes = FakeProcesses()
  let engine = makeEngine(
    runner: runner,
    processes: processes,
    adapters: [adapter],
    pollAttempts: 2
  )
  let plan = try engine.buildPlan(
    request: RepairRequest(action: .restartProvider, providerID: "google-drive")
  )

  let extProc = ProcessSnapshot(pid: 500, elapsedSeconds: 90, command: "GoogleDriveFPExt")
  processes.fallbackSnapshots = [extProc]
  runner.results = [
    .success(ProcessResult(exitCode: 0, stdout: "", stderr: "")),
    .success(ProcessResult(exitCode: 1, stdout: "", stderr: "Unable to find application")),
  ]
  #expect(engine.execute(plan: plan, dryRun: false).status == .failed)

  runner.results = [
    .success(ProcessResult(exitCode: 0, stdout: "", stderr: "")),
    .success(ProcessResult(exitCode: 0, stdout: "", stderr: "")),
  ]
  #expect(engine.execute(plan: plan, dryRun: false).status == .failed)

  runner.results = [.failure(TestSeamError(message: "launch failed"))]
  #expect(engine.execute(plan: plan, dryRun: false).status == .failed)

  let unknown = RepairPlan(
    request: RepairRequest(action: .restartProvider, providerID: "missing"),
    steps: []
  )
  #expect(engine.execute(plan: unknown, dryRun: false).status == .failed)
}

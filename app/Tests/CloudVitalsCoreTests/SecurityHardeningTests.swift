import CloudVitalsCore
import Foundation
import Testing

private final class StubProcesses: ProcessInspecting, @unchecked Sendable {
  var snapshots: [ProcessSnapshot] = []
  var sentSignals: [(signal: Int32, pid: Int32)] = []

  func listProcesses() throws -> [ProcessSnapshot] { snapshots }

  func sendSignal(_ signal: Int32, to pid: Int32) throws {
    sentSignals.append((signal, pid))
  }
}

private final class StubRunner: ProcessRunning, @unchecked Sendable {
  var results: [ProcessResult] = []
  var calls: [(executable: String, arguments: [String])] = []

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    calls.append((executable, arguments))
    guard !results.isEmpty else { return ProcessResult(exitCode: 0, stdout: "", stderr: "") }
    return results.removeFirst()
  }
}

private final class StubFileSystem: FileSystemScanning, @unchecked Sendable {
  var homeDirectory: String
  var cloudStorageRoot: String
  var scanEntries: [FileSyncMetadata] = []
  var availableBytes: Int64 = 500 * 1024 * 1024
  var movedItems: [(String, String)] = []
  var removedItems: [String] = []

  init(homeDirectory: String = "/Volumes/Test") {
    self.homeDirectory = homeDirectory
    self.cloudStorageRoot = "\(homeDirectory)/Library/CloudStorage"
  }

  func listDomainMounts() throws -> [String] { [] }
  func scanFolder(at path: String) throws -> [FileSyncMetadata] { scanEntries }
  func itemMetadata(at path: String) throws -> FileSyncMetadata {
    FileSyncMetadata(
      relativePath: URL(fileURLWithPath: path).lastPathComponent,
      isDirectory: false,
      fileSize: 10,
      isUploaded: true,
      isUploading: false,
      isExcludedFromSync: false
    )
  }
  func availableCapacityBytes(at path: String) throws -> Int64 { availableBytes }
  func moveItem(from sourcePath: String, to destinationPath: String) throws {
    movedItems.append((sourcePath, destinationPath))
  }
  func cloneItem(from sourcePath: String, to destinationPath: String) throws {}
  func createDirectory(at path: String) throws {}
  func removeItem(at path: String) throws { removedItems.append(path) }
  func fileExists(at path: String) -> Bool { false }
}

private struct StubClock: ClockProviding {
  func now() -> Date { Date(timeIntervalSince1970: 1_700_000_000) }
  func sleep(seconds: Double) {}
}

private struct StubAdapter: ProviderAdapter {
  let providerID = "quoted-drive"
  let displayName = "Quoted Drive"
  let applicationName = "Drive \"Injected\" App"
  let extensionProcessName = "QuotedDriveFPExt"
  func readEngineState() throws -> DriveEngineState? { nil }
}

@Test func parsersRejectNonPositivePIDs() {
  let psTable = """
      PID  %CPU %MEM ELAPSED COMM
        0   0.0  0.0   00:10 /sbin/kernel
       -1   0.0  0.0   00:10 /bin/negative
      101   1.0  0.5   00:10 /usr/sbin/fileproviderd
    """
  let snapshots = ProcessParser.parseProcessTable(psTable)
  #expect(snapshots.map(\.pid) == [101])

  let dumpOutput = """
    ==== com.example.zero ====
      extension: alive (0)
    ==== com.example.neg ====
      extension: alive (-5)
    """
  let summary = FileProviderParsers.parseDumpSummary(dumpOutput)
  #expect(summary.domains.count == 2)
  #expect(summary.domains[0].extensionPID == nil)
  #expect(summary.domains[1].extensionPID == nil)
}

@Test func repairEngineGuardsNonPositivePIDsBeforeSignaling() {
  let processes = StubProcesses()
  processes.snapshots = [
    ProcessSnapshot(pid: 0, elapsedSeconds: 10, command: "/usr/sbin/fileproviderd")
  ]
  let runner = StubRunner()
  let adapter = StubAdapter()
  let engine = RepairEngine(
    runner: runner,
    fileSystem: StubFileSystem(),
    processes: processes,
    clock: StubClock(),
    adapters: [adapter],
    pollAttempts: 1,
    pollIntervalSeconds: 0.0
  )

  let bouncePlan = RepairPlan(request: RepairRequest(action: .bounceFileProvider), steps: [])
  let bounceOutcome = engine.execute(plan: bouncePlan, dryRun: false)
  #expect(bounceOutcome.status == .failed)
  #expect(processes.sentSignals.isEmpty)

  processes.snapshots = [
    ProcessSnapshot(pid: 0, elapsedSeconds: 10, command: "QuotedDriveFPExt"),
    ProcessSnapshot(pid: -2, elapsedSeconds: 10, command: "QuotedDriveFPExt"),
  ]
  runner.results = [
    ProcessResult(exitCode: 1, stdout: "", stderr: "osascript failed"),
    ProcessResult(exitCode: 1, stdout: "", stderr: "open failed"),
  ]
  let restartPlan = RepairPlan(
    request: RepairRequest(action: .restartProvider, providerID: adapter.providerID),
    steps: []
  )
  _ = engine.execute(plan: restartPlan, dryRun: false)
  #expect(processes.sentSignals.isEmpty)
}

@Test func repairEnginePassesAppleScriptApplicationNameViaArgv() {
  let runner = StubRunner()
  runner.results = [
    ProcessResult(exitCode: 0, stdout: "", stderr: ""),
    ProcessResult(exitCode: 1, stdout: "", stderr: "stop after quit"),
  ]
  let adapter = StubAdapter()
  let engine = RepairEngine(
    runner: runner,
    fileSystem: StubFileSystem(),
    processes: StubProcesses(),
    clock: StubClock(),
    adapters: [adapter],
    pollAttempts: 1,
    pollIntervalSeconds: 0.0
  )
  let plan = RepairPlan(
    request: RepairRequest(action: .restartProvider, providerID: adapter.providerID),
    steps: []
  )
  _ = engine.execute(plan: plan, dryRun: false)

  #expect(runner.calls.first?.executable == "/usr/bin/osascript")
  #expect(
    runner.calls.first?.arguments == [
      "-e", "on run argv",
      "-e", "tell application (item 1 of argv) to quit",
      "-e", "end run",
      "--",
      adapter.applicationName,
    ]
  )
}

@Test func repairEngineRejectsSymlinkEscapeAndBadTopLevelComponents() throws {
  let tempRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("cloudvitals-symlink-\(UUID().uuidString)", isDirectory: true)
  let cloudRoot = tempRoot.appendingPathComponent("Library/CloudStorage", isDirectory: true)
  let outsideDir = tempRoot.appendingPathComponent("Outside", isDirectory: true)
  try FileManager.default.createDirectory(at: cloudRoot, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: tempRoot) }

  let escapeLink = cloudRoot.appendingPathComponent("EscapeLink")
  try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outsideDir)

  let fileSystem = StubFileSystem(homeDirectory: tempRoot.path)
  let engine = RepairEngine(
    runner: StubRunner(),
    fileSystem: fileSystem,
    processes: StubProcesses(),
    clock: StubClock()
  )

  #expect(throws: RepairError.pathOutsideCloudStorage(escapeLink.path)) {
    try engine.buildPlan(
      request: RepairRequest(action: .retriggerUntracked, targetPath: escapeLink.path)
    )
  }

  let validTarget = cloudRoot.appendingPathComponent("Drive", isDirectory: true)
  try FileManager.default.createDirectory(at: validTarget, withIntermediateDirectories: true)
  for badRelative in ["", ".", "..", "../escape.txt", "/leading.txt"] {
    let badEntry = FileSyncMetadata(
      relativePath: badRelative,
      isDirectory: false,
      fileSize: 10,
      isUploaded: false,
      isUploading: false,
      isExcludedFromSync: false
    )
    fileSystem.scanEntries = [badEntry]
    #expect(throws: RepairError.pathOutsideCloudStorage(badRelative)) {
      try engine.buildPlan(
        request: RepairRequest(action: .retriggerUntracked, targetPath: validTarget.path)
      )
    }
  }
}

@Test func executeRetriggerRevalidatesPlanBeforeMutation() {
  let fileSystem = StubFileSystem()
  let engine = RepairEngine(
    runner: StubRunner(),
    fileSystem: fileSystem,
    processes: StubProcesses(),
    clock: StubClock()
  )
  let validTarget = "/Volumes/Test/Library/CloudStorage/Drive/Work"
  let validStaging = "/Volumes/Test/CloudVitals-Staging-1700000000-abcdef12"

  let forgedPlans = [
    // Target outside CloudStorage
    RepairPlan(
      request: RepairRequest(action: .retriggerUntracked, targetPath: "/Volumes/Test/Outside"),
      steps: [],
      affectedPaths: ["/Volumes/Test/Outside/a.txt"],
      stagingPath: validStaging
    ),
    // Staging outside home staging prefix
    RepairPlan(
      request: RepairRequest(action: .retriggerUntracked, targetPath: validTarget),
      steps: [],
      affectedPaths: ["\(validTarget)/a.txt"],
      stagingPath: "/Volumes/Test/ImportantData"
    ),
    // Staging with nested subdirectory
    RepairPlan(
      request: RepairRequest(action: .retriggerUntracked, targetPath: validTarget),
      steps: [],
      affectedPaths: ["\(validTarget)/a.txt"],
      stagingPath: "\(validStaging)/nested"
    ),
    // Affected path escaping via ..
    RepairPlan(
      request: RepairRequest(action: .retriggerUntracked, targetPath: validTarget),
      steps: [],
      affectedPaths: ["\(validTarget)/../Other/secret.txt"],
      stagingPath: validStaging
    ),
    // Affected path not a direct child (nested)
    RepairPlan(
      request: RepairRequest(action: .retriggerUntracked, targetPath: validTarget),
      steps: [],
      affectedPaths: ["\(validTarget)/Sub/file.txt"],
      stagingPath: validStaging
    ),
  ]

  for forged in forgedPlans {
    let outcome = engine.execute(plan: forged, dryRun: false)
    #expect(outcome.status == .failed)
  }
  #expect(fileSystem.movedItems.isEmpty)
  #expect(fileSystem.removedItems.isEmpty)
}

@Test func processParserHandlesElapsedTimeOverflowSafely() {
  #expect(ProcessParser.parseElapsedSeconds("9223372036854775807:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("153722867280912930:59") == nil)
  #expect(ProcessParser.parseElapsedSeconds("9223372036854775807-00:00:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("9223372036854775807:00:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("106751991167300-16:00:00") == nil)
  #expect(ProcessParser.parseElapsedSeconds("106751991167300-15:30:08") == nil)
  #expect(ProcessParser.parseElapsedSeconds("106751991167300-15:30:07") == Int.max)
}

@Test func diagnosticsEnginePosixQuotesPathsAndExtensionIDs() {
  let path = "/Volumes/Test/O'Brien's $(whoami) Drive"
  let check = SnapshotCheckResult(
    diskToFSSnapshotFailedCount: 1,
    diskToFSSnapshotTotalCount: 10,
    onDiskNotInFSSnapshotPaths: ["a.txt"],
    succeeded: false
  )
  let ext = ExtensionStatus(id: "com.evil.$(id);'x'", isEnabled: false)
  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [],
    snapshotCheck: check,
    dumpSummary: nil,
    driveState: nil,
    targetPath: path,
    extensions: [ext]
  )

  let drift = report.findings.first { $0.code == .snapshotDrift }
  #expect(
    drift?.cliCommand
      == "cloudvitals fix --action retrigger-untracked --path '/Volumes/Test/O'\\''Brien'\\''s $(whoami) Drive' --yes"
  )
  let disabled = report.findings.first { $0.code == .disabledExtension }
  #expect(disabled?.cliCommand == "pluginkit -e use -i 'com.evil.$(id);'\\''x'\\'''")
}

@Test func cliRouterRejectsNulBytesInOptionValues() {
  #expect(
    CLIRouter.parse(arguments: ["doctor", "--path", "/Volumes/Test/bad\0path"])
      == .failure(.invalidValue(option: "--path", value: "/Volumes/Test/bad\0path"))
  )
  #expect(
    CLIRouter.parse(arguments: ["doctor", "--provider", "google\0drive"])
      == .failure(.invalidValue(option: "--provider", value: "google\0drive"))
  )
  #expect(
    CLIRouter.parse(arguments: ["status", "--path", "/tmp/a\0b"])
      == .failure(.invalidValue(option: "--path", value: "/tmp/a\0b"))
  )
}

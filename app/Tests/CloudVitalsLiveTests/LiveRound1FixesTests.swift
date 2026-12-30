import CloudVitalsCore
import CloudVitalsLive
import Foundation
import Testing

@Suite("CloudVitalsLive Round 1 Review Fixes Tests")
struct LiveRound1FixesTests {
  @Test func lintFolderSkipsAppleMediaBundlesUnderICloudDrive() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-icloud-lint-\(UUID().uuidString)", isDirectory: true)
    let cloudDocs = tempHome.appendingPathComponent(
      "Library/Mobile Documents/com~apple~CloudDocs",
      isDirectory: true
    )
    let tvBundle = cloudDocs.appendingPathComponent("TV Library.tvlibrary", isDirectory: true)
    try FileManager.default.createDirectory(at: tvBundle, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    try Data("x".utf8).write(to: tvBundle.appendingPathComponent("._ignored.tvdb"))
    try Data("y".utf8).write(to: cloudDocs.appendingPathComponent("._visible.txt"))

    let runner = Round1StubRunner()
    let service = CloudVitalsService(
      runner: runner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: runner),
      clock: LiveClock(),
      adapters: []
    )
    let blockers = try service.lintFolder(path: cloudDocs.path)
    #expect(blockers.map(\.relativePath) == ["._visible.txt"])
  }

  @Test func inspectFolderMatchesDomainTransferProgress() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-domain-prog-\(UUID().uuidString)", isDirectory: true)
    let driveMount = tempHome.appendingPathComponent(
      "Library/CloudStorage/GoogleDrive-work", isDirectory: true
    )
    let otherMount = tempHome.appendingPathComponent(
      "Library/CloudStorage/OneDrive-Personal", isDirectory: true
    )
    let unmatchedDir = tempHome.appendingPathComponent(
      "Library/CloudStorage/UnmatchedCloud", isDirectory: true
    )
    try FileManager.default.createDirectory(at: driveMount, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: otherMount, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: unmatchedDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    try Data("a".utf8).write(to: driveMount.appendingPathComponent("a.txt"))
    try Data("b".utf8).write(to: unmatchedDir.appendingPathComponent("b.txt"))

    let dumpOutput = """
      ==== com.google.drivefs.fpext (Google Drive) ====
        mount: \(driveMount.path)
        extension: alive (100)
        Completed: 100 of 400
        fs->fp: upload 1
      ==== com.microsoft.OneDrive.FileProvider (OneDrive) ====
        mount: \(otherMount.path)
        extension: alive (200)
        Completed: 900 of 1000
        fs->fp: upload 2
      """
    let runner = Round1StubRunner(
      dumpResult: ProcessResult(exitCode: 0, stdout: dumpOutput, stderr: "")
    )
    let service = CloudVitalsService(
      runner: runner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: runner),
      clock: LiveClock(),
      adapters: []
    )

    let driveReport = try service.inspectFolder(path: driveMount.path)
    #expect(
      driveReport.transferProgress
        == TransferProgress(completedBytes: 100, totalBytes: 400, activeJobCount: 1)
    )
    let unmatchedReport = try service.inspectFolder(path: unmatchedDir.path)
    #expect(unmatchedReport.transferProgress == nil)
  }

  @Test func inspectFolderSkipsDumpWhenShouldStopIsTrue() throws {
    let runner = Round1StubRunner(
      dumpResult: ProcessResult(exitCode: 0, stdout: "Completed: 10 of 20", stderr: "")
    )
    let stopScanner = StopAfterScanStubFileSystem(
      cloudStorageRoot: "/Volumes/Test/Library/CloudStorage",
      homeDirectory: "/Volumes/Test"
    )
    let stopService = CloudVitalsService(
      runner: runner,
      fileSystem: stopScanner,
      processes: LiveProcessInspector(runner: runner),
      clock: LiveClock(),
      adapters: []
    )
    let stoppedReport = try stopService.inspectFolder(
      path: "/Volumes/Test/Library/CloudStorage/GoogleDrive-work",
      shouldStop: { true }
    )
    #expect(stoppedReport.transferProgress == nil)
    #expect(runner.dumpCallCount() == 0)
  }

  @Test func runDoctorRecordsDegradedProbesOnNonZeroEmptyStdoutDumpAndCheck() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-degraded-\(UUID().uuidString)", isDirectory: true)
    let mountDir = tempHome.appendingPathComponent(
      "Library/CloudStorage/GoogleDrive-err",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let runner = Round1StubRunner(
      dumpResult: ProcessResult(exitCode: 7, stdout: "", stderr: "permission denied"),
      checkResult: ProcessResult(exitCode: 9, stdout: "", stderr: "check failed")
    )
    let service = CloudVitalsService(
      runner: runner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: runner),
      clock: LiveClock(),
      adapters: []
    )
    let report = try service.runDoctor(path: mountDir.path)
    #expect(report.degradedProbes.contains("fileproviderctl-dump: exit 7"))
    #expect(report.degradedProbes.contains("fileproviderctl-check: exit 9"))

    let perProviderRunner = Round1StubRunner(
      pluginkitStdout: "+    com.google.drivefs.fpext(1.0)\n",
      dumpResult: ProcessResult(exitCode: 5, stdout: "", stderr: "dump error")
    )
    let perProviderService = CloudVitalsService(
      runner: perProviderRunner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: perProviderRunner),
      clock: LiveClock(),
      adapters: []
    )
    let perProviderReport = try perProviderService.runDoctor()
    let expectedProbe = "fileproviderctl-dump(com.google.drivefs.fpext): exit 5"
    #expect(perProviderReport.degradedProbes.contains(expectedProbe))
  }

  @Test func cloneItemRefusesToOverwriteExistingDestinationOnFallback() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-clone-eexist-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let src = tempDir.appendingPathComponent("source.txt")
    let dst = tempDir.appendingPathComponent("existing.txt")
    try Data("new".utf8).write(to: src)
    try Data("original".utf8).write(to: dst)

    let runner = Round1StubRunner()
    let scanner = LiveFileSystemScanner(homeDirectory: tempDir.path, runner: runner)
    #expect(throws: LiveFileSystemError.self) {
      try scanner.cloneItem(from: src.path, to: dst.path)
    }
    #expect(try String(contentsOf: dst, encoding: .utf8) == "original")
  }

  @Test func inspectFolderStopsCooperativelyDuringProviderDumps() throws {
    let root = "/Volumes/Test/Library/CloudStorage"
    let target = "\(root)/GoogleDrive-work"
    let scanner = StopAfterScanStubFileSystem(
      cloudStorageRoot: root,
      homeDirectory: "/Volumes/Test"
    )
    let emptyCounter = LockedCounter()
    let emptyRunner = Round1StubRunner(
      dumpResult: ProcessResult(exitCode: 0, stdout: "Completed: 10 of 20", stderr: "")
    )
    let emptyService = CloudVitalsService(
      runner: emptyRunner,
      fileSystem: scanner,
      processes: LiveProcessInspector(runner: emptyRunner),
      clock: LiveClock(),
      adapters: []
    )
    let emptyReport = try emptyService.inspectFolder(
      path: target,
      shouldStop: { emptyCounter.incrementAndGet() >= 2 }
    )
    #expect(emptyReport.transferProgress == nil)
    #expect(emptyRunner.dumpCallCount() == 0)

    let multiCounter = LockedCounter()
    let multiRunner = Round1StubRunner(
      pluginkitStdout: "+ com.google.drivefs.fpext(1.0)\n+ com.microsoft.OneDrive(1.0)\n",
      dumpResult: ProcessResult(exitCode: 0, stdout: "Completed: 10 of 20", stderr: "")
    )
    let multiService = CloudVitalsService(
      runner: multiRunner,
      fileSystem: scanner,
      processes: LiveProcessInspector(runner: multiRunner),
      clock: LiveClock(),
      adapters: []
    )
    let multiReport = try multiService.inspectFolder(
      path: target,
      shouldStop: { multiCounter.incrementAndGet() >= 3 }
    )
    #expect(multiReport.transferProgress == nil)
    #expect(multiRunner.dumpCallCount() == 1)
  }
}

private final class LockedCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  func incrementAndGet() -> Int {
    lock.lock()
    defer { lock.unlock() }
    value += 1
    return value
  }
}

private struct StopAfterScanStubFileSystem: FileSystemScanning {
  let cloudStorageRoot: String
  let homeDirectory: String
  func listDomainMounts() throws -> [String] { [] }
  func scanFolder(at path: String) throws -> [FileSyncMetadata] { [] }
  func itemMetadata(at path: String) throws -> FileSyncMetadata {
    FileSyncMetadata(
      relativePath: "x", isDirectory: false, fileSize: 0, isUploaded: false,
      isUploading: false, isExcludedFromSync: false
    )
  }
  func availableCapacityBytes(at path: String) throws -> Int64 { 0 }
  func moveItem(from sourcePath: String, to destinationPath: String) throws {}
  func cloneItem(from sourcePath: String, to destinationPath: String) throws {}
  func createDirectory(at path: String) throws {}
  func removeItem(at path: String) throws {}
  func evictItem(at path: String) throws {}
  func fileExists(at path: String) -> Bool { false }
}

private final class Round1StubRunner: ProcessRunning, @unchecked Sendable {
  private let lock = NSLock()
  private let pluginkitStdout: String
  private let dumpResult: ProcessResult
  private let checkResult: ProcessResult
  private var dumpCalls = 0

  init(
    pluginkitStdout: String = "",
    dumpResult: ProcessResult = ProcessResult(exitCode: 0, stdout: "", stderr: ""),
    checkResult: ProcessResult = ProcessResult(exitCode: 0, stdout: "", stderr: "")
  ) {
    self.pluginkitStdout = pluginkitStdout
    self.dumpResult = dumpResult
    self.checkResult = checkResult
  }

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    if executable == "/usr/bin/pluginkit" {
      return ProcessResult(exitCode: 0, stdout: pluginkitStdout, stderr: "")
    }
    if executable == "/usr/bin/fileproviderctl", arguments.first == "dump" {
      lock.lock()
      dumpCalls += 1
      lock.unlock()
      return dumpResult
    }
    if executable == "/usr/bin/fileproviderctl", arguments.first == "check" {
      return checkResult
    }
    return ProcessResult(exitCode: 0, stdout: "", stderr: "")
  }

  func dumpCallCount() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return dumpCalls
  }
}

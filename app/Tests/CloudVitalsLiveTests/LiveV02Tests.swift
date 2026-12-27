import CloudVitalsCore
import CloudVitalsLive
import Foundation
import Testing

@Suite("CloudVitalsLive v0.2 Feature Tests")
struct LiveV02Tests {
  @Test func liveFileSystemScannerEvictRejectsSymlinksAndUnuploadedFiles() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-evict-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let regularFile = tempRoot.appendingPathComponent("local.txt")
    try Data("hello".utf8).write(to: regularFile)
    let symlinkFile = tempRoot.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: regularFile)

    let scanner = LiveFileSystemScanner(homeDirectory: tempRoot.path)
    #expect(throws: LiveFileSystemError.symlinkNotAllowed(symlinkFile.path)) {
      try scanner.evictItem(at: symlinkFile.path)
    }
    #expect(throws: LiveFileSystemError.itemNotUploaded(regularFile.path)) {
      try scanner.evictItem(at: regularFile.path)
    }
  }

  @Test func liveFileSystemScannerSurfacesAppleDoubleFilesWhileSkippingOtherHiddenFiles() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-lint-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    try Data("x".utf8).write(to: tempRoot.appendingPathComponent("._stray.txt"))
    try Data("x".utf8).write(to: tempRoot.appendingPathComponent(".DS_Store"))
    try Data("x".utf8).write(to: tempRoot.appendingPathComponent("clean.txt"))

    let scanner = LiveFileSystemScanner(homeDirectory: tempRoot.path)
    let entries = try scanner.scanFolder(at: tempRoot.path)
    let paths = Set(entries.map(\.relativePath))
    #expect(paths.contains("._stray.txt"))
    #expect(paths.contains("clean.txt"))
    #expect(!paths.contains(".DS_Store"))

    let service = CloudVitalsService(
      runner: StubLogRunner(logResult: ProcessResult(exitCode: 0, stdout: "", stderr: "")),
      fileSystem: scanner,
      processes: LiveProcessInspector(
        runner: StubLogRunner(logResult: ProcessResult(exitCode: 0, stdout: "", stderr: ""))
      ),
      clock: LiveClock(),
      adapters: []
    )
    let blockers = try service.lintFolder(path: tempRoot.path)
    #expect(blockers.count == 1)
    #expect(blockers[0].kind == .appleDoubleMetadata)
    #expect(blockers[0].relativePath == "._stray.txt")
  }

  @Test func runDoctorQueriesUnifiedLogAndHandlesFailureNonFatally() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-log-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let sampleLog = """
      Timestamp                       Ty Process[PID:TID]
      2026-12-27 04:10:01.000 E  fileproviderd[101:1] [com.apple.FileProvider:default] Sync error 1
      """
    let okRunner = StubLogRunner(
      logResult: ProcessResult(exitCode: 0, stdout: sampleLog, stderr: "")
    )
    let service = CloudVitalsService(
      runner: okRunner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: okRunner),
      clock: LiveClock(),
      adapters: []
    )
    let report = try service.runDoctor()
    #expect(report.recentFileProviderErrors.count == 1)
    #expect(report.recentFileProviderErrors[0].contains("Sync error 1"))
    #expect(okRunner.recordedLogTimeout() == 10.0)

    let timeoutRunner = StubLogRunner(
      logResult: ProcessResult(exitCode: -1, stdout: "", stderr: "", timedOut: true)
    )
    let fallbackService = CloudVitalsService(
      runner: timeoutRunner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: timeoutRunner),
      clock: LiveClock(),
      adapters: []
    )
    let fallbackReport = try fallbackService.runDoctor()
    #expect(fallbackReport.recentFileProviderErrors.isEmpty)
  }
}

private final class StubLogRunner: ProcessRunning, @unchecked Sendable {
  private let lock = NSLock()
  private let logResult: ProcessResult
  private var logTimeout: Double?

  init(logResult: ProcessResult) {
    self.logResult = logResult
  }

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    if executable == "/usr/bin/log" {
      lock.lock()
      logTimeout = timeoutSeconds
      lock.unlock()
      return logResult
    }
    return ProcessResult(exitCode: 0, stdout: "", stderr: "")
  }

  func recordedLogTimeout() -> Double? {
    lock.lock()
    defer { lock.unlock() }
    return logTimeout
  }
}

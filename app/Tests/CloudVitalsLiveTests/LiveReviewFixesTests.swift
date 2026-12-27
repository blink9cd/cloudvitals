import CloudVitalsCore
import CloudVitalsLive
import Foundation
import Testing

@Suite("CloudVitalsLive Review Fixes Tests")
struct LiveReviewFixesTests {
  @Test func liveErrorsConformToLocalizedError() {
    let fsError = LiveFileSystemError.itemNotUploaded("/tmp/a.txt")
    #expect(fsError.errorDescription == fsError.description)
    #expect(fsError.localizedDescription.contains("/tmp/a.txt"))

    let procError = LiveProcessError.invalidPID(0)
    #expect(procError.errorDescription == procError.description)
    #expect(procError.localizedDescription.contains("0"))
  }

  @Test func liveFileSystemScannerSameVolumeAndResilientWalk() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-walk-\(UUID().uuidString)", isDirectory: true)
    let readableDir = tempRoot.appendingPathComponent("readable", isDirectory: true)
    let lockedDir = tempRoot.appendingPathComponent("locked", isDirectory: true)
    try FileManager.default.createDirectory(at: readableDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
    try Data("ok".utf8).write(to: readableDir.appendingPathComponent("ok.txt"))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedDir.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700],
        ofItemAtPath: lockedDir.path
      )
      try? FileManager.default.removeItem(at: tempRoot)
    }

    let scanner = LiveFileSystemScanner(homeDirectory: tempRoot.path)
    #expect(scanner.sameVolume(pathA: tempRoot.path, pathB: readableDir.path))
    #expect(!scanner.sameVolume(pathA: tempRoot.path, pathB: "/nonexistent-\(UUID().uuidString)"))

    let entries = try scanner.scanFolder(at: tempRoot.path)
    #expect(entries.contains { $0.relativePath == "readable/ok.txt" })
  }

  @Test func liveFileSystemScannerSkipsSymlinksAndRetriggerNeverStagesThem() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-symlink-\(UUID().uuidString)", isDirectory: true)
    let target = tempHome.appendingPathComponent(
      "Library/CloudStorage/GoogleDrive/Work",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let uploadedFile = target.appendingPathComponent("uploaded.txt")
    try Data("uploaded".utf8).write(to: uploadedFile)
    let symlinkFile = target.appendingPathComponent("alias-to-uploaded.txt")
    try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: uploadedFile)

    let scanner = LiveFileSystemScanner(homeDirectory: tempHome.path)
    let entries = try scanner.scanFolder(at: target.path)
    #expect(entries.map(\.relativePath) == ["uploaded.txt"])
    #expect(!entries.contains { $0.relativePath == "alias-to-uploaded.txt" })

    let engine = RepairEngine(
      runner: ScopedTestRunner(),
      fileSystem: scanner,
      processes: LiveProcessInspector(runner: ScopedTestRunner()),
      clock: LiveClock(),
      pollAttempts: 1,
      pollIntervalSeconds: 0.0
    )
    let plan = try engine.buildPlan(
      request: RepairRequest(action: .retriggerUntracked, targetPath: target.path)
    )
    let resolvedSymlinkPath = symlinkFile.standardizedFileURL.path
    #expect(!plan.affectedPaths.contains(resolvedSymlinkPath))
    #expect(plan.affectedPaths.count == 1)
  }

  @Test func liveCommandRunnerCapsOutputWithTruncationNotice() throws {
    let runner = LiveCommandRunner(maxOutputBytes: 64)
    let result = try runner.run(
      executable: "/usr/bin/printf",
      arguments: ["%.0sA", String(repeating: "x", count: 120)],
      timeoutSeconds: 5.0
    )
    #expect(result.exitCode == 0)
    let bigResult = try runner.run(
      executable: "/bin/sh",
      arguments: ["-c", "printf '%0200d' 0"],
      timeoutSeconds: 5.0
    )
    #expect(bigResult.exitCode == 0)
    #expect(bigResult.stdout.contains("[output truncated]"))
  }

  @Test func googleDriveAdapterRejectsSymlinkAndDiscardsPartialLeadingLine() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-gd-sec-\(UUID().uuidString)", isDirectory: true)
    let logsDir = tempHome.appendingPathComponent(
      "Library/Application Support/Google/DriveFS/Logs",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let realFile = tempHome.appendingPathComponent("real.txt")
    try Data("2026-12-27T10:00:00.000ZE [1] Real error\n".utf8).write(to: realFile)
    let logFile = logsDir.appendingPathComponent("drive_fs.txt")
    try FileManager.default.createSymbolicLink(at: logFile, withDestinationURL: realFile)

    let adapter = GoogleDriveAdapter(homeDirectory: tempHome.path, tailByteLimit: 1_024)
    #expect(try adapter.readEngineState() == nil)

    try FileManager.default.removeItem(at: logFile)
    let padding = String(repeating: "2026-12-27T09:00:00.000ZI [1] filler line\n", count: 60)
    let tail = "2026-12-27T10:00:00.000ZE [1] Preserved tail error\n"
    try Data((padding + tail).utf8).write(to: logFile)

    let state = try adapter.readEngineState()
    #expect(state?.recentErrors == ["2026-12-27T10:00:00.000ZE [1] Preserved tail error"])
  }

  @Test func cloudVitalsServiceScopesDoctorByProviderAndSkipsDumpOutsideCloudStorage() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-scope-\(UUID().uuidString)", isDirectory: true)
    let outsideDir = tempHome.appendingPathComponent("Outside", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
    try Data("hi".utf8).write(to: outsideDir.appendingPathComponent("doc.txt"))
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let runner = ScopedTestRunner()
    let service = CloudVitalsService(
      runner: runner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: runner),
      clock: LiveClock(),
      adapters: [GoogleDriveAdapter(homeDirectory: tempHome.path), OneDriveAdapter()]
    )

    // inspectFolder outside CloudStorage must not invoke pluginkit or fileproviderctl.
    let folderReport = try service.inspectFolder(path: outsideDir.path)
    #expect(folderReport.totalFiles == 1)
    #expect(runner.executables().isEmpty)

    // Unknown --provider emits a warning finding and skips unfiltered fileproviderctl dump -l.
    let unknownReport = try service.runDoctor(providerID: "nonexistent-cloud")
    #expect(unknownReport.overallSeverity == .warning)
    #expect(unknownReport.findings.contains { $0.title.contains("nonexistent-cloud") })
    #expect(!runner.executables().contains("/usr/bin/fileproviderctl"))

    // Scoped --provider matches adapter case-insensitively and filters extensions/log errors.
    let logsDir = tempHome.appendingPathComponent(
      "Library/Application Support/Google/DriveFS/Logs",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
    try Data("2026-12-27T10:00:00.000ZE [1] Adapter log error\n".utf8)
      .write(to: logsDir.appendingPathComponent("drive_fs.txt"))

    runner.pluginkitStdout = """
      -    com.google.drivefs.fpext(1.0)
      -    com.microsoft.OneDrive.FileProvider(1.0)
      """
    runner.logStdout = """
      2026-12-27 04:10:01.000 E  fileproviderd[101:1] [com.google.drivefs.fpext:default] Drive err
      2026-12-27 04:10:02.000 E  fileproviderd[101:2] [com.microsoft.OneDrive.FileProvider:default] OneDrive err
      """
    let scopedReport = try service.runDoctor(providerID: "Google-Drive")
    #expect(scopedReport.driveState?.hasActivityState == false)
    #expect(scopedReport.driveState?.recentErrors.count == 1)
    #expect(scopedReport.recentFileProviderErrors.count == 1)
    #expect(scopedReport.recentFileProviderErrors[0].contains("Drive err"))
    #expect(
      scopedReport.findings.filter { $0.code == .disabledExtension }.map(\.domainID)
        == ["com.google.drivefs.fpext"]
    )
    #expect(service.resolvedPath(for: "~/Outside") == outsideDir.standardizedFileURL.path)
  }
}

private final class ScopedTestRunner: ProcessRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []
  var pluginkitStdout = ""
  var logStdout = ""

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    lock.lock()
    recorded.append(executable)
    let pluginkitOut = pluginkitStdout
    let logOut = logStdout
    lock.unlock()
    if executable == "/usr/bin/pluginkit" {
      return ProcessResult(exitCode: 0, stdout: pluginkitOut, stderr: "")
    }
    if executable == "/usr/bin/log" {
      return ProcessResult(exitCode: 0, stdout: logOut, stderr: "")
    }
    return ProcessResult(exitCode: 0, stdout: "", stderr: "")
  }

  func executables() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }
}

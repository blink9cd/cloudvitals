import CloudVitalsCore
import CloudVitalsLive
import Foundation
import Testing

/// Live smoke tests exercising real macOS host seams against isolated temporary directories.
@Suite("CloudVitalsLive Smoke Tests")
struct LiveSmokeTests {
  @Test func liveCommandRunnerCapturesStdoutAndExitCode() throws {
    let runner = LiveCommandRunner()
    let result = try runner.run(
      executable: "/bin/echo",
      arguments: ["cloudvitals-ok"],
      timeoutSeconds: 5.0
    )
    #expect(result.exitCode == 0)
    #expect(!result.timedOut)
    #expect(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "cloudvitals-ok")
    #expect(result.stderr.isEmpty)
  }

  @Test func liveCommandRunnerEnforcesTimeout() throws {
    let runner = LiveCommandRunner()
    let result = try runner.run(
      executable: "/bin/sleep",
      arguments: ["5"],
      timeoutSeconds: 0.2
    )
    #expect(result.timedOut)
    #expect(result.exitCode == -1)
  }

  @Test func liveFileSystemScannerScansAndClonesOnAPFS() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-live-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let scanner = LiveFileSystemScanner(homeDirectory: tempRoot.path)
    #expect(scanner.homeDirectory == tempRoot.standardizedFileURL.path)
    #expect(scanner.cloudStorageRoot.hasSuffix("/Library/CloudStorage"))

    let sourceDir = tempRoot.appendingPathComponent("source", isDirectory: true)
    let nestedDir = sourceDir.appendingPathComponent("nested", isDirectory: true)
    try scanner.createDirectory(at: nestedDir.path)

    let sampleFile = nestedDir.appendingPathComponent("hello.txt")
    try Data("hello cloudvitals".utf8).write(to: sampleFile)

    let entries = try scanner.scanFolder(at: sourceDir.path)
    let fileEntry = entries.first { $0.relativePath == "nested/hello.txt" }
    #expect(fileEntry != nil)
    #expect(fileEntry?.isDirectory == false)
    #expect(fileEntry?.fileSize == Int64("hello cloudvitals".utf8.count))

    let singleMeta = try scanner.itemMetadata(at: sampleFile.path)
    #expect(singleMeta.relativePath == "hello.txt")
    #expect(singleMeta.fileSize == Int64("hello cloudvitals".utf8.count))

    let capacity = try scanner.availableCapacityBytes(at: sourceDir.path)
    #expect(capacity > 0)

    let clonedDir = tempRoot.appendingPathComponent("cloned", isDirectory: true)
    try scanner.cloneItem(from: sourceDir.path, to: clonedDir.path)
    let clonedFile = clonedDir.appendingPathComponent("nested/hello.txt")
    #expect(scanner.fileExists(at: clonedFile.path))
    let clonedData = try Data(contentsOf: clonedFile)
    #expect(String(bytes: clonedData, encoding: .utf8) == "hello cloudvitals")

    let clonedSingle = tempRoot.appendingPathComponent("single-clone.txt")
    try scanner.cloneItem(from: sampleFile.path, to: clonedSingle.path)
    #expect(scanner.fileExists(at: clonedSingle.path))
  }

  @Test func liveProcessInspectorListsLiveProcesses() throws {
    let stubRunner = StubProcessRunner(
      stdout: """
          PID     ELAPSED COMM
          101    01:23:45 /usr/libexec/fseventsd
          202 02-03:04:05 /System/Library/Frameworks/FileProvider.framework/fileproviderd
        """
    )
    let stubInspector = LiveProcessInspector(runner: stubRunner)
    let parsed = try stubInspector.listProcesses()
    #expect(parsed.count == 2)
    #expect(parsed[0].pid == 101)
    #expect(parsed[1].pid == 202)

    let liveInspector = LiveProcessInspector()
    do {
      let snapshots = try liveInspector.listProcesses()
      #expect(!snapshots.isEmpty)
      #expect(snapshots.contains { $0.pid > 0 && !$0.command.isEmpty })
    } catch let error as NSError {
      // Setuid /bin/ps is blocked by EPERM under macOS Seatbelt sandboxes; stub test above verified parsing.
      #expect(error.domain == NSPOSIXErrorDomain && error.code == Int(EPERM))
    }
  }

  @Test func googleDriveAdapterHandlesMissingAndPresentLogFiles() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-gdrive-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let adapter = GoogleDriveAdapter(homeDirectory: tempHome.path)
    #expect(adapter.providerID == "google-drive")
    #expect(adapter.displayName == "Google Drive")
    #expect(adapter.applicationName == "Google Drive")
    #expect(adapter.extensionProcessName == "DFSFileProviderExtension")
    #expect(try adapter.readEngineState() == nil)

    let logsDir =
      tempHome
      .appendingPathComponent("Library/Application Support/Google/DriveFS/Logs", isDirectory: true)
    try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
    let logFile = logsDir.appendingPathComponent("drive_fs.txt")
    let sampleLog = """
      2026-12-26T10:00:00.000ZI [123:456] Sync engine activity state:
      operation_queue_size: 4
      all_downloads: 1
      change_ids_up_to_date: true
      largest_local_change_id: 98765
      fetching_changes: false
      2026-12-26T10:00:01.000ZE [123:456] Transient upload error
      """
    try Data(sampleLog.utf8).write(to: logFile)

    let state = try adapter.readEngineState()
    #expect(state?.operationQueueSize == 4)
    #expect(state?.allDownloads == 1)
    #expect(state?.changeIDsUpToDate == true)
    #expect(state?.largestLocalChangeID == 98_765)
    #expect(state?.fetchingChanges == false)
    #expect(state?.recentErrors.count == 1)
  }

  @Test func liveClockReturnsDateAndSleepsBriefly() {
    let clock = LiveClock()
    let before = clock.now()
    clock.sleep(seconds: 0.01)
    let after = clock.now()
    #expect(after >= before)
  }

  @Test func cloudVitalsServiceInspectsTempFolder() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-svc-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let sampleFile = tempRoot.appendingPathComponent("notes.txt")
    try Data("sample".utf8).write(to: sampleFile)

    let service = CloudVitalsService(
      runner: StubProcessRunner(stdout: ""),
      fileSystem: LiveFileSystemScanner(homeDirectory: tempRoot.path),
      processes: LiveProcessInspector(runner: StubProcessRunner(stdout: "")),
      clock: LiveClock(),
      adapters: [GoogleDriveAdapter(homeDirectory: tempRoot.path)]
    )
    let report = try service.inspectFolder(path: tempRoot.path)
    #expect(report.totalFiles == 1)
    #expect(report.totalBytes == Int64("sample".utf8.count))
  }

  @Test func cloudVitalsServiceUsesThirtySecondDumpTimeoutAndCheckAllFlag() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-svc-domains-\(UUID().uuidString)", isDirectory: true)
    let mountDir = tempHome.appendingPathComponent(
      "Library/CloudStorage/GoogleDrive-test",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let dumpOutput = """
      =====================================================
      com.google.drivefs.fpext
      =====================================================
        + display name: Google Drive
       alive (43927) via ExtensionKit for:
        + root: <FPFS>/G{12}t
        + FSEvent: UUID=A1B2C3D4-E5F6-4A7B-8C9D-0123456789AB StreamID=999
      """
    let recorder = RecordingProcessRunner(stdoutBySubcommand: [
      "dump": dumpOutput,
      "check": "disk <-> FSSnapshot succeeded on 10 files\n",
    ])
    let service = CloudVitalsService(
      runner: recorder,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: StubProcessRunner(stdout: "")),
      clock: LiveClock(),
      adapters: []
    )

    let domains = try service.listDomains()
    #expect(domains.count == 1)
    #expect(domains[0].id == "com.google.drivefs.fpext")
    #expect(domains[0].mountPath == mountDir.standardizedFileURL.path)
    #expect(domains[0].extensionPID == 43_927)

    _ = try service.runDoctor(path: mountDir.path)

    let calls = recorder.recordedCalls()
    let dumpCall = calls.first { $0.arguments == ["dump", "-l"] }
    #expect(dumpCall?.timeoutSeconds == 30.0)
    let checkCall = calls.first { $0.arguments.first == "check" }
    #expect(checkCall?.arguments == ["check", "-P", "-v", "-a", mountDir.standardizedFileURL.path])
  }

  @Test func cloudVitalsServiceScopesDumpToThirdPartyPluginkitProviders() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-svc-pk-\(UUID().uuidString)", isDirectory: true)
    let mountDir = tempHome.appendingPathComponent("Library/CloudStorage/GoogleDrive-work")
    try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let pluginkitOutput =
      "com.apple.CloudDocs.iCloudDriveFileProvider(1.0)\n"
      + "com.google.drivefs.fpext(132.0)\n"
      + "com.microsoft.OneDrive.FileProvider(26.0)\n"
    let driveDump =
      "====\ncom.google.drivefs.fpext\n====\n"
      + "  + display name: Google Drive\n"
      + " alive (19257) via ExtensionKit for:\n"
      + "  + root: <FPFS>/G{12}k\n"
      + "  + FSEvent: UUID=A1B2C3D4-E5F6-4A7B-8C9D-0123456789AB StreamID=42\n"
    let oneDriveDump =
      "====\ncom.microsoft.OneDrive.FileProvider\n====\n  + display name: OneDrive\n"
    let recorder = RecordingProcessRunner(stdoutBySubcommand: [
      "-m": pluginkitOutput,
      "com.google.drivefs.fpext": driveDump,
      "com.microsoft.OneDrive.FileProvider": oneDriveDump,
    ])
    let service = CloudVitalsService(
      runner: recorder,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: StubProcessRunner(stdout: "")),
      clock: LiveClock(),
      adapters: []
    )

    let domains = try service.listDomains()
    #expect(domains.count == 1)
    #expect(domains[0].id == "com.google.drivefs.fpext")
    #expect(domains[0].extensionPID == 19_257)
    #expect(domains[0].mountPath == mountDir.standardizedFileURL.path)

    let dumpArgs = recorder.recordedCalls()
      .filter { $0.arguments.first == "dump" }
      .map(\.arguments)
    #expect(
      dumpArgs == [
        ["dump", "-l", "com.google.drivefs.fpext"],
        ["dump", "-l", "com.microsoft.OneDrive.FileProvider"],
      ]
    )
  }
}

private final class RecordingProcessRunner: ProcessRunning, @unchecked Sendable {
  struct Call: Equatable {
    let executable: String
    let arguments: [String]
    let timeoutSeconds: Double
  }

  private let lock = NSLock()
  private var calls: [Call] = []
  private let stdoutBySubcommand: [String: String]

  init(stdoutBySubcommand: [String: String]) {
    self.stdoutBySubcommand = stdoutBySubcommand
  }

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    lock.lock()
    calls.append(Call(executable: executable, arguments: arguments, timeoutSeconds: timeoutSeconds))
    lock.unlock()
    let lastKey = arguments.last ?? ""
    let firstKey = arguments.first ?? ""
    let stdout = stdoutBySubcommand[lastKey] ?? stdoutBySubcommand[firstKey] ?? ""
    return ProcessResult(
      exitCode: 0,
      stdout: stdout,
      stderr: "",
      timedOut: false
    )
  }

  func recordedCalls() -> [Call] {
    lock.lock()
    defer { lock.unlock() }
    return calls
  }
}

private struct StubProcessRunner: ProcessRunning {
  let stdout: String

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    ProcessResult(exitCode: 0, stdout: stdout, stderr: "", timedOut: false)
  }
}

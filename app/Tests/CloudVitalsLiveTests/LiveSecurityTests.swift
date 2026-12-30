import CloudVitalsCore
import CloudVitalsLive
import Foundation
import Testing

@Suite("CloudVitalsLive Security Hardening Tests")
struct LiveSecurityTests {
  @Test func liveProcessInspectorRejectsNonPositivePIDs() {
    let inspector = LiveProcessInspector()
    #expect(throws: LiveProcessError.invalidPID(0)) {
      try inspector.sendSignal(SIGTERM, to: 0)
    }
    #expect(throws: LiveProcessError.invalidPID(-1)) {
      try inspector.sendSignal(SIGTERM, to: -1)
    }
    #expect(LiveProcessError.invalidPID(0).description.contains("0"))
  }

  @Test func liveFileSystemScannerCreatesExclusive0700Directory() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-sec-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let scanner = LiveFileSystemScanner(homeDirectory: tempRoot.path)
    let stageDir = tempRoot.appendingPathComponent("CloudVitals-Staging-1234", isDirectory: true)
    try scanner.createDirectory(at: stageDir.path)

    let attrs = try FileManager.default.attributesOfItem(atPath: stageDir.path)
    let mode = (attrs[.posixPermissions] as? NSNumber)?.uint16Value
    #expect(mode == 0o700)

    #expect(throws: LiveFileSystemError.directoryAlreadyExists(stageDir.path)) {
      try scanner.createDirectory(at: stageDir.path)
    }
  }

  @Test func liveFileSystemScannerCloneUsesNoFollowAndDashDashFallback() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-clone-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let recorder = FallbackRecorder()
    let scanner = LiveFileSystemScanner(homeDirectory: tempRoot.path, runner: recorder)
    // Source does not exist, so Darwin.clonefile fails and triggers /bin/cp fallback.
    let missingSrc = tempRoot.appendingPathComponent("-dash-src").path
    let dst = tempRoot.appendingPathComponent("dst").path
    try scanner.cloneItem(from: missingSrc, to: dst)

    #expect(recorder.lastCall?.executable == "/bin/cp")
    #expect(recorder.lastCall?.arguments == ["-c", "-R", "-P", "--", missingSrc, dst])
  }

  @Test func liveCommandRunnerHandlesNonFiniteTimeoutAndInvalidUTF8() throws {
    let runner = LiveCommandRunner()
    let nanResult = try runner.run(
      executable: "/bin/echo",
      arguments: ["ok"],
      timeoutSeconds: .nan
    )
    #expect(nanResult.exitCode == 0)
    #expect(!nanResult.timedOut)

    let negResult = try runner.run(
      executable: "/bin/echo",
      arguments: ["ok"],
      timeoutSeconds: -5.0
    )
    #expect(negResult.exitCode == 0)

    let utf8Result = try runner.run(
      executable: "/usr/bin/printf",
      arguments: ["hello\\377world"],
      timeoutSeconds: 5.0
    )
    #expect(utf8Result.exitCode == 0)
    #expect(utf8Result.stdout.contains("hello"))
    #expect(utf8Result.stdout.contains("world"))
  }

  @Test func googleDriveAdapterDecodesPartialUTF8LogTail() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-utf8-\(UUID().uuidString)", isDirectory: true)
    let logsDir = tempHome.appendingPathComponent(
      "Library/Application Support/Google/DriveFS/Logs",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let logFile = logsDir.appendingPathComponent("drive_fs.txt")
    var bytes = Data([0xFF, 0xFE, 0x0A])
    bytes.append(
      Data(
        """
        2026-12-26T10:00:00.000ZI [1] Sync engine activity state:
        operation_queue_size: 2
        all_downloads: 0
        change_ids_up_to_date: true
        largest_local_change_id: 42
        fetching_changes: false
        """.utf8
      )
    )
    try bytes.write(to: logFile)

    let adapter = GoogleDriveAdapter(homeDirectory: tempHome.path)
    let state = try adapter.readEngineState()
    #expect(state?.operationQueueSize == 2)
    #expect(state?.largestLocalChangeID == 42)
  }

  @Test func cloudVitalsServiceRejectsInvalidProviderIDAndEmptySnapshotPath() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-svc-sec-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let pluginkitOutput = """
      +    com.bad;semi(1.0)
      +    com.bad/slash(1.0)
      +    com.valid.drive_ext-1(1.0)
      """
    let recorder = ServiceCallRecorder(pluginkitOutput: pluginkitOutput)
    let service = CloudVitalsService(
      runner: recorder,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: ServiceCallRecorder(pluginkitOutput: "")),
      clock: LiveClock(),
      adapters: []
    )

    _ = try service.runDoctor(path: "")
    let calls = recorder.allCalls()
    let dumpCalls = calls.filter { $0.arguments.first == "dump" }
    #expect(dumpCalls.map(\.arguments) == [["dump", "-l", "com.valid.drive_ext-1"]])
    let checkCalls = calls.filter { $0.arguments.first == "check" }
    #expect(checkCalls.isEmpty)
  }
}

private final class FallbackRecorder: ProcessRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var call: (executable: String, arguments: [String])?

  var lastCall: (executable: String, arguments: [String])? {
    lock.lock()
    defer { lock.unlock() }
    return call
  }

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    lock.lock()
    call = (executable, arguments)
    lock.unlock()
    return ProcessResult(exitCode: 0, stdout: "", stderr: "", timedOut: false)
  }
}

private final class ServiceCallRecorder: ProcessRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var calls: [(executable: String, arguments: [String])] = []
  private let pluginkitOutput: String

  init(pluginkitOutput: String) {
    self.pluginkitOutput = pluginkitOutput
  }

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    lock.lock()
    calls.append((executable, arguments))
    lock.unlock()
    let stdout = arguments.first == "-m" ? pluginkitOutput : ""
    return ProcessResult(exitCode: 0, stdout: stdout, stderr: "", timedOut: false)
  }

  func allCalls() -> [(executable: String, arguments: [String])] {
    lock.lock()
    defer { lock.unlock() }
    return calls
  }
}

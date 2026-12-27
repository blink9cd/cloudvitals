import CloudVitalsCore
import CloudVitalsLive
import Foundation
import Testing

@Suite("CloudVitalsLive Polish Features Tests")
struct LivePolishTests {
  @Test func liveProcessInspectorRequestsCPUAndMemoryColumns() throws {
    let recorder = CapturingProcessRunner(
      stdout: """
          PID  %CPU %MEM     ELAPSED COMM
          101 120.5  2.1    01:00:00 /System/Library/Frameworks/FileProvider.framework/Support/fileproviderd
        """
    )
    let inspector = LiveProcessInspector(runner: recorder)
    let snapshots = try inspector.listProcesses()
    #expect(recorder.lastArguments() == ["-eo", "pid,uid,pcpu,pmem,etime,comm"])
    #expect(snapshots.count == 1)
    #expect(snapshots[0].cpuPercent == 120.5)
    #expect(snapshots[0].memoryPercent == 2.1)
  }

  @Test func oneDriveAndDropboxAdaptersExposeExpectedMetadataAndAreRegisteredByDefault() throws {
    let oneDrive = OneDriveAdapter()
    #expect(oneDrive.providerID == "onedrive")
    #expect(oneDrive.displayName == "OneDrive")
    #expect(oneDrive.applicationName == "OneDrive")
    #expect(oneDrive.extensionProcessName == "OneDriveFileProvider")
    #expect(try oneDrive.readEngineState() == nil)

    let dropbox = DropboxAdapter()
    #expect(dropbox.providerID == "dropbox")
    #expect(dropbox.displayName == "Dropbox")
    #expect(dropbox.applicationName == "Dropbox")
    #expect(dropbox.extensionProcessName == "DropboxFileProvider")
    #expect(try dropbox.readEngineState() == nil)

    let service = CloudVitalsService()
    let ids = service.adapters.map(\.providerID)
    #expect(ids == ["google-drive", "onedrive", "dropbox"])
  }

  @Test func runDoctorDetectsDisabledThirdPartyPluginkitExtension() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-pk-disabled-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let pluginkitOutput = """
      +    com.apple.CloudDocs.iCloudDriveFileProvider(1.0)
      -    com.microsoft.OneDrive.FileProvider(26.0)
      """
    let runner = CapturingProcessRunner(stdout: pluginkitOutput)
    let service = CloudVitalsService(
      runner: runner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: CapturingProcessRunner(stdout: "")),
      clock: LiveClock(),
      adapters: []
    )

    let report = try service.runDoctor()
    #expect(report.overallSeverity == .warning)
    #expect(
      report.findings.contains {
        $0.code == .disabledExtension && $0.domainID == "com.microsoft.OneDrive.FileProvider"
      }
    )
  }

  @Test func liveFileSystemScannerReportsAllocatedBytesForFilesAndZeroForDirectories() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-alloc-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let subDir = tempRoot.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    let fileURL = subDir.appendingPathComponent("payload.bin")
    try Data(repeating: 0x41, count: 4_096).write(to: fileURL)

    let scanner = LiveFileSystemScanner(homeDirectory: tempRoot.path)
    let entries = try scanner.scanFolder(at: tempRoot.path)
    let dirEntry = entries.first { $0.relativePath == "sub" }
    let fileEntry = entries.first { $0.relativePath == "sub/payload.bin" }

    #expect(dirEntry?.isDirectory == true)
    #expect(dirEntry?.allocatedBytes == 0)
    #expect(fileEntry?.fileSize == 4_096)
    #expect((fileEntry?.allocatedBytes ?? 0) >= 4_096)
  }
}

private final class CapturingProcessRunner: ProcessRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedArguments: [String] = []
  private let stdout: String

  init(stdout: String) {
    self.stdout = stdout
  }

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    lock.lock()
    recordedArguments = arguments
    lock.unlock()
    return ProcessResult(exitCode: 0, stdout: stdout, stderr: "", timedOut: false)
  }

  func lastArguments() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    return recordedArguments
  }
}

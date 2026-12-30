// Unit tests verifying post-bounce CloudStorage domain wake-up behavior in RepairEngine.
import CloudVitalsCore
import Foundation
import Testing

private struct WakeTestError: Error {}

private final class WakeStubRunner: ProcessRunning, @unchecked Sendable {
  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    ProcessResult(exitCode: 0, stdout: "", stderr: "")
  }
}

private final class WakeStubProcesses: ProcessInspecting, @unchecked Sendable {
  var snapshotsQueue: [[ProcessSnapshot]] = []

  func listProcesses() throws -> [ProcessSnapshot] {
    snapshotsQueue.isEmpty ? [] : snapshotsQueue.removeFirst()
  }

  func sendSignal(_ signal: Int32, to pid: Int32) throws {}
}

private final class WakeStubClock: ClockProviding, @unchecked Sendable {
  func now() -> Date { Date(timeIntervalSince1970: 1_700_000_000) }
  func sleep(seconds: Double) {}
}

private final class WakeStubFileSystem: FileSystemScanning, @unchecked Sendable {
  let cloudStorageRoot = "/Volumes/Test/Library/CloudStorage"
  let homeDirectory = "/Volumes/Test"
  var domainMounts: [String] = []
  var listMountsError: Error?
  var inspectedPaths: [String] = []

  func listDomainMounts() throws -> [String] {
    if let listMountsError { throw listMountsError }
    return domainMounts
  }

  func scanFolder(at path: String) throws -> [FileSyncMetadata] { [] }
  func availableCapacityBytes(at path: String) throws -> Int64 { 0 }
  func moveItem(from sourcePath: String, to destinationPath: String) throws {}
  func cloneItem(from sourcePath: String, to destinationPath: String) throws {}
  func createDirectory(at path: String) throws {}
  func removeItem(at path: String) throws {}
  func evictItem(at path: String) throws {}
  func fileExists(at path: String) -> Bool { false }

  func itemMetadata(at path: String) throws -> FileSyncMetadata {
    inspectedPaths.append(path)
    return FileSyncMetadata(
      relativePath: URL(fileURLWithPath: path).lastPathComponent,
      isDirectory: true,
      fileSize: 0,
      isUploaded: true,
      isUploading: false,
      isExcludedFromSync: false
    )
  }
}

@Test func bounceFileProviderWakesMountedCloudStorageDomainsAfterRespawn() throws {
  let fileSystem = WakeStubFileSystem()
  let mountA = "\(fileSystem.cloudStorageRoot)/GoogleDrive-example"
  fileSystem.domainMounts = [mountA]
  let processes = WakeStubProcesses()
  processes.snapshotsQueue = [
    [ProcessSnapshot(pid: 101, elapsedSeconds: 300, command: "/usr/sbin/fileproviderd")],
    [ProcessSnapshot(pid: 101, elapsedSeconds: 300, command: "/usr/sbin/fileproviderd")],
    [ProcessSnapshot(pid: 202, elapsedSeconds: 1, command: "/usr/sbin/fileproviderd")],
  ]
  let engine = RepairEngine(
    runner: WakeStubRunner(),
    fileSystem: fileSystem,
    processes: processes,
    clock: WakeStubClock(),
    adapters: [],
    pollAttempts: 2,
    pollIntervalSeconds: 0.25
  )
  let plan = try engine.buildPlan(request: RepairRequest(action: .bounceFileProvider))

  let outcome = engine.execute(plan: plan, dryRun: false)
  #expect(outcome.status == .succeeded)
  #expect(fileSystem.inspectedPaths == [mountA])

  fileSystem.listMountsError = WakeTestError()
  fileSystem.inspectedPaths = []
  processes.snapshotsQueue = [
    [ProcessSnapshot(pid: 202, elapsedSeconds: 300, command: "/usr/sbin/fileproviderd")],
    [ProcessSnapshot(pid: 303, elapsedSeconds: 1, command: "/usr/sbin/fileproviderd")],
  ]
  let secondOutcome = engine.execute(plan: plan, dryRun: false)
  #expect(secondOutcome.status == .succeeded)
  #expect(fileSystem.inspectedPaths.isEmpty)
}

// Unit tests verifying RepairProgress callbacks across all RepairEngine execution paths.
import CloudVitalsCore
import Foundation
import Testing

private final class ProgressStubRunner: ProcessRunning, @unchecked Sendable {
  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    ProcessResult(exitCode: 0, stdout: "", stderr: "")
  }
}

private final class ProgressStubProcesses: ProcessInspecting, @unchecked Sendable {
  var snapshotsQueue: [[ProcessSnapshot]] = []
  func listProcesses() throws -> [ProcessSnapshot] {
    snapshotsQueue.isEmpty ? [] : snapshotsQueue.removeFirst()
  }
  func sendSignal(_ signal: Int32, to pid: Int32) throws {}
}

private final class ProgressStubClock: ClockProviding, @unchecked Sendable {
  func now() -> Date { Date(timeIntervalSince1970: 1_700_000_000) }
  func sleep(seconds: Double) {}
}

private struct ProgressStubAdapter: ProviderAdapter {
  let providerID = "google-drive"
  let displayName = "Google Drive"
  let applicationName = "Google Drive"
  let extensionProcessName = "DFSFileProviderExtension"
  func readEngineState() throws -> DriveEngineState? { nil }
}

private final class ProgressStubFS: FileSystemScanning, @unchecked Sendable {
  let cloudStorageRoot = "/Volumes/Test/Library/CloudStorage"
  let homeDirectory = "/Volumes/Test"
  var scanEntries: [FileSyncMetadata] = []
  var uploadedForMetadata = true
  var existingPaths: Set<String> = []

  func listDomainMounts() throws -> [String] { [] }
  func scanFolder(at path: String) throws -> [FileSyncMetadata] { scanEntries }
  func availableCapacityBytes(at path: String) throws -> Int64 { 500 * 1024 * 1024 }
  func moveItem(from sourcePath: String, to destinationPath: String) throws {}
  func cloneItem(from sourcePath: String, to destinationPath: String) throws {}
  func createDirectory(at path: String) throws { existingPaths.insert(path) }
  func removeItem(at path: String) throws { existingPaths.remove(path) }
  func evictItem(at path: String) throws {}
  func fileExists(at path: String) -> Bool { existingPaths.contains(path) }

  func itemMetadata(at path: String) throws -> FileSyncMetadata {
    FileSyncMetadata(
      relativePath: URL(fileURLWithPath: path).lastPathComponent,
      isDirectory: false,
      fileSize: 1_024,
      allocatedBytes: 1_024,
      isUploaded: uploadedForMetadata,
      isUploading: false,
      isExcludedFromSync: false
    )
  }
}

private final class ProgressCollector: @unchecked Sendable {
  var updates: [RepairProgress] = []
  func record(_ progress: RepairProgress) { updates.append(progress) }
}

@Test func evictAndRetriggerReportPerFileRepairProgress() throws {
  let fileSystem = ProgressStubFS()
  let target = "\(fileSystem.cloudStorageRoot)/Drive"
  fileSystem.scanEntries = [
    FileSyncMetadata(
      relativePath: "a.mp4", isDirectory: false, fileSize: 1_024, allocatedBytes: 1_024,
      isUploaded: true, isUploading: false, isExcludedFromSync: false
    ),
    FileSyncMetadata(
      relativePath: "b.mp4", isDirectory: false, fileSize: 1_024, allocatedBytes: 1_024,
      isUploaded: true, isUploading: false, isExcludedFromSync: false
    ),
  ]
  let engine = RepairEngine(
    runner: ProgressStubRunner(),
    fileSystem: fileSystem,
    processes: ProgressStubProcesses(),
    clock: ProgressStubClock(),
    adapters: [ProgressStubAdapter()],
    pollAttempts: 1,
    pollIntervalSeconds: 0.01
  )

  let evictPlan = try engine.buildPlan(
    request: RepairRequest(action: .evictUploaded, targetPath: target)
  )
  let evictCollector = ProgressCollector()
  let evictOutcome = engine.execute(plan: evictPlan, dryRun: false) {
    evictCollector.record($0)
  }
  #expect(evictOutcome.status == .succeeded)
  #expect(evictCollector.updates.last?.completed == 2)
  #expect(evictCollector.updates.last?.total == 2)
  #expect(evictCollector.updates.last?.currentItem == "b.mp4")

  let untrackedEntry = FileSyncMetadata(
    relativePath: "c.mov", isDirectory: false, fileSize: 512, allocatedBytes: 512,
    isUploaded: false, isUploading: false, isExcludedFromSync: false
  )
  fileSystem.scanEntries = [untrackedEntry]
  let retriggerPlan = try engine.buildPlan(
    request: RepairRequest(action: .retriggerUntracked, targetPath: target)
  )
  let retriggerCollector = ProgressCollector()
  let retriggerOutcome = engine.execute(plan: retriggerPlan, dryRun: false) {
    retriggerCollector.record($0)
  }
  #expect(retriggerOutcome.status == .succeeded)
  #expect(retriggerCollector.updates.contains { $0.phase.contains("Staging") })
  #expect(retriggerCollector.updates.contains { $0.phase.contains("Cloning") })
  #expect(retriggerCollector.updates.contains { $0.phase.contains("Verifying") })
}

@Test func bounceAndRestartReportServicePhaseProgress() throws {
  let processes = ProgressStubProcesses()
  processes.snapshotsQueue = [
    [ProcessSnapshot(pid: 101, elapsedSeconds: 300, command: "/usr/sbin/fileproviderd")],
    [ProcessSnapshot(pid: 101, elapsedSeconds: 300, command: "/usr/sbin/fileproviderd")],
    [ProcessSnapshot(pid: 202, elapsedSeconds: 1, command: "/usr/sbin/fileproviderd")],
    [ProcessSnapshot(pid: 300, elapsedSeconds: 90, command: "DFSFileProviderExtension")],
    [],
    [ProcessSnapshot(pid: 400, elapsedSeconds: 1, command: "DFSFileProviderExtension")],
  ]
  let engine = RepairEngine(
    runner: ProgressStubRunner(),
    fileSystem: ProgressStubFS(),
    processes: processes,
    clock: ProgressStubClock(),
    adapters: [ProgressStubAdapter()],
    pollAttempts: 1,
    pollIntervalSeconds: 0.01
  )

  let bouncePlan = try engine.buildPlan(request: RepairRequest(action: .bounceFileProvider))
  let bounceCollector = ProgressCollector()
  let bounceOutcome = engine.execute(plan: bouncePlan, dryRun: false) {
    bounceCollector.record($0)
  }
  #expect(bounceOutcome.status == .succeeded)
  #expect(bounceCollector.updates.contains { $0.phase.contains("Signaling") })
  #expect(bounceCollector.updates.contains { $0.phase.contains("respawn") })

  let restartPlan = try engine.buildPlan(
    request: RepairRequest(action: .restartProvider, providerID: "google-drive")
  )
  let restartCollector = ProgressCollector()
  let restartOutcome = engine.execute(plan: restartPlan, dryRun: false) {
    restartCollector.record($0)
  }
  #expect(restartOutcome.status == .succeeded)
  #expect(restartCollector.updates.contains { $0.phase.contains("Quitting") })
  #expect(restartCollector.updates.contains { $0.phase.contains("Relaunching") })
}

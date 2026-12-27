import CloudVitalsCore
import Foundation
import Testing

private struct EvictSeamError: Error, Equatable { let message: String }

private final class EvictFakeRunner: ProcessRunning, @unchecked Sendable {
  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    ProcessResult(exitCode: 0, stdout: "", stderr: "")
  }
}

private final class EvictFakeProcesses: ProcessInspecting, @unchecked Sendable {
  func listProcesses() throws -> [ProcessSnapshot] { [] }
  func sendSignal(_ signal: Int32, to pid: Int32) throws {}
}

private struct EvictFakeClock: ClockProviding {
  func now() -> Date { Date(timeIntervalSince1970: 1_700_000_000) }
  func sleep(seconds: Double) {}
}

private final class EvictFakeFileSystem: FileSystemScanning, @unchecked Sendable {
  var cloudStorageRoot = "/Volumes/Test/Library/CloudStorage"
  var homeDirectory = "/Volumes/Test"
  var scanEntries: [FileSyncMetadata] = []
  var metadataByPath: [String: FileSyncMetadata] = [:]
  var evictedPaths: [String] = []
  var evictError: Error?

  func listDomainMounts() throws -> [String] { [] }
  func scanFolder(at path: String) throws -> [FileSyncMetadata] { scanEntries }
  func availableCapacityBytes(at path: String) throws -> Int64 { 500 * 1024 * 1024 }
  func moveItem(from sourcePath: String, to destinationPath: String) throws {}
  func cloneItem(from sourcePath: String, to destinationPath: String) throws {}
  func createDirectory(at path: String) throws {}
  func removeItem(at path: String) throws {}
  func fileExists(at path: String) -> Bool { true }

  func itemMetadata(at path: String) throws -> FileSyncMetadata {
    if let meta = metadataByPath[path] {
      return meta
    }
    let name = URL(fileURLWithPath: path).lastPathComponent
    return evictEntry(name, allocated: 2_048, uploaded: true)
  }

  func evictItem(at path: String) throws {
    if let evictError { throw evictError }
    evictedPaths.append(path)
  }
}

private func evictEntry(
  _ path: String,
  isDir: Bool = false,
  allocated: Int64 = 1_024,
  uploaded: Bool = false
) -> FileSyncMetadata {
  FileSyncMetadata(
    relativePath: path,
    isDirectory: isDir,
    fileSize: isDir ? 0 : max(allocated, 1_024),
    allocatedBytes: isDir ? 0 : allocated,
    isUploaded: uploaded,
    isUploading: false,
    isExcludedFromSync: false
  )
}

@Test func evictUploadedValidationRejectsMissingOutsideAndEmpty() {
  let fileSystem = EvictFakeFileSystem()
  let engine = RepairEngine(
    runner: EvictFakeRunner(),
    fileSystem: fileSystem,
    processes: EvictFakeProcesses(),
    clock: EvictFakeClock()
  )

  #expect(throws: RepairError.missingTargetPath) {
    try engine.buildPlan(request: RepairRequest(action: .evictUploaded))
  }
  #expect(throws: RepairError.pathOutsideCloudStorage("/tmp/outside")) {
    try engine.buildPlan(request: RepairRequest(action: .evictUploaded, targetPath: "/tmp/outside"))
  }

  fileSystem.scanEntries = [
    evictEntry("local-only.bin", allocated: 1_024, uploaded: false),
    evictEntry("already-dataless.bin", allocated: 0, uploaded: true),
    evictEntry("subdir", isDir: true, allocated: 0, uploaded: true),
  ]
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Archive"
  #expect(throws: RepairError.nothingToEvict(target)) {
    try engine.buildPlan(request: RepairRequest(action: .evictUploaded, targetPath: target))
  }

  fileSystem.scanEntries = [evictEntry("../escape.bin", allocated: 1_024, uploaded: true)]
  #expect(throws: RepairError.pathOutsideCloudStorage("../escape.bin")) {
    try engine.buildPlan(request: RepairRequest(action: .evictUploaded, targetPath: target))
  }
}

@Test func evictUploadedPlansPreviewsAndExecutesSafely() throws {
  let fileSystem = EvictFakeFileSystem()
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Archive"
  fileSystem.scanEntries = [
    evictEntry("a.bin", allocated: 2_048, uploaded: true),
    evictEntry("sub/b.bin", allocated: 4_096, uploaded: true),
    evictEntry("not-uploaded.bin", allocated: 1_024, uploaded: false),
  ]

  let engine = RepairEngine(
    runner: EvictFakeRunner(),
    fileSystem: fileSystem,
    processes: EvictFakeProcesses(),
    clock: EvictFakeClock()
  )
  let plan = try engine.buildPlan(
    request: RepairRequest(action: .evictUploaded, targetPath: target)
  )
  #expect(plan.affectedPaths == ["\(target)/a.bin", "\(target)/sub/b.bin"])
  #expect(plan.steps.count == 1)
  #expect(plan.steps[0].detail.contains("2 verified-uploaded"))

  let preview = engine.execute(plan: plan, dryRun: true)
  #expect(preview.status == .previewed)
  #expect(fileSystem.evictedPaths.isEmpty)

  let result = engine.execute(plan: plan, dryRun: false)
  #expect(result.status == .succeeded)
  #expect(fileSystem.evictedPaths == ["\(target)/a.bin", "\(target)/sub/b.bin"])
  #expect(result.verificationMessage.contains("Evicted 2 uploaded file(s)"))
}

@Test func evictUploadedRefusesUnuploadedTamperedOrErroringItems() {
  let fileSystem = EvictFakeFileSystem()
  let target = "/Volumes/Test/Library/CloudStorage/Drive/Archive"
  let engine = RepairEngine(
    runner: EvictFakeRunner(),
    fileSystem: fileSystem,
    processes: EvictFakeProcesses(),
    clock: EvictFakeClock()
  )

  let missingTargetPlan = RepairPlan(
    request: RepairRequest(action: .evictUploaded),
    steps: [],
    affectedPaths: ["\(target)/a.bin"]
  )
  #expect(engine.execute(plan: missingTargetPlan, dryRun: false).status == .failed)

  let badPathPlan = RepairPlan(
    request: RepairRequest(action: .evictUploaded, targetPath: target),
    steps: [],
    affectedPaths: ["/tmp/evil.bin"]
  )
  #expect(engine.execute(plan: badPathPlan, dryRun: false).status == .failed)

  let filePath = "\(target)/changed.bin"
  fileSystem.metadataByPath[filePath] = evictEntry("changed.bin", allocated: 1_024, uploaded: false)
  let validPlan = RepairPlan(
    request: RepairRequest(action: .evictUploaded, targetPath: target),
    steps: [],
    affectedPaths: [filePath]
  )
  let refused = engine.execute(plan: validPlan, dryRun: false)
  #expect(refused.status == .failed)
  #expect(fileSystem.evictedPaths.isEmpty)

  fileSystem.metadataByPath.removeValue(forKey: filePath)
  fileSystem.evictError = EvictSeamError(message: "evict boom")
  let failed = engine.execute(plan: validPlan, dryRun: false)
  #expect(failed.status == .failed)
  #expect(failed.verificationMessage.contains("Evict failed"))
}

@Test func parseUnifiedLogErrorsFiltersDeduplicatesAndCaps() {
  let raw = """
    Timestamp                       Ty Process[PID:TID]
    2026-12-27 04:10:01.000 E  fileproviderd[101:1] [com.apple.FileProvider:default] Error A

    2026-12-27 04:10:01.000 E  fileproviderd[101:1] [com.apple.FileProvider:default] Error A
    2026-12-27 04:10:02.000 E  fileproviderd[101:2] [com.apple.FileProvider:default] Error B
    2026-12-27 04:10:03.000 F  fileproviderd[101:3] [com.apple.FileProvider:default] Error C
    """

  let parsed = FileProviderParsers.parseUnifiedLogErrors(raw, limit: 2)
  #expect(parsed.count == 2)
  #expect(parsed[0].contains("Error B"))
  #expect(parsed[1].contains("Error C"))
  #expect(FileProviderParsers.parseUnifiedLogErrors(raw, limit: 0).isEmpty)

  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [],
    snapshotCheck: nil,
    dumpSummary: nil,
    driveState: nil,
    recentFileProviderErrors: parsed
  )
  #expect(report.recentFileProviderErrors == parsed)

  let rendered = CLIFormatter.renderDiagnosticReport(report, json: false)
  #expect(rendered.contains("Recent FileProvider Errors (2):"))
  #expect(rendered.contains("Error B"))
}

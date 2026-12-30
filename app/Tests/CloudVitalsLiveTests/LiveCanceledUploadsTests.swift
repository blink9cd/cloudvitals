import CloudVitalsCore
import CloudVitalsLive
import Foundation
import Testing

@Suite("CloudVitalsLive Canceled Uploads Tests")
struct LiveCanceledUploadsTests {
  @Test func googleDriveAdapterScansCanceledUploadsSkippingMetadataAndSymlinks() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-canceled-\(UUID().uuidString)", isDirectory: true)
    let accountDir = tempRoot.appendingPathComponent("10420001", isDirectory: true)
    try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let smallFile = accountDir.appendingPathComponent("notes.txt")
    let largeFile = accountDir.appendingPathComponent("clip04.mp4")
    let metadataFile = accountDir.appendingPathComponent("cancel_upload_data.txt")
    let dsStoreFile = accountDir.appendingPathComponent(".DS_Store")
    let dotFile = accountDir.appendingPathComponent(".hidden")
    let nestedDir = accountDir.appendingPathComponent("nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
    let nestedFile = nestedDir.appendingPathComponent("nested.bin")
    let tooDeepDir =
      accountDir
      .appendingPathComponent("d1/d2/d3/d4", isDirectory: true)
    try FileManager.default.createDirectory(at: tooDeepDir, withIntermediateDirectories: true)
    let tooDeepFile = tooDeepDir.appendingPathComponent("deep.bin")

    try Data(repeating: 0x41, count: 120).write(to: smallFile)
    try Data(repeating: 0x42, count: 5_000).write(to: largeFile)
    try Data("internal metadata".utf8).write(to: metadataFile)
    try Data("ds".utf8).write(to: dsStoreFile)
    try Data("hidden".utf8).write(to: dotFile)
    try Data(repeating: 0x43, count: 300).write(to: nestedFile)
    try Data(repeating: 0x44, count: 9_999).write(to: tooDeepFile)

    let symlinkFile = accountDir.appendingPathComponent("link.mp4")
    try FileManager.default.createSymbolicLink(
      atPath: symlinkFile.path,
      withDestinationPath: largeFile.path
    )

    let adapter = GoogleDriveAdapter(canceledUploadsDirectory: tempRoot.path)
    let summary = try #require(adapter.readCanceledUploads())

    #expect(summary.rootPath == tempRoot.standardizedFileURL.path)
    #expect(summary.items.count == 3)
    #expect(summary.totalBytes == 5_420)
    #expect(summary.items[0].fileName == "clip04.mp4")
    #expect(summary.items[0].sizeBytes == 5_000)
    #expect(summary.items[0].accountDirectory == "10420001")
    #expect(summary.items[1].fileName == "nested.bin")
    #expect(summary.items[1].sizeBytes == 300)
    #expect(summary.items[1].accountDirectory == "10420001")
    #expect(summary.items[2].fileName == "notes.txt")
    #expect(summary.items[2].sizeBytes == 120)
  }

  @Test func googleDriveAdapterReturnsNilForMissingOrEmptyOrMetadataOnlyDirectory() throws {
    let missingPath = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-missing-\(UUID().uuidString)")
      .path
    let missingAdapter = GoogleDriveAdapter(canceledUploadsDirectory: missingPath)
    #expect(missingAdapter.readCanceledUploads() == nil)

    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-empty-\(UUID().uuidString)", isDirectory: true)
    let accountDir = tempRoot.appendingPathComponent("acct1", isDirectory: true)
    try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    try Data("meta".utf8).write(to: accountDir.appendingPathComponent("cancel_upload_data.txt"))
    let emptyAdapter = GoogleDriveAdapter(canceledUploadsDirectory: tempRoot.path)
    #expect(emptyAdapter.readCanceledUploads() == nil)
  }

  @Test func cloudVitalsServiceScopesCanceledUploadsByProviderFilter() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-scope-\(UUID().uuidString)", isDirectory: true)
    let canceledDir = tempHome.appendingPathComponent(
      "Library/Application Support/Google/DriveFS/canceled_uploads/acct",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: canceledDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    try Data(repeating: 0x55, count: 2_048).write(
      to: canceledDir.appendingPathComponent("leftover.mov")
    )

    let stubRunner = EmptyRunner()
    let service = CloudVitalsService(
      runner: stubRunner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: stubRunner),
      clock: LiveClock(),
      adapters: [GoogleDriveAdapter(homeDirectory: tempHome.path), OneDriveAdapter()]
    )

    let unscoped = try service.runDoctor()
    #expect(unscoped.canceledUploads?.items.count == 1)
    #expect(unscoped.findings.contains { $0.code == .canceledUploads })

    let googleScoped = try service.runDoctor(providerID: "google-drive")
    #expect(googleScoped.canceledUploads?.items.count == 1)
    #expect(googleScoped.findings.contains { $0.code == .canceledUploads })

    let oneDriveScoped = try service.runDoctor(providerID: "onedrive")
    #expect(oneDriveScoped.canceledUploads == nil)
    #expect(!oneDriveScoped.findings.contains { $0.code == .canceledUploads })
  }
}

private struct EmptyRunner: ProcessRunning {
  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    ProcessResult(exitCode: 0, stdout: "", stderr: "", timedOut: false)
  }
}

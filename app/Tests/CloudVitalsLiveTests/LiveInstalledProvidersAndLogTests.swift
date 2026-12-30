import CloudVitalsCore
import CloudVitalsLive
import Foundation
import Testing

@Suite("CloudVitalsLive Installed Providers and Log Window Tests")
struct LiveInstalledProvidersAndLogTests {
  @Test func classifiesActiveOfflineDisabledNotConfiguredAndICloudDrive() throws {
    let fixture = try makeProviderClassificationFixture()
    defer { try? FileManager.default.removeItem(at: fixture.tempHome) }

    let report = try fixture.service.runDoctor()
    let byID = Dictionary(uniqueKeysWithValues: report.installedProviders.map { ($0.id, $0) })

    let google = try #require(byID["com.google.drivefs.fpext/domain1"])
    #expect(google.state == .active)
    #expect(google.folderPath == fixture.googleMount.standardizedFileURL.path)
    #expect(google.providerID == "google-drive")

    let box = try #require(byID["com.box.desktop.fileprovider/domain2"])
    #expect(box.state == .offline)
    #expect(box.detail == "Extension not running")
    #expect(box.folderPath == fixture.boxMount.standardizedFileURL.path)

    let icloud = try #require(byID["com.apple.CloudDocs.iCloudDriveFileProvider"])
    #expect(icloud.displayName == "iCloud Drive")
    #expect(icloud.state == .active)
    #expect(icloud.folderPath == fixture.cloudDocs.standardizedFileURL.path)

    let onedrive = try #require(byID["com.microsoft.OneDrive.FileProvider"])
    #expect(onedrive.state == .notConfigured)
    #expect(onedrive.folderPath == nil)
    #expect(onedrive.providerID == "onedrive")

    let dropbox = try #require(byID["com.getdropbox.dropbox.fileprovider"])
    #expect(dropbox.state == .disabled)
    #expect(dropbox.folderPath == nil)
    #expect(dropbox.providerID == "dropbox")

    #expect(byID["com.apple.Photos.PhotosFileProvider"] == nil)
    #expect(byID["com.apple.CloudDocs.iCloudDriveFileProviderManaged"] == nil)
  }

  private struct ProviderFixture {
    let tempHome: URL
    let cloudDocs: URL
    let googleMount: URL
    let boxMount: URL
    let service: CloudVitalsService
  }

  private func makeProviderClassificationFixture() throws -> ProviderFixture {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-providers-\(UUID().uuidString)", isDirectory: true)
    let cloudDocs = tempHome.appendingPathComponent(
      "Library/Mobile Documents/com~apple~CloudDocs",
      isDirectory: true
    )
    let googleMount = tempHome.appendingPathComponent(
      "Library/CloudStorage/GoogleDrive-user@example.com",
      isDirectory: true
    )
    let boxMount = tempHome.appendingPathComponent(
      "Library/CloudStorage/Box-Box",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: cloudDocs, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: googleMount, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: boxMount, withIntermediateDirectories: true)

    let pluginkitOutput = """
      +    com.google.drivefs.fpext(1.0)
      +    com.microsoft.OneDrive.FileProvider(24.0)
      -    com.getdropbox.dropbox.fileprovider(200.0)
      +    com.apple.CloudDocs.iCloudDriveFileProvider(1.0)
      +    com.apple.CloudDocs.iCloudDriveFileProviderManaged(1.0)
      +    com.apple.Photos.PhotosFileProvider(1.0)
      """
    let dumpOutput = """
      ==== com.google.drivefs.fpext/domain1 (Google Drive) ====
      mount: \(googleMount.path)
      extension: alive (4242)
      ==== com.box.desktop.fileprovider/domain2 (Box) ====
      mount: \(boxMount.path)
      """
    let runner = RecordingStubRunner(
      pluginkitStdout: pluginkitOutput,
      dumpStdoutByProvider: ["com.google.drivefs.fpext": dumpOutput],
      logStdout: ""
    )
    let service = CloudVitalsService(
      runner: runner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: runner),
      clock: LiveClock()
    )
    return ProviderFixture(
      tempHome: tempHome,
      cloudDocs: cloudDocs,
      googleMount: googleMount,
      boxMount: boxMount,
      service: service
    )
  }

  @Test func validatesLogWindowAllowlistAndClampsLogLimit() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-logwin-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let logLines = [
      "2026-04-01 10:00:01.000 E  fileproviderd[100:1] [com.apple.FileProvider] Error one",
      "2026-04-01 10:00:02.000 E  fileproviderd[100:1] [com.apple.FileProvider] Error two",
      "2026-04-01 10:00:03.000 E  fileproviderd[100:1] [com.apple.FileProvider] Error three",
    ].joined(separator: "\n")

    let runner = RecordingStubRunner(
      pluginkitStdout: "",
      dumpStdoutByProvider: [:],
      logStdout: logLines
    )
    let service = CloudVitalsService(
      runner: runner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: runner),
      clock: LiveClock()
    )

    let reportValid = try service.runDoctor(logWindow: "6h", logLimit: 2)
    #expect(runner.lastLogWindowArg == "6h")
    #expect(reportValid.recentFileProviderErrors.count == 2)

    let reportInvalid = try service.runDoctor(logWindow: "99d; rm -rf /", logLimit: 0)
    #expect(runner.lastLogWindowArg == "1h")
    #expect(reportInvalid.recentFileProviderErrors.count == 1)

    let reportHighLimit = try service.runDoctor(logWindow: "24h", logLimit: 9999)
    #expect(runner.lastLogWindowArg == "24h")
    #expect(reportHighLimit.recentFileProviderErrors.count == 3)
  }

  @Test func boxDisplayNameAvoidsFalsePositivesAndVersionIsBumped() throws {
    #expect(CloudVitalsLiveMarker.version == "0.4.1")
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-box-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let pluginkitOutput = """
      +    com.example.sandbox.fpext(1.0)
      +    com.example.toolbox.fpext(1.0)
      +    com.box.desktop.fileprovider(1.0)
      +    org.boxdrive.fpext(1.0)
      """
    let runner = RecordingStubRunner(
      pluginkitStdout: pluginkitOutput,
      dumpStdoutByProvider: [:],
      logStdout: ""
    )
    let service = CloudVitalsService(
      runner: runner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: runner),
      clock: LiveClock()
    )
    let report = try service.runDoctor()
    let byID = Dictionary(uniqueKeysWithValues: report.installedProviders.map { ($0.id, $0) })
    #expect(byID["com.example.sandbox.fpext"]?.displayName == "com.example.sandbox.fpext")
    #expect(byID["com.example.toolbox.fpext"]?.displayName == "com.example.toolbox.fpext")
    #expect(byID["com.box.desktop.fileprovider"]?.displayName == "Box")
    #expect(byID["org.boxdrive.fpext"]?.displayName == "Box")
  }

  @Test func runDoctorProviderFilterRetainsDriveFSAndGetDropboxDomains() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloudvitals-provider-filter-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let pluginkitOutput = """
      +    com.google.drivefs.fpext(1.0)
      +    com.getdropbox.fpext(1.0)
      """
    let googleDump = """
      ==== com.google.drivefs.fpext/personal (My Drive) ====
      mount: <FPFS>/personal
      extension: alive (4242)
      """
    let dropboxDump = """
      ==== com.getdropbox.fpext/work (Work Files) ====
      mount: <FPFS>/work
      extension: alive (5151)
      """
    let runner = RecordingStubRunner(
      pluginkitStdout: pluginkitOutput,
      dumpStdoutByProvider: [
        "com.google.drivefs.fpext": googleDump,
        "com.getdropbox.fpext": dropboxDump,
      ],
      logStdout: ""
    )
    let service = CloudVitalsService(
      runner: runner,
      fileSystem: LiveFileSystemScanner(homeDirectory: tempHome.path),
      processes: LiveProcessInspector(runner: runner),
      clock: LiveClock()
    )

    let googleReport = try service.runDoctor(providerID: "google-drive")
    #expect(googleReport.domains.map(\.id) == ["com.google.drivefs.fpext/personal"])
    #expect(googleReport.domains.first?.displayName == "My Drive")
    #expect(googleReport.domains.first?.mountPath == "<FPFS>/personal")

    let dropboxReport = try service.runDoctor(providerID: "dropbox")
    #expect(dropboxReport.domains.map(\.id) == ["com.getdropbox.fpext/work"])
    #expect(dropboxReport.domains.first?.displayName == "Work Files")
    #expect(dropboxReport.domains.first?.mountPath == "<FPFS>/work")
  }
}

private final class RecordingStubRunner: ProcessRunning, @unchecked Sendable {
  let pluginkitStdout: String
  let dumpStdoutByProvider: [String: String]
  let logStdout: String
  var lastLogWindowArg: String?

  init(
    pluginkitStdout: String,
    dumpStdoutByProvider: [String: String],
    logStdout: String
  ) {
    self.pluginkitStdout = pluginkitStdout
    self.dumpStdoutByProvider = dumpStdoutByProvider
    self.logStdout = logStdout
  }

  func run(
    executable: String,
    arguments: [String],
    timeoutSeconds: Double
  ) throws -> ProcessResult {
    if executable == "/usr/bin/pluginkit" {
      return ProcessResult(exitCode: 0, stdout: pluginkitStdout, stderr: "", timedOut: false)
    }
    if executable == "/usr/bin/fileproviderctl", arguments.first == "dump" {
      let provider = arguments.count >= 3 ? arguments[2] : ""
      let out = dumpStdoutByProvider[provider] ?? ""
      return ProcessResult(exitCode: 0, stdout: out, stderr: "", timedOut: false)
    }
    if executable == "/usr/bin/log" {
      if let idx = arguments.firstIndex(of: "--last"), idx + 1 < arguments.count {
        lastLogWindowArg = arguments[idx + 1]
      }
      return ProcessResult(exitCode: 0, stdout: logStdout, stderr: "", timedOut: false)
    }
    return ProcessResult(exitCode: 0, stdout: "", stderr: "", timedOut: false)
  }
}

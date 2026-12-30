import CloudVitalsCore
import Foundation
import Testing

@Suite("InstalledProviderStatus & DiagnosticReport Tests")
struct InstalledProviderStatusTests {
  @Test func installedProviderStatusRoundTripsJSONAndDefaults() throws {
    let active = InstalledProviderStatus(
      id: "com.google.drivefs.fpext",
      displayName: "Google Drive",
      state: .active,
      detail: "Synced mount in CloudStorage",
      folderPath: "/tmp/mock-home/Library/CloudStorage/GoogleDrive-user@example.com",
      providerID: "google-drive"
    )
    let notConfigured = InstalledProviderStatus(
      id: "com.microsoft.OneDrive.FileProvider",
      displayName: "OneDrive",
      state: .notConfigured,
      detail: "Extension installed; no folder mounted in CloudStorage"
    )

    #expect(active.id == "com.google.drivefs.fpext")
    #expect(active.state == .active)
    #expect(active.providerID == "google-drive")
    #expect(notConfigured.folderPath == nil)
    #expect(notConfigured.providerID == nil)

    let report = DiagnosticReport(
      overallSeverity: .ok,
      domains: [],
      findings: [],
      installedProviders: [active, notConfigured]
    )
    let encoded = try JSONEncoder().encode(report)
    let decoded = try JSONDecoder().decode(DiagnosticReport.self, from: encoded)
    #expect(decoded.installedProviders == [active, notConfigured])

    let defaultReport = DiagnosticReport(overallSeverity: .ok, domains: [], findings: [])
    #expect(defaultReport.installedProviders.isEmpty)
  }

  @Test func diagnosticsEnginePreservesInstalledProviders() {
    let provider = InstalledProviderStatus(
      id: "com.apple.CloudDocs.iCloudDriveFileProvider",
      displayName: "iCloud Drive",
      state: .active,
      detail: "Active in Mobile Documents; inspectable in Folder Monitor",
      folderPath: "/tmp/mock-home/Library/Mobile Documents/com~apple~CloudDocs",
      providerID: nil
    )
    let report = DiagnosticsEngine.evaluate(
      processes: [],
      domains: [],
      snapshotCheck: nil,
      dumpSummary: nil,
      driveState: nil,
      installedProviders: [provider]
    )
    #expect(report.installedProviders == [provider])
    #expect(ProviderInstallState.offline.rawValue == "offline")
    #expect(ProviderInstallState.disabled.rawValue == "disabled")
  }
}

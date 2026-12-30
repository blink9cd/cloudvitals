import CloudVitalsCore
import Foundation
import Testing

private struct DefaultAdapterStub: ProviderAdapter {
  let providerID = "stub"
  let displayName = "Stub"
  let applicationName = "Stub"
  let extensionProcessName = "StubExtension"

  func readEngineState() throws -> DriveEngineState? {
    nil
  }
}

private func makeGoogleDriveDomain() -> DomainInfo {
  DomainInfo(
    id: "com.google.drivefs.fpext~account",
    displayName: "Google Drive",
    mountPath: "/Volumes/Test/CloudStorage/GoogleDrive",
    extensionPID: 4200
  )
}

@Suite("Canceled Uploads Core Tests")
struct CanceledUploadsTests {
  @Test func defaultProviderAdapterReturnsNilCanceledUploads() {
    let stub = DefaultAdapterStub()
    #expect(stub.readCanceledUploads() == nil)
  }

  @Test func singleCanceledUploadEmitsWarningWithMatchedDomainAndDetail() {
    let item = CanceledUploadItem(
      fileName: "clip04.mp4",
      fullPath: "/tmp/DriveFS/canceled_uploads/12345/clip04.mp4",
      sizeBytes: 240_200_000,
      accountDirectory: "12345"
    )
    let summary = CanceledUploadsSummary(
      items: [item],
      totalBytes: 240_200_000,
      rootPath: "/tmp/DriveFS/canceled_uploads"
    )

    let report = DiagnosticsEngine.evaluate(
      processes: [],
      domains: [makeGoogleDriveDomain()],
      snapshotCheck: nil,
      dumpSummary: nil,
      driveState: nil,
      canceledUploads: summary
    )

    #expect(item.id == item.fullPath)
    #expect(report.overallSeverity == .warning)
    #expect(report.canceledUploads == summary)
    #expect(report.findings.count == 1)

    let finding = report.findings[0]
    #expect(finding.code == .canceledUploads)
    #expect(finding.severity == .warning)
    #expect(finding.title == "Google Drive canceled uploads found")
    #expect(finding.domainID == "com.google.drivefs.fpext~account")
    #expect(finding.cliCommand == "cloudvitals doctor --provider google-drive")
    #expect(finding.detail.contains("1 leftover canceled upload (240.2 MB)"))
    #expect(finding.detail.contains("clip04.mp4"))
    #expect(!finding.detail.contains("more"))
  }

  @Test func multipleCanceledUploadsOverThreeShowsOverflowAndNilDomainWhenUnmatched() throws {
    let items = (1...5).map { idx in
      CanceledUploadItem(
        fileName: "file\(idx).mov",
        fullPath: "/tmp/DriveFS/canceled_uploads/acct/file\(idx).mov",
        sizeBytes: 1_000_000,
        accountDirectory: "acct"
      )
    }
    let summary = CanceledUploadsSummary(
      items: items,
      totalBytes: 5_000_000,
      rootPath: "/tmp/DriveFS/canceled_uploads"
    )
    let nonGoogleDomain = DomainInfo(
      id: "com.microsoft.OneDrive.FileProvider",
      displayName: "OneDrive",
      mountPath: "/Volumes/Test/CloudStorage/OneDrive",
      extensionPID: 5100
    )

    let report = DiagnosticsEngine.evaluate(
      processes: [],
      domains: [nonGoogleDomain],
      snapshotCheck: nil,
      dumpSummary: nil,
      driveState: nil,
      canceledUploads: summary
    )

    #expect(report.overallSeverity == .warning)
    let finding = try #require(report.findings.first { $0.code == .canceledUploads })
    #expect(finding.domainID == nil)
    #expect(finding.detail.contains("5 leftover canceled uploads (5.0 MB)"))
    #expect(finding.detail.contains("file1.mov, file2.mov, file3.mov (and 2 more)"))
  }

  @Test func emptyCanceledUploadsEmitsNoFinding() {
    let emptySummary = CanceledUploadsSummary(
      items: [],
      totalBytes: 0,
      rootPath: "/tmp/DriveFS/canceled_uploads"
    )

    let report = DiagnosticsEngine.evaluate(
      processes: [],
      domains: [makeGoogleDriveDomain()],
      snapshotCheck: nil,
      dumpSummary: nil,
      driveState: nil,
      canceledUploads: emptySummary
    )

    #expect(report.overallSeverity == .ok)
    #expect(report.findings.map(\.code) == [.healthy])
  }

  @Test func cliFormatterRendersCanceledUploadsAndCapsAtTenWithOverflow() {
    let items = (1...12).map { idx in
      CanceledUploadItem(
        fileName: "video_\(idx).mp4",
        fullPath: "/tmp/DriveFS/canceled_uploads/acct/video_\(idx).mp4",
        sizeBytes: 1_500_000,
        accountDirectory: "acct"
      )
    }
    let summary = CanceledUploadsSummary(
      items: items,
      totalBytes: 18_000_000,
      rootPath: "/tmp/DriveFS/canceled_uploads"
    )
    let report = DiagnosticsEngine.evaluate(
      processes: [],
      domains: [makeGoogleDriveDomain()],
      snapshotCheck: nil,
      dumpSummary: nil,
      driveState: nil,
      canceledUploads: summary
    )

    let text = CLIFormatter.renderDiagnosticReport(report, json: false)
    #expect(text.contains("Canceled Uploads (12, 18.0 MB):"))
    #expect(text.contains("video_1.mp4 (1.5 MB)"))
    #expect(text.contains("video_10.mp4 (1.5 MB)"))
    #expect(!text.contains("video_11.mp4"))
    #expect(text.contains("... and 2 more"))

    let smallSummary = CanceledUploadsSummary(
      items: [items[0]],
      totalBytes: 1_500_000,
      rootPath: "/tmp/DriveFS/canceled_uploads"
    )
    let smallReport = DiagnosticsEngine.evaluate(
      processes: [],
      domains: [],
      snapshotCheck: nil,
      dumpSummary: nil,
      driveState: nil,
      canceledUploads: smallSummary
    )
    let smallText = CLIFormatter.renderDiagnosticReport(smallReport, json: false)
    #expect(smallText.contains("Canceled Uploads (1, 1.5 MB):"))
    #expect(!smallText.contains("... and"))
  }

  @Test func diagnosticReportWithCanceledUploadsRoundTripsJSON() throws {
    let item = CanceledUploadItem(
      fileName: "archive.zip",
      fullPath: "/tmp/DriveFS/canceled_uploads/999/archive.zip",
      sizeBytes: 42_000,
      accountDirectory: "999"
    )
    let summary = CanceledUploadsSummary(
      items: [item],
      totalBytes: 42_000,
      rootPath: "/tmp/DriveFS/canceled_uploads"
    )
    let report = DiagnosticsEngine.evaluate(
      processes: [],
      domains: [makeGoogleDriveDomain()],
      snapshotCheck: nil,
      dumpSummary: nil,
      driveState: nil,
      canceledUploads: summary
    )

    let json = CLIFormatter.renderDiagnosticReport(report, json: true)
    let decoded = try JSONDecoder().decode(DiagnosticReport.self, from: Data(json.utf8))
    #expect(decoded == report)
    #expect(decoded.canceledUploads == summary)
  }
}

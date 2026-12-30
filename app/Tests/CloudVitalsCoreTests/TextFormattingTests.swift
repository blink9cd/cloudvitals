// Unit tests for CloudVitalsCore text formatting and compact tray summary helpers.
import Testing

@testable import CloudVitalsCore

private func makeFinding(_ code: FindingCode, detail: String) -> DiagnosticFinding {
  DiagnosticFinding(
    id: code.rawValue,
    code: code,
    severity: code == .healthy ? .ok : .warning,
    title: code.rawValue,
    detail: detail
  )
}

@Test func compactTrayDetailFormatsStuckRetriesAndCanceledUploads() {
  let item = CanceledUploadItem(
    fileName: "archive.zip",
    fullPath: "/tmp/canceled_uploads/archive.zip",
    sizeBytes: 240_200_000,
    accountDirectory: "account-1"
  )
  let canceledSummary = CanceledUploadsSummary(
    items: [item],
    totalBytes: 240_200_000,
    rootPath: "/tmp/canceled_uploads"
  )

  #expect(
    compactTrayDetail(for: makeFinding(.stuckRetry, detail: "1 wedged retry item detected."))
      == "1 item"
  )
  #expect(
    compactTrayDetail(for: makeFinding(.stuckRetry, detail: "3 wedged retry items detected."))
      == "3 items"
  )
  #expect(
    compactTrayDetail(for: makeFinding(.stuckRetry, detail: "Wedged entries detected."))
      == "Wedged"
  )
  #expect(compactTrayDetail(for: makeFinding(.stuckRetry, detail: "")) == "Wedged")

  let canceledFinding = makeFinding(
    .canceledUploads,
    detail: "1 leftover canceled upload (240.2 MB) in DriveFS/canceled_uploads."
  )
  #expect(
    compactTrayDetail(for: canceledFinding, canceledUploads: canceledSummary)
      == CLIFormatter.formatBytes(240_200_000)
  )
  #expect(compactTrayDetail(for: canceledFinding) == "1 file")
  #expect(
    compactTrayDetail(for: makeFinding(.canceledUploads, detail: "Leftover uploads remain."))
      == "Leftover files"
  )
}

@Test func compactTrayDetailFormatsBlockersUntrackedAndStaticCodes() {
  #expect(
    compactTrayDetail(for: makeFinding(.syncBlockers, detail: "8 sync-blocking filenames detected"))
      == "8 blockers"
  )
  #expect(
    compactTrayDetail(for: makeFinding(.syncBlockers, detail: "Filenames need renaming"))
      == "Blockers"
  )
  #expect(
    compactTrayDetail(for: makeFinding(.untrackedFiles, detail: "4 untracked files on disk"))
      == "4 files"
  )
  #expect(
    compactTrayDetail(for: makeFinding(.untrackedFiles, detail: "Untracked local files"))
      == "Untracked"
  )
  #expect(
    compactTrayDetail(for: makeFinding(.uploadErrors, detail: "1 upload error reported"))
      == "1 error"
  )
  #expect(
    compactTrayDetail(for: makeFinding(.uploadErrors, detail: "3 upload errors reported"))
      == "3 errors"
  )
  #expect(
    compactTrayDetail(for: makeFinding(.uploadErrors, detail: "Upload errors detected"))
      == "Errors"
  )

  let staticCases: [(FindingCode, String)] = [
    (.snapshotDrift, "Drift detected"),
    (.staleFSEvents, "Restart needed"),
    (.providerOffline, "Offline"),
    (.disabledExtension, "Disabled"),
    (.highCPU, "High CPU"),
    (.providerSyncActive, "Syncing"),
    (.healthy, "Healthy"),
  ]
  for (code, expected) in staticCases {
    #expect(compactTrayDetail(for: makeFinding(code, detail: "Detail.")) == expected)
  }
}

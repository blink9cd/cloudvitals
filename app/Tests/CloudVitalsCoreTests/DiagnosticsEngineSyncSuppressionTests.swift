// Tests verifying domain-scoped snapshot-drift sync suppression in DiagnosticsEngine.
import CloudVitalsCore
import Testing

private let googleDriveDomain = DomainInfo(
  id: "com.google.drivefs.fpext/personal",
  displayName: "Google Drive",
  mountPath: "/Volumes/Test/CloudStorage/GoogleDrive",
  extensionPID: 101
)

private let oneDriveDomain = DomainInfo(
  id: "com.microsoft.OneDrive.FileProvider/work",
  displayName: "OneDrive",
  mountPath: "/Volumes/Test/CloudStorage/OneDrive",
  extensionPID: 202
)

private let untrackedSnapshotCheck = SnapshotCheckResult(
  diskToFSSnapshotFailedCount: 2,
  diskToFSSnapshotTotalCount: 20,
  onDiskNotInFSSnapshotPaths: ["Docs/a.txt"],
  succeeded: false
)

private let busyDriveQueueState = DriveEngineState(
  operationQueueSize: 4,
  allDownloads: 0,
  changeIDsUpToDate: false,
  largestLocalChangeID: 50,
  fetchingChanges: true
)

private let activeTransfer = TransferProgress(
  completedBytes: 10, totalBytes: 100, activeJobCount: 2
)

@Test func oneDriveDriftNotSuppressedByActiveGoogleDriveSync() {
  let googleActiveDump = DumpSummary(
    domains: [googleDriveDomain, oneDriveDomain],
    transferProgress: activeTransfer,
    domainTransferProgress: [googleDriveDomain.id: activeTransfer]
  )

  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [googleDriveDomain, oneDriveDomain],
    snapshotCheck: untrackedSnapshotCheck,
    dumpSummary: googleActiveDump,
    driveState: busyDriveQueueState,
    targetPath: oneDriveDomain.mountPath
  )

  let drift = report.findings.first { $0.code == .snapshotDrift }
  #expect(drift?.severity == .error)
  #expect(drift?.domainID == oneDriveDomain.id)
}

@Test func googleDriveDriftSuppressedByBusyDriveQueueOrDomainProgress() {
  let queueReport = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [googleDriveDomain, oneDriveDomain],
    snapshotCheck: untrackedSnapshotCheck,
    dumpSummary: nil,
    driveState: busyDriveQueueState,
    targetPath: googleDriveDomain.mountPath
  )
  let queueDrift = queueReport.findings.first { $0.code == .snapshotDrift }
  #expect(queueDrift?.severity == .warning)
  #expect(queueDrift?.title == "In-flight snapshot sync")
  #expect(queueDrift?.domainID == googleDriveDomain.id)

  let googleActiveDump = DumpSummary(
    domains: [googleDriveDomain, oneDriveDomain],
    transferProgress: activeTransfer,
    domainTransferProgress: [googleDriveDomain.id: activeTransfer]
  )
  let transferReport = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [googleDriveDomain, oneDriveDomain],
    snapshotCheck: untrackedSnapshotCheck,
    dumpSummary: googleActiveDump,
    driveState: nil,
    targetPath: googleDriveDomain.mountPath
  )
  let transferDrift = transferReport.findings.first { $0.code == .snapshotDrift }
  #expect(transferDrift?.severity == .warning)
  #expect(transferDrift?.title == "In-flight snapshot sync")
}

@Test func googleDisplayNameWithoutDriveFSMatchesBusyDriveQueue() {
  let googleNamedDomain = DomainInfo(
    id: "com.custom.provider/work",
    // prose: ignore[workspace] Google Workspace is the product name
    displayName: "Google Workspace",
    mountPath: "/Volumes/Test/CloudStorage/Work",
    extensionPID: 303
  )

  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [googleNamedDomain],
    snapshotCheck: untrackedSnapshotCheck,
    dumpSummary: nil,
    driveState: busyDriveQueueState,
    targetPath: googleNamedDomain.mountPath
  )

  let drift = report.findings.first { $0.code == .snapshotDrift }
  #expect(drift?.severity == .warning)
  #expect(drift?.title == "In-flight snapshot sync")
  #expect(drift?.domainID == googleNamedDomain.id)
}

@Test func snapshotDriftWithNoMatchedDomainDoesNotSuppressOnBusyDriveQueue() {
  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [],
    snapshotCheck: untrackedSnapshotCheck,
    dumpSummary: nil,
    driveState: busyDriveQueueState
  )

  let drift = report.findings.first { $0.code == .snapshotDrift }
  #expect(drift?.severity == .error)
  #expect(drift?.domainID == nil)
}

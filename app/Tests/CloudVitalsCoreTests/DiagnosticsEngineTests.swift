import CloudVitalsCore
import MenubarKitCore
import Testing

private func makeDomain(id: String = "com.example.drive") -> DomainInfo {
  DomainInfo(
    id: id,
    displayName: "Example Drive",
    mountPath: "/Volumes/Test/CloudStorage/Example",
    extensionPID: 4200,
    fsEventUUID: "UUID-1000",
    fsEventStreamID: 42
  )
}

@Test func staleFSEventsEmitsErrorWithBounceRecommendation() {
  let processes = [
    ProcessSnapshot(
      pid: 101,
      elapsedSeconds: 86_400,
      command: "/System/Library/Frameworks/FileProvider.framework/Support/fileproviderd"
    ),
    ProcessSnapshot(
      pid: 202,
      elapsedSeconds: 300,
      command:
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/FSEvents.framework/Support/fseventsd"
    ),
  ]

  let report = DiagnosticsEngine.evaluate(
    processes: processes,
    domains: [makeDomain()],
    snapshotCheck: nil,
    dumpSummary: nil,
    driveState: nil
  )

  #expect(report.overallSeverity == .error)
  #expect(report.light == .failed)
  #expect(report.findings.count == 1)

  let finding = report.findings[0]
  #expect(finding.code == .staleFSEvents)
  #expect(finding.severity == .error)
  #expect(finding.recommendedAction == .bounceFileProvider)
  #expect(finding.cliCommand == "cloudvitals fix --action bounce-fileprovider --yes")
}

@Test func healthyProcessesDoNotTriggerStaleFSEvents() {
  let processes = [
    ProcessSnapshot(pid: 101, elapsedSeconds: 300, command: "fileproviderd"),
    ProcessSnapshot(pid: 202, elapsedSeconds: 86_400, command: "fseventsd"),
  ]

  let report = DiagnosticsEngine.evaluate(
    processes: processes,
    domains: [makeDomain()],
    snapshotCheck: SnapshotCheckResult(
      diskToFSSnapshotFailedCount: 0,
      diskToFSSnapshotTotalCount: 50,
      fsToFPSnapshotFailedCount: 0,
      fsToFPSnapshotTotalCount: 50,
      succeeded: true
    ),
    dumpSummary: DumpSummary(domains: [makeDomain()]),
    driveState: DriveEngineState(
      operationQueueSize: 0,
      allDownloads: 0,
      changeIDsUpToDate: true,
      largestLocalChangeID: 100,
      fetchingChanges: false
    )
  )

  #expect(report.overallSeverity == .ok)
  #expect(report.light == .good)
  #expect(report.findings.count == 1)
  #expect(report.findings[0].code == .healthy)
  #expect(report.findings[0].severity == .ok)
}

@Test func snapshotDriftEmitsWarningWhenIsolatedAndErrorWhenSevere() {
  let warningCheck = SnapshotCheckResult(
    diskToFSSnapshotFailedCount: 0,
    diskToFSSnapshotTotalCount: 100,
    fsToFPSnapshotFailedCount: 4,
    fsToFPSnapshotTotalCount: 100,
    succeeded: false
  )

  let warningReport = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [makeDomain()],
    snapshotCheck: warningCheck,
    dumpSummary: nil,
    driveState: nil
  )

  #expect(warningReport.overallSeverity == .warning)
  #expect(warningReport.findings.count == 1)
  #expect(warningReport.findings[0].code == .snapshotDrift)
  #expect(warningReport.findings[0].severity == .warning)
  #expect(warningReport.findings[0].recommendedAction == .retriggerUntracked)
  #expect(
    warningReport.findings[0].cliCommand
      == "cloudvitals fix --action retrigger-untracked --path <folder> --yes"
  )

  let untrackedCheck = SnapshotCheckResult(
    diskToFSSnapshotFailedCount: 5,
    diskToFSSnapshotTotalCount: 100,
    onDiskNotInFSSnapshotPaths: ["Photos/a.jpg"],
    untrackedShouldBePaths: ["Photos/b.jpg"],
    succeeded: false
  )

  let errorReport = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [makeDomain()],
    snapshotCheck: untrackedCheck,
    dumpSummary: nil,
    driveState: nil,
    targetPath: "/Volumes/Test/CloudStorage/Example/Photos"
  )

  #expect(errorReport.overallSeverity == .error)
  #expect(errorReport.findings.count == 1)
  #expect(errorReport.findings[0].code == .snapshotDrift)
  #expect(errorReport.findings[0].severity == .error)
  #expect(
    errorReport.findings[0].cliCommand
      == "cloudvitals fix --action retrigger-untracked --path '/Volumes/Test/CloudStorage/Example/Photos' --yes"
  )
}

@Test func snapshotDriftEscalatesToErrorWhenCombinedWithStaleFSEvents() {
  let processes = [
    ProcessSnapshot(pid: 101, elapsedSeconds: 5_000, command: "fileproviderd"),
    ProcessSnapshot(pid: 202, elapsedSeconds: 100, command: "fseventsd"),
  ]
  let check = SnapshotCheckResult(
    diskToFSSnapshotFailedCount: 2,
    diskToFSSnapshotTotalCount: 20,
    fsToFPSnapshotFailedCount: 1,
    fsToFPSnapshotTotalCount: 20,
    succeeded: false
  )

  let report = DiagnosticsEngine.evaluate(
    processes: processes,
    domains: [],
    snapshotCheck: check,
    dumpSummary: nil,
    driveState: nil
  )

  #expect(report.overallSeverity == .error)
  #expect(report.findings.map(\.code) == [.staleFSEvents, .snapshotDrift])
  #expect(report.findings.map(\.severity) == [.error, .warning])
}

@Test func stuckRetriesEmitWarningAndSortAfterErrors() {
  let processes = [
    ProcessSnapshot(pid: 101, elapsedSeconds: 1_000, command: "fileproviderd"),
    ProcessSnapshot(pid: 202, elapsedSeconds: 50, command: "fseventsd"),
  ]
  let dump = DumpSummary(
    domains: [makeDomain()],
    transferProgress: TransferProgress(completedBytes: 256, totalBytes: 1_024, activeJobCount: 2),
    stuckRetries: [
      StuckRetryItem(identifier: "item-1", reason: "excludedFromSync", nextRetry: "never"),
      StuckRetryItem(identifier: "item-2", reason: "itemNotFound", nextRetry: "never"),
    ]
  )

  let report = DiagnosticsEngine.evaluate(
    processes: processes,
    domains: [makeDomain()],
    snapshotCheck: nil,
    dumpSummary: dump,
    driveState: nil
  )

  #expect(report.overallSeverity == .error)
  #expect(report.findings.map(\.code) == [.staleFSEvents, .stuckRetry, .providerSyncActive])
  #expect(report.findings.map(\.severity) == [.error, .warning, .ok])
  #expect(report.findings[1].recommendedAction == .bounceFileProvider)
  #expect(report.transferProgress == dump.transferProgress)
}

@Test func highCPUExtensionPopulatesMatchingDomainIDByPIDOrProviderName() {
  let googleID = "com.google.drivefs.fpext/personal"
  let oneDriveID = "com.microsoft.OneDrive.FileProvider/work"
  let dropboxID = "com.getdropbox.dropbox.fileprovider/main"
  let domains = [
    DomainInfo(
      id: googleID, displayName: "Google Drive",
      mountPath: "/Volumes/Test/CloudStorage/GoogleDrive", extensionPID: 202
    ),
    DomainInfo(
      id: oneDriveID, displayName: "OneDrive",
      mountPath: "/Volumes/Test/CloudStorage/OneDrive"
    ),
    DomainInfo(
      id: dropboxID, displayName: "Dropbox",
      mountPath: "/Volumes/Test/CloudStorage/Dropbox"
    ),
  ]
  let processes = [
    ProcessSnapshot(pid: 101, elapsedSeconds: 60, command: "fileproviderd", cpuPercent: 95.0),
    ProcessSnapshot(
      pid: 202, elapsedSeconds: 60, command: "DFSFileProviderExtension", cpuPercent: 90.0
    ),
    ProcessSnapshot(
      pid: 303, elapsedSeconds: 60, command: "OneDriveFileProvider", cpuPercent: 90.0
    ),
    ProcessSnapshot(
      pid: 404, elapsedSeconds: 60, command: "DropboxFileProvider", cpuPercent: 90.0
    ),
    ProcessSnapshot(
      pid: 505, elapsedSeconds: 60, command: "CustomFileProvider", cpuPercent: 90.0
    ),
  ]

  let report = DiagnosticsEngine.evaluate(
    processes: processes, domains: domains,
    snapshotCheck: nil, dumpSummary: nil, driveState: nil
  )
  let cpuByID = Dictionary(
    uniqueKeysWithValues: report.findings
      .filter { $0.code == .highCPU }
      .map { ($0.id, $0.domainID) }
  )
  #expect(cpuByID["high-cpu-fileproviderd-101"] == .some(nil))
  #expect(cpuByID["high-cpu-dfsfileproviderextension-202"] == googleID)
  #expect(cpuByID["high-cpu-onedrivefileprovider-303"] == oneDriveID)
  #expect(cpuByID["high-cpu-dropboxfileprovider-404"] == dropboxID)
  #expect(cpuByID["high-cpu-customfileprovider-505"] == .some(nil))
}

@Test func highCPUExtensionMatchesGoogleDriveByNameWhenPIDMissing() {
  let googleID = "com.google.drivefs.fpext/personal"
  let googleDomain = DomainInfo(
    id: googleID,
    displayName: "Google Drive",
    mountPath: "/Volumes/Test/CloudStorage/GoogleDrive"
  )
  let process = ProcessSnapshot(
    pid: 999, elapsedSeconds: 60, command: "DFSFileProviderExtension", cpuPercent: 90.0
  )
  let report = DiagnosticsEngine.evaluate(
    processes: [process],
    domains: [googleDomain],
    snapshotCheck: nil, dumpSummary: nil, driveState: nil
  )
  #expect(report.findings.first?.domainID == googleID)
}

@Test func activeSyncWithNoErrorsOrWarningsIncludesHealthyFallbackAndBlueLight() {
  let dump = DumpSummary(
    transferProgress: TransferProgress(completedBytes: 512, totalBytes: 2_048, activeJobCount: 3)
  )

  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [makeDomain()],
    snapshotCheck: nil,
    dumpSummary: dump,
    driveState: nil
  )

  #expect(report.overallSeverity == .ok)
  #expect(report.light == .finding)
  #expect(report.findings.map(\.code) == [.providerSyncActive, .healthy])
}

@Test func driveOperationQueueTriggersActiveSyncFinding() {
  let driveState = DriveEngineState(
    operationQueueSize: 5,
    allDownloads: 0,
    changeIDsUpToDate: false,
    largestLocalChangeID: 900,
    fetchingChanges: true
  )

  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [makeDomain()],
    snapshotCheck: nil,
    dumpSummary: nil,
    driveState: driveState
  )

  #expect(report.overallSeverity == .ok)
  #expect(report.driveState == driveState)
  #expect(report.findings.map(\.code) == [.providerSyncActive, .healthy])
}

@Test func untrackedShouldBePathsAloneEscalateSnapshotDriftToError() {
  let check = SnapshotCheckResult(
    diskToFSSnapshotFailedCount: 1,
    diskToFSSnapshotTotalCount: 10,
    untrackedShouldBePaths: ["Docs/report.pdf"],
    succeeded: false
  )

  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [],
    snapshotCheck: check,
    dumpSummary: nil,
    driveState: nil
  )

  #expect(report.overallSeverity == .error)
  #expect(report.findings.count == 1)
  #expect(report.findings[0].severity == .error)
  #expect(report.findings[0].domainID == nil)
}

@Test func diskToFSMtimeMismatchWithoutUntrackedPathsIsHealthy() {
  let check = SnapshotCheckResult(
    diskToFSSnapshotFailedCount: 2,
    diskToFSSnapshotTotalCount: 20,
    fsToFPSnapshotFailedCount: 0,
    fsToFPSnapshotTotalCount: 20,
    onDiskNotInFSSnapshotPaths: [],
    untrackedShouldBePaths: [],
    succeeded: false
  )

  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [makeDomain()],
    snapshotCheck: check,
    dumpSummary: nil,
    driveState: nil
  )

  #expect(report.overallSeverity == .ok)
  #expect(report.light == .good)
  #expect(report.findings.map(\.code) == [.healthy])
}

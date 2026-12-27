import CloudVitalsCore
import Foundation
import Testing

// MARK: - Feature 1: Runaway CPU & Memory Watchdog

@Test func processSnapshotDefaultsAndJSONRoundTrip() throws {
  let defaultProc = ProcessSnapshot(pid: 10, elapsedSeconds: 60, command: "fileproviderd")
  #expect(defaultProc.cpuPercent == 0.0)
  #expect(defaultProc.memoryPercent == 0.0)

  let busyProc = ProcessSnapshot(
    pid: 20,
    elapsedSeconds: 120,
    command: "/System/Library/Frameworks/FileProvider.framework/Support/fileproviderd",
    cpuPercent: 162.4,
    memoryPercent: 3.8
  )
  #expect(busyProc.cpuPercent == 162.4)
  #expect(busyProc.memoryPercent == 3.8)

  let data = try JSONEncoder().encode(busyProc)
  let decoded = try JSONDecoder().decode(ProcessSnapshot.self, from: data)
  #expect(decoded == busyProc)
}

@Test func parseProcessTableSupportsFiveColumnFormatAndMalformedLines() {
  let extPath = "/Applications/Google Drive.app/Contents/MacOS/DFSFileProviderExtension"
  let table = """
      PID  %CPU %MEM     ELAPSED COMM
      101 164.5  2.3    04:46:49 /System/Library/Frameworks/FileProvider.framework/Support/fileproviderd
      202  92.1  1.4 03-22:05:47 \(extPath)
      303   0.0  0.1       00:12 /Applications/Google Drive.app/Contents/MacOS/Google Drive
      404  bad   1.0       00:10 /bin/ignored
      505  10.0  bad       00:10 /bin/ignored
      606  10.0  1.0     badtime /bin/ignored
      707  10.0
    """

  let snapshots = ProcessParser.parseProcessTable(table)
  #expect(snapshots.count == 3)
  #expect(
    snapshots[0]
      == ProcessSnapshot(
        pid: 101,
        elapsedSeconds: 17_209,
        command: "/System/Library/Frameworks/FileProvider.framework/Support/fileproviderd",
        cpuPercent: 164.5,
        memoryPercent: 2.3
      )
  )
  #expect(
    snapshots[1]
      == ProcessSnapshot(
        pid: 202,
        elapsedSeconds: 338_747,
        command: extPath,
        cpuPercent: 92.1,
        memoryPercent: 1.4
      )
  )
  #expect(
    snapshots[2]
      == ProcessSnapshot(
        pid: 303,
        elapsedSeconds: 12,
        command: "/Applications/Google Drive.app/Contents/MacOS/Google Drive",
        cpuPercent: 0.0,
        memoryPercent: 0.1
      )
  )
}

@Test func diagnosticsEngineFlagsRunawayFileProviderDaemon() {
  let daemonPath = "/System/Library/Frameworks/FileProvider.framework/Support/fileproviderd"
  let errorReport = DiagnosticsEngine.evaluate(
    processes: [
      makeCPUProcess(101, command: daemonPath, cpu: 155.2),
      makeCPUProcess(606, command: "/usr/bin/clang", cpu: 320.0),
      makeCPUProcess(607, command: "", cpu: 100.0),
    ],
    domains: [],
    snapshotCheck: nil,
    dumpSummary: nil,
    driveState: nil
  )
  #expect(errorReport.overallSeverity == .error)
  #expect(errorReport.findings.count == 1)
  #expect(errorReport.findings[0].code == .highCPU)
  #expect(errorReport.findings[0].detail.contains("fileproviderd"))
  #expect(errorReport.findings[0].detail.contains("155.2%"))
  #expect(errorReport.findings[0].recommendedAction == .bounceFileProvider)

  let warnReport = DiagnosticsEngine.evaluate(
    processes: [makeCPUProcess(102, command: "fileproviderd", cpu: 95.5)],
    domains: [],
    snapshotCheck: nil,
    dumpSummary: nil,
    driveState: nil
  )
  #expect(warnReport.overallSeverity == .warning)
  #expect(warnReport.findings.count == 1)
  #expect(warnReport.findings[0].code == .highCPU)
  #expect(warnReport.findings[0].recommendedAction == .bounceFileProvider)
}

private func makeCPUProcess(
  _ pid: Int32,
  command: String,
  cpu: Double
) -> ProcessSnapshot {
  ProcessSnapshot(
    pid: pid,
    elapsedSeconds: 3_600,
    command: command,
    cpuPercent: cpu,
    memoryPercent: 1.5
  )
}

@Test func diagnosticsEngineFlagsRunawayProviderExtensions() {
  let processes = [
    makeCPUProcess(202, command: "/Apps/GoogleDrive/DFSFileProviderExtension", cpu: 85.0),
    makeCPUProcess(303, command: "/Apps/OneDrive/OneDriveFileProvider", cpu: 150.0),
    makeCPUProcess(404, command: "/Apps/Dropbox/DropboxFileProvider", cpu: 80.0),
    makeCPUProcess(505, command: "/Library/Extensions/CustomFileProvider", cpu: 180.0),
    makeCPUProcess(707, command: "/Apps/Other/FileProvider", cpu: 45.0),
  ]

  let report = DiagnosticsEngine.evaluate(
    processes: processes,
    domains: [],
    snapshotCheck: nil,
    dumpSummary: nil,
    driveState: nil
  )

  let cpuFindings = report.findings.filter { $0.code == .highCPU }
  #expect(cpuFindings.count == 4)
  #expect(
    cpuFindings.first { $0.detail.contains("DFSFileProviderExtension") }?
      .cliCommand?.contains("google-drive") == true
  )
  #expect(
    cpuFindings.first { $0.detail.contains("OneDriveFileProvider") }?
      .cliCommand?.contains("onedrive") == true
  )
  #expect(
    cpuFindings.first { $0.detail.contains("DropboxFileProvider") }?
      .cliCommand?.contains("dropbox") == true
  )
  #expect(
    cpuFindings.first { $0.detail.contains("CustomFileProvider") }?
      .cliCommand?.contains("<provider>") == true
  )
  #expect(cpuFindings.allSatisfy { $0.recommendedAction == .restartProvider })
}

// MARK: - Feature 2: Disabled FileProvider Extension Detection

@Test func parsePluginkitOutputHandlesEnabledDisabledAndMalformedLines() throws {
  let sample =
    "+    com.google.drivefs.fpext(132.0)\n"
    + "-    com.microsoft.OneDrive.FileProvider(26.0)\n"
    + "     com.apple.CloudDocs.iCloudDriveFileProvider(1.0)\n"
    + "!    com.dropbox.client.FileProvider(200.1)\n"
    + "-    com.example.noversion\n"
    + "+\n"
    + "-\n"
    + "   \n"

  let parsed = FileProviderParsers.parsePluginkitOutput(sample)
  #expect(
    parsed == [
      ExtensionStatus(id: "com.google.drivefs.fpext", isEnabled: true),
      ExtensionStatus(id: "com.microsoft.OneDrive.FileProvider", isEnabled: false),
      ExtensionStatus(id: "com.apple.CloudDocs.iCloudDriveFileProvider", isEnabled: true),
      ExtensionStatus(id: "com.dropbox.client.FileProvider", isEnabled: true),
      ExtensionStatus(id: "com.example.noversion", isEnabled: false),
    ]
  )

  let encoded = try JSONEncoder().encode(parsed[1])
  let decoded = try JSONDecoder().decode(ExtensionStatus.self, from: encoded)
  #expect(decoded == parsed[1])
}

@Test func diagnosticsEngineFlagsDisabledThirdPartyExtensionsOnly() {
  let extensions = [
    ExtensionStatus(id: "com.apple.CloudDocs.iCloudDriveFileProvider", isEnabled: false),
    ExtensionStatus(id: "com.google.drivefs.fpext", isEnabled: true),
    ExtensionStatus(id: "com.microsoft.OneDrive.FileProvider", isEnabled: false),
  ]

  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: [],
    snapshotCheck: nil,
    dumpSummary: nil,
    driveState: nil,
    extensions: extensions
  )

  #expect(report.overallSeverity == .warning)
  #expect(report.findings.count == 1)
  let finding = report.findings[0]
  #expect(finding.code == .disabledExtension)
  #expect(finding.severity == .warning)
  #expect(finding.domainID == "com.microsoft.OneDrive.FileProvider")
  #expect(finding.detail.contains("Login Items & Extensions"))
  #expect(finding.detail.contains("File Providers"))
}

// MARK: - Feature 4: Local Disk vs. Cloud-Only Breakdown

@Test func diskVsCloudAggregationTracksAllocatedAndCloudOnlyBytes() {
  let materialized = FileSyncMetadata(
    relativePath: "Docs/local.pdf",
    isDirectory: false,
    fileSize: 2_000,
    isUploaded: true,
    isUploading: false,
    isExcludedFromSync: false
  )
  let dataless = FileSyncMetadata(
    relativePath: "Docs/cloud.mov",
    isDirectory: false,
    fileSize: 10_000,
    allocatedBytes: 0,
    isUploaded: true,
    isUploading: false,
    isExcludedFromSync: false
  )
  let partial = FileSyncMetadata(
    relativePath: "Media/video.mp4",
    isDirectory: false,
    fileSize: 5_000,
    allocatedBytes: 1_000,
    isUploaded: true,
    isUploading: false,
    isExcludedFromSync: false
  )

  let report = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/CloudStorage/Drive",
    entries: [materialized, dataless, partial]
  )

  #expect(materialized.allocatedBytes == 2_000)
  #expect(dataless.allocatedBytes == 0)
  #expect(report.totalBytes == 17_000)
  #expect(report.allocatedBytes == 3_000)
  #expect(report.cloudOnlyBytes == 14_000)
  #expect(report.subfolders[0].allocatedBytes == 2_000)
  #expect(report.subfolders[0].cloudOnlyBytes == 10_000)
  #expect(report.subfolders[1].allocatedBytes == 1_000)
  #expect(report.subfolders[1].cloudOnlyBytes == 4_000)
}

@Test func diskVsCloudClampsAndRendersInCLIFormatter() {
  let roundedSubfolder = SubfolderSummary(
    name: "Tiny",
    uploadedCount: 1,
    uploadingCount: 0,
    untrackedCount: 0,
    excludedCount: 0,
    errorCount: 0,
    totalBytes: 100,
    untrackedBytes: 0,
    allocatedBytes: 4_096
  )
  #expect(roundedSubfolder.cloudOnlyBytes == 0)

  let report = FolderSyncReport(
    rootPath: "/Volumes/Test/CloudStorage/Drive",
    totalFiles: 1,
    uploadedCount: 1,
    uploadingCount: 0,
    untrackedCount: 0,
    excludedCount: 0,
    errorCount: 0,
    totalBytes: 10_000,
    untrackedBytes: 0,
    allocatedBytes: 2_000,
    subfolders: [roundedSubfolder],
    sampleUntrackedPaths: [],
    sampleErrorPaths: []
  )
  #expect(report.cloudOnlyBytes == 8_000)
  let rendered = CLIFormatter.renderFolderStatus(report, json: false)
  #expect(rendered.contains("on disk"))
  #expect(rendered.contains("cloud-only"))
}

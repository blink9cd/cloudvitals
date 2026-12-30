import CloudVitalsCore
import Foundation
import Testing

@Test func parseUnifiedLogErrorsPreservesDuplicatesWhileCappingUniqueGroups() {
  let prefix = "2026-12-27 04:10:"
  let suffix =
    ".000 E  fileproviderd[101:1] [com.apple.FileProvider:default] [ERROR] Repeated noise"
  var lines = [
    "Timestamp Ty Process[PID:TID]",
    "2026-12-27 04:09:00.000 E  fileproviderd[101:0] [com.apple.FileProvider:default] [ERROR] Old dropped",
  ]
  for sec in 0..<25 {
    lines.append("\(prefix)\(String(format: "%02d", sec))\(suffix)")
  }
  lines.append(
    "2026-12-27 04:11:01.000 E  fileproviderd[101:2] [com.apple.FileProvider:default] [ERROR] New 1"
  )
  lines.append(
    "2026-12-27 04:11:02.000 E  fileproviderd[101:3] [com.apple.FileProvider:default] [ERROR] New 2"
  )

  let parsed = FileProviderParsers.parseUnifiedLogErrors(lines.joined(separator: "\n"), limit: 3)
  #expect(parsed.count == 27)
  #expect(!parsed.contains { $0.contains("Old dropped") })
  let grouped = FileProviderLogParser.parseAndGroup(parsed)
  #expect(grouped.count == 3)
  #expect(grouped.first { $0.message.contains("Repeated noise") }?.count == 25)
  #expect(FileProviderParsers.parseUnifiedLogErrors("   \n", limit: 5).isEmpty)
}

@Test func processParserSixColumnUIDAndDiagnosticsScoping() {
  let fpPath = "/System/Library/Frameworks/FileProvider.framework/Support/fileproviderd"
  let table = """
      PID   UID  %CPU %MEM ELAPSED COMM
      101     0   0.1  0.2   10:00 /usr/libexec/fseventsd
      202   501  95.5  1.5   20:00 \(fpPath)
      303   502 180.0  2.0   30:00 \(fpPath)
      404   501   nan  1.0   10:00 /bin/nanproc
      505   501   1.0  inf   10:00 /bin/infproc
      606   nan   1.0   10:00 /bin/fivecolnan
    """
  let snapshots = ProcessParser.parseProcessTable(table)
  #expect(snapshots.count == 3)
  #expect(snapshots.map(\.uid) == [0, 501, 502])

  let orphanRetry = StuckRetryItem(identifier: "orphan", reason: "itemNotFound", nextRetry: "never")
  let report = DiagnosticsEngine.evaluate(
    processes: snapshots,
    domains: [DomainInfo(id: "offline.domain", displayName: "Offline", mountPath: "")],
    snapshotCheck: nil,
    dumpSummary: DumpSummary(stuckRetries: [orphanRetry]),
    driveState: nil,
    targetPath: "/Volumes/Test/CloudStorage/Drive",
    currentUID: 501,
    degradedProbes: ["unified-log: timed out"]
  )
  #expect(report.findings.contains { $0.code == .staleFSEvents })
  #expect(
    report.findings.contains { $0.code == .providerOffline && $0.domainID == "offline.domain" }
  )
  #expect(!report.findings.contains { $0.detail.contains("PID 303") })
  #expect(CLIFormatter.renderDiagnosticReport(report, json: false).contains("Degraded Probes (1):"))

  let retryItem = StuckRetryItem(identifier: "a", reason: "itemNotFound", nextRetry: "never")
  let withinTolerance = DiagnosticsEngine.evaluate(
    processes: [
      ProcessSnapshot(pid: 1, elapsedSeconds: 100, command: "fileproviderd", uid: 501),
      ProcessSnapshot(pid: 2, elapsedSeconds: 98, command: "fseventsd", uid: 0),
    ],
    domains: [],
    snapshotCheck: nil,
    dumpSummary: DumpSummary(stuckRetries: [retryItem]),
    driveState: nil,
    currentUID: 501
  )
  #expect(!withinTolerance.findings.contains { $0.code == .staleFSEvents })
  #expect(withinTolerance.findings.contains { $0.code == .stuckRetry && $0.domainID == nil })
}

@Test func dumpSummaryPerDomainProgressDownloadsAndMultiDomainFindings() {
  let dump = """
    Completed: 10 of 20
    fp->fs: orphan download
    ==== com.google.drivefs.fpext (Google Drive) ====
      mount: /Volumes/Test/CloudStorage/GoogleDrive
      extension: alive (100)
      Completed: 100 of 400
      fs->fp: upload 1
      fp→fs: download 2
      item:g-1 next:'never'
    ==== com.microsoft.OneDrive.FileProvider (OneDrive) ====
      mount: /Volumes/Test/CloudStorage/OneDrive
      extension: alive (200)
      Completed: 50 of 200
      fp->fs: download 3
      item:o-1 error:itemNotFound next:'never'
    """
  let summary = FileProviderParsers.parseDumpSummary(dump)
  #expect(
    summary.domainTransferProgress["com.google.drivefs.fpext"]
      == TransferProgress(completedBytes: 100, totalBytes: 400, activeJobCount: 2)
  )
  #expect(
    summary.transferProgress
      == TransferProgress(completedBytes: 160, totalBytes: 620, activeJobCount: 4)
  )

  let report = DiagnosticsEngine.evaluate(
    processes: [],
    domains: summary.domains,
    snapshotCheck: SnapshotCheckResult(
      diskToFSSnapshotFailedCount: 1,
      diskToFSSnapshotTotalCount: 10,
      onDiskNotInFSSnapshotPaths: ["a.txt"],
      succeeded: false
    ),
    dumpSummary: summary,
    driveState: nil,
    targetPath: "/Volumes/Test/CloudStorage/OneDrive/Docs"
  )
  #expect(
    report.findings.first { $0.code == .snapshotDrift }?.domainID
      == "com.microsoft.OneDrive.FileProvider"
  )
  let retries = report.findings.filter { $0.code == .stuckRetry }
  let retryDomains = Set(retries.compactMap(\.domainID))
  #expect(retryDomains == Set(["com.google.drivefs.fpext", "com.microsoft.OneDrive.FileProvider"]))
}

@Test func logParsersAndDomainMergerEdgeCases() {
  let dropboxLine =
    "2026-12-27 01:02:03.456 E  Google Drive[100:200] [com.getdropbox.dropbox:sync] "
    + "[WARNING] Rate limited"
  let logLines = [
    dropboxLine,
    "2026-12-27 01:02:04.456 F  fileproviderd[100:201] [FAULT] Crash recovery",
    "2026-12-27 01:02:05.456 E  [100:202] missing process",
    "2026-12-27 01:02:06.456 E  proc[100:203]",
    "2026-12-27 01:02:07.456 E  proc[100:204 unclosed",
  ]
  let grouped = FileProviderLogParser.parseAndGroup(logLines)
  #expect(grouped[0].process == "Google Drive")
  #expect(grouped[0].domainLabel == "Dropbox")
  #expect(grouped[0].message == "[WARNING] Rate limited")
  #expect(grouped[0].id.contains("\u{0}"))
  #expect(grouped[1].message == "[FAULT] Crash recovery")
  #expect(grouped[2].process == "log")
  #expect(grouped[3].process == "log")
  #expect(grouped[4].process == "log")

  let errorsOnly = "2026-12-27T10:00:00.000ZE [1] Disk full\n"
  #expect(GoogleDriveLogParser.parseSyncEngineState(errorsOnly)?.recentErrors.count == 1)

  let withZMetric = """
    2026-12-27T10:00:00.000ZI [1] Sync engine activity state:
      a: 1
      zone_id: US-EAST-Z1
      operation_queue_size: 3
      all_downloads: 1
      change_ids_up_to_date: false
      largest_local_change_id: 55
      fetching_changes: true
    2026-12-27T10:00:01.000ZI [1] Done
    """
  let parsedWithZ = GoogleDriveLogParser.parseSyncEngineState(withZMetric)
  #expect(parsedWithZ?.operationQueueSize == 3)
  #expect(parsedWithZ?.hasActivityState == true)

  let ambiguousDomains = [
    DomainInfo(id: "g1", displayName: "Google Drive", mountPath: "<FPFS>/a", extensionPID: 10),
    DomainInfo(id: "g2", displayName: "Google Drive", mountPath: "<FPFS>/b", extensionPID: 20),
  ]
  let ambiguousMounts = [
    "/Volumes/Test/CloudStorage/GoogleDrive-personal",
    "/Volumes/Test/CloudStorage/GoogleDrive-work",
  ]
  let merged = DomainMerger.merge(dumpDomains: ambiguousDomains, mountPaths: ambiguousMounts)
  #expect(merged.first { $0.id == "g1" }?.mountPath == "<FPFS>/a")
  #expect(merged.first { $0.id == "g2" }?.mountPath == "<FPFS>/b")
}

@Test func driveEngineStateFallbackFormatsWithoutFabricatedCounters() {
  let errorsOnly = "2026-12-27T10:00:00.000ZE [1] Disk full\n"
  let fallbackDrive = GoogleDriveLogParser.parseSyncEngineState(errorsOnly)
  #expect(fallbackDrive?.hasActivityState == false)
  #expect(fallbackDrive?.recentErrors.count == 1)

  let report = DiagnosticReport(
    overallSeverity: .warning,
    domains: [],
    findings: [],
    driveState: fallbackDrive
  )
  let rendered = CLIFormatter.renderDiagnosticReport(report, json: false)
  #expect(rendered.contains("Google Drive Engine: activity state unavailable"))
  #expect(!rendered.contains("upToDate=true"))
  #expect(rendered.contains("Recent Drive Errors:"))
}

@Test func filenameLintDeduplicationAndUTF16Limit() {
  let children = (0..<20).map { idx in
    FileSyncMetadata(
      relativePath: "bad:folder/file-\(idx).txt",
      isDirectory: false,
      fileSize: 10,
      isUploaded: false,
      isUploading: false,
      isExcludedFromSync: false
    )
  }
  let deduped = FilenameLint.scan(entries: children)
  #expect(deduped.count == 1)
  #expect(deduped[0].relativePath == "bad:folder")

  let emojiName = String(repeating: "\u{1F600}", count: 201)
  let emojiEntry = FileSyncMetadata(
    relativePath: emojiName,
    isDirectory: false,
    fileSize: 10,
    isUploaded: false,
    isUploading: false,
    isExcludedFromSync: false
  )
  let lengthBlockers = FilenameLint.scan(entries: [emojiEntry])
  #expect(lengthBlockers.count == 1)
  #expect(lengthBlockers[0].detail.contains("UTF-16"))
  #expect(lengthBlockers[0].detail.contains("UTF-8"))
}

@Test func cliRouterUnsupportedOptionsAndFormatterEdgeCases() {

  #expect(
    CLIRouter.parse(arguments: ["status", "--path", "/tmp/a", "--interval", "-5"])
      == .failure(.invalidValue(option: "--interval", value: "-5"))
  )
  #expect(
    CLIRouter.parse(arguments: [
      "fix", "--action", "evict-uploaded", "--path", "/tmp/a", "--keep-staging",
    ])
      == .failure(.unsupportedOption(option: "--keep-staging", forAction: "evict-uploaded"))
  )
  #expect(
    CLIRouter.parse(arguments: [
      "fix", "--action", "bounce-fileprovider", "--provider", "google-drive",
    ])
      == .failure(.unsupportedOption(option: "--provider", forAction: "bounce-fileprovider"))
  )
  #expect(
    CLIRouter.parse(arguments: [
      "fix", "--action", "restart-provider", "--provider", "google-drive", "--path", "/tmp/a",
    ])
      == .failure(.unsupportedOption(option: "--path", forAction: "restart-provider"))
  )
  #expect(
    CLIParseError.unsupportedOption(option: "--keep-staging", forAction: "evict-uploaded")
      .message.contains("--keep-staging")
  )

  #expect(CLIFormatter.encodeCompactJSON(["a": 1]) == "{\"a\":1}")
  #expect(CLIFormatter.encodeCompactJSON(Double.nan) == "{}")
  #expect(CLIFormatter.encodeErrorJSON("bad input").contains("\"error\""))
}

@Test func dumpParserAccumulatesRepeatedDomainsAndSaturatesOverflow() {
  let dump = """
    ==== com.google.drivefs.fpext (Google Drive) ====
      mount: /Volumes/Test/CloudStorage/GoogleDrive
      extension: alive (100)
      Completed: 9223372036854775800 of 9223372036854775807
      fs->fp: upload 1
    ==== com.google.drivefs.fpext (Google Drive) ====
      mount: /Volumes/Test/CloudStorage/GoogleDrive
      extension: alive (100)
      Completed: 100 of 100
      fp->fs: download 2
    """
  let summary = FileProviderParsers.parseDumpSummary(dump)
  #expect(
    summary.domainTransferProgress["com.google.drivefs.fpext"]
      == TransferProgress(completedBytes: Int64.max, totalBytes: Int64.max, activeJobCount: 2)
  )
  #expect(
    summary.transferProgress
      == TransferProgress(completedBytes: Int64.max, totalBytes: Int64.max, activeJobCount: 2)
  )
}

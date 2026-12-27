import Foundation

/// Pure diagnostic rules engine evaluating FileProvider, FSEvents, and provider health.
public enum DiagnosticsEngine {
  private static let highCPUWarningThreshold = 80.0
  private static let highCPUErrorThreshold = 150.0
  private static let fsEventsToleranceSeconds = 2

  /// Evaluates collected snapshots and returns a severity-sorted `DiagnosticReport`.
  public static func evaluate(
    processes: [ProcessSnapshot],
    domains: [DomainInfo],
    snapshotCheck: SnapshotCheckResult?,
    dumpSummary: DumpSummary?,
    driveState: DriveEngineState?,
    targetPath: String? = nil,
    extensions: [ExtensionStatus] = [],
    recentFileProviderErrors: [String] = [],
    currentUID: UInt32? = nil,
    degradedProbes: [String] = [],
    extraFindings: [DiagnosticFinding] = []
  ) -> DiagnosticReport {
    var findings: [DiagnosticFinding] = extraFindings
    let primaryDomainID = domains.first?.id

    if let staleFinding = staleFSEventsFinding(from: processes, currentUID: currentUID) {
      findings.append(staleFinding)
    }

    findings.append(contentsOf: highCPUFindings(from: processes, currentUID: currentUID))
    findings.append(contentsOf: disabledExtensionFindings(from: extensions))
    findings.append(contentsOf: offlineProviderFindings(from: domains))

    let driftDomainID = matchingDomainID(forPath: targetPath, in: domains) ?? primaryDomainID
    if let driftFinding = snapshotDriftFinding(
      snapshotCheck: snapshotCheck,
      domainID: driftDomainID,
      targetPath: targetPath
    ) {
      findings.append(driftFinding)
    }

    findings.append(
      contentsOf: stuckRetryFindings(dumpSummary: dumpSummary, fallbackDomainID: primaryDomainID)
    )

    if let syncFinding = activeSyncFinding(dumpSummary: dumpSummary, driveState: driveState) {
      findings.append(syncFinding)
    }

    if !findings.contains(where: { $0.severity != .ok }) {
      findings.append(
        DiagnosticFinding(
          id: "healthy",
          code: .healthy,
          severity: .ok,
          title: "All cloud diagnostics healthy",
          detail: "No FSEvents desync, snapshot drift, or stuck retry issues detected."
        )
      )
    }

    let sortedFindings = findings.sorted { $0.severity.rank < $1.severity.rank }
    let overallSeverity = sortedFindings.reduce(Severity.ok) { current, finding in
      finding.severity.rank < current.rank ? finding.severity : current
    }

    return DiagnosticReport(
      overallSeverity: overallSeverity,
      domains: domains,
      findings: sortedFindings,
      transferProgress: dumpSummary?.transferProgress,
      domainTransferProgress: dumpSummary?.domainTransferProgress ?? [:],
      driveState: driveState,
      recentFileProviderErrors: recentFileProviderErrors,
      degradedProbes: degradedProbes
    )
  }

  /// Single-quotes `value` for safe POSIX shell copy-paste (`'` becomes `'\''`).
  public static func posixShellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}

extension DiagnosticsEngine {
  private static func matchesUserUID(_ process: ProcessSnapshot, currentUID: UInt32?) -> Bool {
    guard let currentUID, let processUID = process.uid else { return true }
    return processUID == currentUID
  }

  private static func findProcess(
    named name: String,
    in processes: [ProcessSnapshot],
    requiredUID: UInt32? = nil
  ) -> ProcessSnapshot? {
    processes.first { process in
      guard process.command.split(separator: "/").last == Substring(name) else { return false }
      return matchesUserUID(process, currentUID: requiredUID)
    }
  }

  private static func staleFSEventsFinding(
    from processes: [ProcessSnapshot],
    currentUID: UInt32?
  ) -> DiagnosticFinding? {
    guard
      let fileProvider = findProcess(
        named: "fileproviderd",
        in: processes,
        requiredUID: currentUID
      ),
      let fsEvents = findProcess(named: "fseventsd", in: processes, requiredUID: 0),
      fsEvents.elapsedSeconds + fsEventsToleranceSeconds < fileProvider.elapsedSeconds
    else {
      return nil
    }
    let detail =
      "fseventsd (PID \(fsEvents.pid), uptime \(fsEvents.elapsedSeconds)s) is younger than "
      + "fileproviderd (PID \(fileProvider.pid), uptime \(fileProvider.elapsedSeconds)s), "
      + "which can sever FSEvents delivery until fileproviderd respawns."
    return DiagnosticFinding(
      id: "stale-fsevents",
      code: .staleFSEvents,
      severity: .error,
      title: "Stale FSEvents stream",
      detail: detail,
      recommendedAction: .bounceFileProvider,
      cliCommand: "cloudvitals fix --action bounce-fileprovider --yes"
    )
  }

  private static func matchingDomainID(
    forPath targetPath: String?,
    in domains: [DomainInfo]
  ) -> String? {
    guard let targetPath, !targetPath.isEmpty else { return nil }
    let normalizedTarget = URL(fileURLWithPath: targetPath).standardizedFileURL.path
    return domains.first { domain in
      guard !domain.mountPath.isEmpty else { return false }
      let normalizedMount = URL(fileURLWithPath: domain.mountPath).standardizedFileURL.path
      return normalizedTarget == normalizedMount
        || normalizedTarget.hasPrefix(normalizedMount + "/")
    }?.id
  }

  private static func offlineProviderFindings(from domains: [DomainInfo]) -> [DiagnosticFinding] {
    domains.compactMap { domain in
      guard domain.extensionPID == nil else { return nil }
      return DiagnosticFinding(
        id: "provider-offline-\(domain.id)",
        code: .providerOffline,
        severity: .warning,
        title: "Provider extension offline: \(domain.displayName)",
        detail:
          "No running FileProvider extension process was detected for domain \(domain.displayName) "
          + "(\(domain.id)).",
        domainID: domain.id
      )
    }
  }

  private static func snapshotDriftFinding(
    snapshotCheck: SnapshotCheckResult?,
    domainID: String?,
    targetPath: String?
  ) -> DiagnosticFinding? {
    guard let check = snapshotCheck else { return nil }
    let hasUntrackedPaths =
      !check.onDiskNotInFSSnapshotPaths.isEmpty || !check.untrackedShouldBePaths.isEmpty
    guard hasUntrackedPaths || check.fsToFPSnapshotFailedCount > 0 else {
      return nil
    }
    let severity: Severity = hasUntrackedPaths ? .error : .warning
    let pathArg = targetPath.map(posixShellQuote) ?? "<folder>"
    let detail =
      "Snapshot check failed on \(check.diskToFSSnapshotFailedCount)/\(check.diskToFSSnapshotTotalCount) "
      + "disk<->FSSnapshot items and \(check.fsToFPSnapshotFailedCount)/\(check.fsToFPSnapshotTotalCount) "
      + "FSSnapshot<->FPSnapshot items."
    return DiagnosticFinding(
      id: "snapshot-drift",
      code: .snapshotDrift,
      severity: severity,
      title: "FileProvider snapshot drift detected",
      detail: detail,
      domainID: domainID,
      recommendedAction: .retriggerUntracked,
      cliCommand: "cloudvitals fix --action retrigger-untracked --path \(pathArg) --yes"
    )
  }

  private static func stuckRetryFindings(
    dumpSummary: DumpSummary?,
    fallbackDomainID: String?
  ) -> [DiagnosticFinding] {
    guard let retries = dumpSummary?.stuckRetries, !retries.isEmpty else { return [] }
    var grouped: [(domainID: String?, items: [StuckRetryItem])] = []
    var indexByKey: [String: Int] = [:]
    for item in retries {
      let resolvedDomain = item.domainID ?? fallbackDomainID
      let key = resolvedDomain ?? ""
      if let idx = indexByKey[key] {
        grouped[idx].items.append(item)
      } else {
        indexByKey[key] = grouped.count
        grouped.append((resolvedDomain, [item]))
      }
    }
    return grouped.map { group in
      let preview = group.items.prefix(3)
        .map { "\($0.identifier) (\($0.reason))" }
        .joined(separator: ", ")
      let suffix = group.domainID.map { "-\($0)" } ?? ""
      let findingID = grouped.count == 1 ? "stuck-retry" : "stuck-retry\(suffix)"
      return DiagnosticFinding(
        id: findingID,
        code: .stuckRetry,
        severity: .warning,
        title: "Stuck FileProvider retry entries",
        detail: "\(group.items.count) wedged retry item(s) detected: \(preview).",
        domainID: group.domainID
      )
    }
  }

  private static func activeSyncFinding(
    dumpSummary: DumpSummary?,
    driveState: DriveEngineState?
  ) -> DiagnosticFinding? {
    let activeJobs = dumpSummary?.transferProgress?.activeJobCount ?? 0
    let queuedOperations = driveState?.operationQueueSize ?? 0
    guard activeJobs > 0 || queuedOperations > 0 else { return nil }
    let detail =
      "Active synchronization in progress (\(activeJobs) FileProvider job(s), "
      + "\(queuedOperations) provider queue operation(s))."
    return DiagnosticFinding(
      id: "provider-sync-active",
      code: .providerSyncActive,
      severity: .ok,
      title: "Cloud synchronization is active",
      detail: detail
    )
  }

  private static func highCPUFindings(
    from processes: [ProcessSnapshot],
    currentUID: UInt32?
  ) -> [DiagnosticFinding] {
    var results: [DiagnosticFinding] = []
    for process in processes {
      guard matchesUserUID(process, currentUID: currentUID) else { continue }
      guard process.cpuPercent >= highCPUWarningThreshold else { continue }
      guard let lastComponent = process.command.split(separator: "/").last else { continue }
      let processName = String(lastComponent)
      let isDaemon = processName == "fileproviderd"
      let isExtension = processName.contains("FileProvider")
      guard isDaemon || isExtension else { continue }

      let severity: Severity = process.cpuPercent >= highCPUErrorThreshold ? .error : .warning
      let cpuText = String(format: "%.1f%%", process.cpuPercent)
      let memText = String(format: "%.1f%%", process.memoryPercent)
      let action: RepairAction = isDaemon ? .bounceFileProvider : .restartProvider
      let cliCommand: String
      if isDaemon {
        cliCommand = "cloudvitals fix --action bounce-fileprovider --yes"
      } else {
        let providerID = inferredProviderID(forExtensionProcess: processName)
        cliCommand = "cloudvitals fix --action restart-provider --provider \(providerID) --yes"
      }

      results.append(
        DiagnosticFinding(
          id: "high-cpu-\(processName.lowercased())-\(process.pid)",
          code: .highCPU,
          severity: severity,
          title: "High CPU usage in \(processName) (\(cpuText))",
          detail:
            "\(processName) (PID \(process.pid)) is consuming \(cpuText) CPU and \(memText) memory.",
          recommendedAction: action,
          cliCommand: cliCommand
        )
      )
    }
    return results
  }

  private static func inferredProviderID(forExtensionProcess processName: String) -> String {
    switch processName {
    case "DFSFileProviderExtension": return "google-drive"
    case "OneDriveFileProvider": return "onedrive"
    case "DropboxFileProvider": return "dropbox"
    default: return "<provider>"
    }
  }

  private static func disabledExtensionFindings(
    from extensions: [ExtensionStatus]
  ) -> [DiagnosticFinding] {
    extensions.compactMap { ext in
      guard !ext.isEnabled && !ext.id.hasPrefix("com.apple.") else { return nil }
      return DiagnosticFinding(
        id: "disabled-extension-\(ext.id)",
        code: .disabledExtension,
        severity: .warning,
        title: "Disabled FileProvider extension: \(ext.id)",
        detail:
          "Extension \(ext.id) is disabled. macOS updates can toggle extensions off under "
          + "System Settings -> General -> Login Items & Extensions -> File Providers.",
        domainID: ext.id,
        cliCommand: "pluginkit -e use -i \(posixShellQuote(ext.id))"
      )
    }
  }
}

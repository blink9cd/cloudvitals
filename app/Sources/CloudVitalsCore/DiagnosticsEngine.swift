import Foundation

/// Pure diagnostic rules engine evaluating FileProvider, FSEvents, and provider health.
public enum DiagnosticsEngine {
  static let highCPUWarningThreshold = 80.0
  static let highCPUErrorThreshold = 150.0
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
    extraFindings: [DiagnosticFinding] = [],
    canceledUploads: CanceledUploadsSummary? = nil,
    installedProviders: [InstalledProviderStatus] = []
  ) -> DiagnosticReport {
    var findings: [DiagnosticFinding] = extraFindings
    let primaryDomainID = domains.first?.id

    if let staleFinding = staleFSEventsFinding(from: processes, currentUID: currentUID) {
      findings.append(staleFinding)
    }

    findings.append(
      contentsOf: highCPUFindings(from: processes, domains: domains, currentUID: currentUID)
    )
    findings.append(contentsOf: disabledExtensionFindings(from: extensions))
    findings.append(contentsOf: offlineProviderFindings(from: domains))

    let driftDomain = matchingDomain(forPath: targetPath, in: domains) ?? domains.first
    let driftDomainID = driftDomain?.id
    let isSyncActive = isDomainSyncActive(
      domain: driftDomain,
      dumpSummary: dumpSummary,
      driveState: driveState
    )
    if let driftFinding = snapshotDriftFinding(
      snapshotCheck: snapshotCheck, domainID: driftDomainID,
      targetPath: targetPath, isSyncActive: isSyncActive
    ) {
      findings.append(driftFinding)
    }

    findings.append(
      contentsOf: stuckRetryFindings(dumpSummary: dumpSummary, fallbackDomainID: primaryDomainID)
    )
    if let canceledFinding = canceledUploadsFinding(from: canceledUploads, domains: domains) {
      findings.append(canceledFinding)
    }
    if let syncFinding = activeSyncFinding(dumpSummary: dumpSummary, driveState: driveState) {
      findings.append(syncFinding)
    }
    if !findings.contains(where: { $0.severity != .ok }) {
      findings.append(healthyFallbackFinding())
    }
    let ranked = rankedFindings(findings)
    return DiagnosticReport(
      overallSeverity: ranked.severity,
      domains: domains,
      findings: ranked.findings,
      transferProgress: dumpSummary?.transferProgress,
      domainTransferProgress: dumpSummary?.domainTransferProgress ?? [:],
      driveState: driveState,
      recentFileProviderErrors: recentFileProviderErrors,
      degradedProbes: degradedProbes,
      canceledUploads: canceledUploads,
      installedProviders: installedProviders
    )
  }

  /// Single-quotes `value` for safe POSIX shell copy-paste (`'` becomes `'\''`).
  public static func posixShellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}

extension DiagnosticsEngine {
  private static func rankedFindings(
    _ findings: [DiagnosticFinding]
  ) -> (findings: [DiagnosticFinding], severity: Severity) {
    let sorted = findings.sorted { $0.severity.rank < $1.severity.rank }
    let severity = sorted.reduce(Severity.ok) { current, finding in
      finding.severity.rank < current.rank ? finding.severity : current
    }
    return (sorted, severity)
  }

  private static func healthyFallbackFinding() -> DiagnosticFinding {
    DiagnosticFinding(
      id: "healthy",
      code: .healthy,
      severity: .ok,
      title: "All cloud diagnostics healthy",
      detail: "No FSEvents desync, snapshot drift, or stuck retry issues detected."
    )
  }

  static func matchesUserUID(_ process: ProcessSnapshot, currentUID: UInt32?) -> Bool {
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

  private static func matchingDomain(
    forPath targetPath: String?,
    in domains: [DomainInfo]
  ) -> DomainInfo? {
    guard let targetPath, !targetPath.isEmpty else { return nil }
    let normalizedTarget = URL(fileURLWithPath: targetPath).standardizedFileURL.path
    return domains.first { domain in
      guard !domain.mountPath.isEmpty else { return false }
      let normalizedMount = URL(fileURLWithPath: domain.mountPath).standardizedFileURL.path
      return normalizedTarget == normalizedMount
        || normalizedTarget.hasPrefix(normalizedMount + "/")
    }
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

  private static func isDomainSyncActive(
    domain: DomainInfo?,
    dumpSummary: DumpSummary?,
    driveState: DriveEngineState?
  ) -> Bool {
    // Fall back to aggregate FileProvider progress when no domain matched or per-domain progress
    // is absent, while requiring a matched Google Drive domain for DriveFS's operation queue.
    let fileProviderActive: Bool
    if let domainID = domain?.id,
      let summary = dumpSummary,
      !summary.domainTransferProgress.isEmpty
    {
      fileProviderActive = (summary.domainTransferProgress[domainID]?.activeJobCount ?? 0) > 0
    } else {
      fileProviderActive = (dumpSummary?.transferProgress?.activeJobCount ?? 0) > 0
    }
    let driveActive =
      (driveState?.operationQueueSize ?? 0) > 0
      && isGoogleDriveDomain(domain)
    return fileProviderActive || driveActive
  }

  private static func isGoogleDriveDomain(_ domain: DomainInfo?) -> Bool {
    guard let domain else { return false }
    let combined = [domain.id, domain.displayName, domain.mountPath]
      .joined(separator: " ")
      .lowercased()
    return combined.contains("drivefs") || combined.contains("google")
  }

  private static func snapshotDriftFinding(
    snapshotCheck: SnapshotCheckResult?,
    domainID: String?,
    targetPath: String?,
    isSyncActive: Bool
  ) -> DiagnosticFinding? {
    guard let check = snapshotCheck else { return nil }
    let hasUntrackedPaths =
      !check.onDiskNotInFSSnapshotPaths.isEmpty || !check.untrackedShouldBePaths.isEmpty
    guard hasUntrackedPaths || check.fsToFPSnapshotFailedCount > 0 else {
      return nil
    }
    if hasUntrackedPaths && check.fsToFPSnapshotFailedCount == 0 && isSyncActive {
      let detail =
        "\(check.diskToFSSnapshotFailedCount)/\(check.diskToFSSnapshotTotalCount) "
        + "disk<->FSSnapshot items differ while sync is active; normal during a large copy "
        + "or upload, re-check once transfers finish."
      return DiagnosticFinding(
        id: "snapshot-drift",
        code: .snapshotDrift,
        severity: .warning,
        title: "In-flight snapshot sync",
        detail: detail,
        domainID: domainID
      )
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
      let detail = "\(pluralize(group.items.count, "wedged retry item")) detected: \(preview)."
      return DiagnosticFinding(
        id: findingID,
        code: .stuckRetry,
        severity: .warning,
        title: "Stuck FileProvider retry entries",
        detail: detail,
        domainID: group.domainID,
        recommendedAction: .bounceFileProvider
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
      "Active synchronization in progress (\(pluralize(activeJobs, "FileProvider job")), "
      + "\(pluralize(queuedOperations, "provider queue operation")))."
    return DiagnosticFinding(
      id: "provider-sync-active",
      code: .providerSyncActive,
      severity: .ok,
      title: "Cloud synchronization is active",
      detail: detail
    )
  }
}

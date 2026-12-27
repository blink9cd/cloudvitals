import Foundation

/// Execution, re-validation, and polling helpers for `RepairEngine`.
extension RepairEngine {
  func executeBounce(plan: RepairPlan) -> RepairOutcome {
    var steps: [String] = []
    do {
      guard let original = findDaemon(in: try processes.listProcesses()) else {
        return outcome(.failed, plan, steps, "fileproviderd is not currently running.")
      }
      guard original.pid > 0 else {
        return outcome(
          .failed,
          plan,
          steps,
          "Refused to signal invalid fileproviderd PID \(original.pid)."
        )
      }
      try processes.sendSignal(Self.sigterm, to: original.pid)
      steps.append(StepID.signalFileProvider)
      if let newPID = try pollDaemonRespawn(excluding: original.pid) {
        steps.append(StepID.verifyFileProviderRespawn)
        let msg = "fileproviderd respawned (PID \(original.pid) -> \(newPID))."
        return outcome(.succeeded, plan, steps, msg)
      }
      return outcome(.failed, plan, steps, "Timed out waiting for fileproviderd to respawn.")
    } catch {
      return outcome(.failed, plan, steps, "Failed to bounce fileproviderd: \(error).")
    }
  }

  func executeRetrigger(plan: RepairPlan) -> RepairOutcome {
    guard let rawTarget = plan.request.targetPath, let staging = plan.stagingPath else {
      return outcome(.failed, plan, [], "Plan is missing targetPath or stagingPath.")
    }
    let target = normalizePath(rawTarget)
    let normalizedStaging = normalizePath(staging)
    guard
      isValidRetriggerPlan(
        target: target,
        staging: normalizedStaging,
        affectedPaths: plan.affectedPaths
      )
    else {
      return outcome(
        .failed,
        plan,
        [],
        "Refused to execute retrigger plan with invalid target, staging, or affected paths."
      )
    }
    var steps: [String] = []
    do {
      let samples = try collectSamplePaths(targetPath: target)
      try stageAndClone(
        affectedPaths: plan.affectedPaths,
        stagingPath: normalizedStaging,
        steps: &steps
      )
      guard try pollUploadStarted(samplePaths: samples) else {
        let msg = "Upload verification timed out; staging preserved at \(normalizedStaging)."
        return outcome(.failed, plan, steps, msg, staging: normalizedStaging)
      }
      steps.append(StepID.verifyUpload)
      if !plan.request.keepStaging {
        try fileSystem.removeItem(at: normalizedStaging)
        steps.append(StepID.cleanupStaging)
        let msg = "Retriggered untracked files, verified upload, and removed staging."
        return outcome(.succeeded, plan, steps, msg)
      }
      let msg = "Retriggered untracked files and verified upload; staging preserved."
      return outcome(.succeeded, plan, steps, msg, staging: normalizedStaging)
    } catch {
      let preserved = fileSystem.fileExists(at: normalizedStaging) ? normalizedStaging : nil
      return outcome(.failed, plan, steps, "Retrigger failed: \(error).", staging: preserved)
    }
  }

  func executeRestart(plan: RepairPlan) -> RepairOutcome {
    guard let providerID = plan.request.providerID, let adapter = adapter(for: providerID) else {
      return outcome(.failed, plan, [], "Unknown or missing provider adapter.")
    }
    var steps: [String] = []
    do {
      let oldPIDs = Set(try matchingProviderProcesses(for: adapter).map(\.pid))
      try quitProvider(adapter: adapter, oldPIDs: oldPIDs)
      steps.append(StepID.quitProvider)

      let openResult = try runner.run(
        executable: "/usr/bin/open",
        arguments: ["-a", adapter.applicationName],
        timeoutSeconds: Self.commandTimeoutSeconds
      )
      guard openResult.exitCode == 0 && !openResult.timedOut else {
        let msg = "Failed to relaunch \(adapter.applicationName): \(openResult.stderr)."
        return outcome(.failed, plan, steps, msg)
      }
      steps.append(StepID.relaunchProvider)

      if let freshPID = try pollProviderRestart(adapter: adapter, excluding: oldPIDs) {
        steps.append(StepID.verifyProviderRestart)
        let msg = "\(adapter.displayName) restarted (PID \(freshPID))."
        return outcome(.succeeded, plan, steps, msg)
      }
      return outcome(.failed, plan, steps, "Timed out waiting for \(adapter.displayName) restart.")
    } catch {
      return outcome(.failed, plan, steps, "Failed to restart \(adapter.displayName): \(error).")
    }
  }

  func isValidRetriggerPlan(
    target: String,
    staging: String,
    affectedPaths: [String]
  ) -> Bool {
    let root = normalizePath(fileSystem.cloudStorageRoot)
    guard target.hasPrefix(root + "/") else { return false }
    let home = normalizePath(fileSystem.homeDirectory)
    let stagingPrefix = "\(home)/\(Self.stagingPrefixName)"
    guard staging.hasPrefix(stagingPrefix),
      URL(fileURLWithPath: staging).deletingLastPathComponent().path == home
    else { return false }
    let targetPrefix = target + "/"
    return affectedPaths.allSatisfy { rawPath in
      let normalized = normalizePath(rawPath)
      guard normalized.hasPrefix(targetPrefix) else { return false }
      let remainder = normalized.dropFirst(targetPrefix.count)
      return !remainder.isEmpty && !remainder.contains("/")
    }
  }

  func collectSamplePaths(targetPath: String) throws -> [String] {
    try fileSystem.scanFolder(at: targetPath)
      .filter(isUntrackedFile)
      .prefix(Self.maxSampleVerificationCount)
      .map { "\(targetPath)/\($0.relativePath)" }
  }

  func stageAndClone(
    affectedPaths: [String],
    stagingPath: String,
    steps: inout [String]
  ) throws {
    try fileSystem.createDirectory(at: stagingPath)
    let pairs = affectedPaths.map { source -> (source: String, staged: String) in
      (source, "\(stagingPath)/\(URL(fileURLWithPath: source).lastPathComponent)")
    }
    for pair in pairs { try fileSystem.moveItem(from: pair.source, to: pair.staged) }
    steps.append(StepID.stageUntracked)
    for pair in pairs { try fileSystem.cloneItem(from: pair.staged, to: pair.source) }
    steps.append(StepID.cloneBack)
  }

  func quitProvider(adapter: any ProviderAdapter, oldPIDs: Set<Int32>) throws {
    let quitResult = try runner.run(
      executable: "/usr/bin/osascript",
      arguments: [
        "-e", "on run argv",
        "-e", "tell application (item 1 of argv) to quit",
        "-e", "end run",
        "--",
        adapter.applicationName,
      ],
      timeoutSeconds: Self.commandTimeoutSeconds
    )
    if quitResult.exitCode != 0 || quitResult.timedOut {
      for pid in oldPIDs.sorted() where pid > 0 {
        try processes.sendSignal(Self.sigterm, to: pid)
      }
    }
  }

  func pollDaemonRespawn(excluding oldPID: Int32) throws -> Int32? {
    for _ in 0..<pollAttempts {
      clock.sleep(seconds: pollIntervalSeconds)
      if let daemon = findDaemon(in: try processes.listProcesses()), daemon.pid != oldPID {
        return daemon.pid
      }
    }
    return nil
  }

  func pollProviderRestart(
    adapter: any ProviderAdapter,
    excluding oldPIDs: Set<Int32>
  ) throws -> Int32? {
    for _ in 0..<pollAttempts {
      clock.sleep(seconds: pollIntervalSeconds)
      if let fresh = try matchingProviderProcesses(for: adapter)
        .first(where: { !oldPIDs.contains($0.pid) })
      {
        return fresh.pid
      }
    }
    return nil
  }

  func pollUploadStarted(samplePaths: [String]) throws -> Bool {
    for _ in 0..<pollAttempts {
      clock.sleep(seconds: pollIntervalSeconds)
      let allActive = try samplePaths.allSatisfy { path in
        let meta = try fileSystem.itemMetadata(at: path)
        return meta.isUploading || meta.isUploaded
      }
      if allActive { return true }
    }
    return false
  }

  func findDaemon(in snapshots: [ProcessSnapshot]) -> ProcessSnapshot? {
    snapshots.first { matchesProcess($0, named: Self.fileProviderDaemon) }
  }

  func matchingProviderProcesses(for adapter: any ProviderAdapter) throws -> [ProcessSnapshot] {
    try processes.listProcesses().filter { snapshot in
      matchesProcess(snapshot, named: adapter.extensionProcessName)
        || matchesProcess(snapshot, named: adapter.applicationName)
    }
  }

  func adapter(for providerID: String) -> (any ProviderAdapter)? {
    adapters.first { $0.providerID == providerID }
  }

  func matchesProcess(_ snapshot: ProcessSnapshot, named name: String) -> Bool {
    URL(fileURLWithPath: snapshot.command).lastPathComponent == name
  }

  func isUntrackedFile(_ entry: FileSyncMetadata) -> Bool {
    !entry.isDirectory && !entry.isUploaded && !entry.isUploading && !entry.isExcludedFromSync
  }

  func topLevelComponent(of relativePath: String) -> String? {
    let component = String(relativePath.prefix { $0 != "/" })
    guard !component.isEmpty, component != ".", component != ".." else {
      return nil
    }
    return component
  }

  func normalizePath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
  }

  func step(_ identifier: String, _ summary: String, _ detail: String) -> RepairStep {
    RepairStep(id: identifier, summary: summary, detail: detail)
  }

  func outcome(
    _ status: RepairStatus,
    _ plan: RepairPlan,
    _ steps: [String],
    _ message: String,
    staging: String? = nil
  ) -> RepairOutcome {
    RepairOutcome(
      status: status,
      plan: plan,
      executedSteps: steps,
      verificationMessage: message,
      preservedStagingPath: staging
    )
  }
}

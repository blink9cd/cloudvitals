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
    let stagingParent = URL(fileURLWithPath: normalizedStaging).deletingLastPathComponent().path
    guard fileSystem.sameVolume(pathA: target, pathB: stagingParent) else {
      let msg = RepairError.differentVolumes(target: target, stagingParent: stagingParent)
        .localizedDescription
      return outcome(.failed, plan, [], msg)
    }
    return runRetriggerWorkflow(plan: plan, target: target, staging: normalizedStaging)
  }

  private func runRetriggerWorkflow(
    plan: RepairPlan,
    target: String,
    staging: String
  ) -> RepairOutcome {
    var steps: [String] = []
    let samples = Array(plan.affectedPaths.prefix(Self.maxSampleVerificationCount))
    do {
      try stageAndClone(
        targetPath: target,
        affectedPaths: plan.affectedPaths,
        stagingPath: staging,
        steps: &steps
      )
      guard try pollUploadStarted(samplePaths: samples) else {
        let msg = "Upload verification timed out; staging preserved at \(staging)."
        return outcome(.failed, plan, steps, msg, staging: staging)
      }
      steps.append(StepID.verifyUpload)
      if !plan.request.keepStaging {
        try fileSystem.removeItem(at: staging)
        steps.append(StepID.cleanupStaging)
        return outcome(
          .succeeded,
          plan,
          steps,
          "Retriggered untracked files, verified upload, and removed staging."
        )
      }
      let msg = "Retriggered untracked files and verified upload; staging preserved."
      return outcome(.succeeded, plan, steps, msg, staging: staging)
    } catch let rollbackError as StageRollbackError where rollbackError.strandedPaths.isEmpty {
      try? fileSystem.removeItem(at: staging)
      return outcome(
        .failed,
        plan,
        steps,
        "Retrigger failed: \(rollbackError.localizedDescription).",
        staging: nil
      )
    } catch {
      let preserved = fileSystem.fileExists(at: staging) ? staging : nil
      return outcome(
        .failed,
        plan,
        steps,
        "Retrigger failed: \(error.localizedDescription).",
        staging: preserved
      )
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

  func executeEvict(plan: RepairPlan) -> RepairOutcome {
    guard let rawTarget = plan.request.targetPath else {
      return outcome(.failed, plan, [], "Plan is missing targetPath.")
    }
    let target = normalizePath(rawTarget)
    let root = normalizePath(fileSystem.cloudStorageRoot)
    let targetPrefix = target + "/"
    let pathsValid =
      target.hasPrefix(root + "/")
      && !plan.affectedPaths.isEmpty
      && plan.affectedPaths.allSatisfy { normalizePath($0).hasPrefix(targetPrefix) }
    guard pathsValid else {
      return outcome(
        .failed,
        plan,
        [],
        "Refused to execute evict plan with invalid target or affected paths."
      )
    }
    return runEvictBatch(plan: plan)
  }

  private func runEvictBatch(plan: RepairPlan) -> RepairOutcome {
    var steps: [String] = []
    var evictedCount = 0
    var unverifiedCount = 0
    var requestedBytes: Int64 = 0
    var freedBytes: Int64 = 0
    do {
      for path in plan.affectedPaths {
        let meta = try fileSystem.itemMetadata(at: path)
        guard meta.isSafeToEvict else {
          let partial = evictedCount > 0 ? " (evicted \(evictedCount) earlier file(s))" : ""
          return outcome(
            .failed,
            plan,
            steps,
            "Refused to evict '\(path)' because it is not safely uploaded and idle\(partial)."
          )
        }
        let beforeAllocated = max(0, meta.allocatedBytes)
        try fileSystem.evictItem(at: path)
        evictedCount += 1
        requestedBytes += beforeAllocated
        if let postMeta = try? fileSystem.itemMetadata(at: path) {
          let afterAllocated = max(0, postMeta.allocatedBytes)
          freedBytes += max(0, beforeAllocated - afterAllocated)
        } else {
          unverifiedCount += 1
        }
      }
      steps.append(StepID.evictUploaded)
      return outcome(
        .succeeded,
        plan,
        steps,
        evictSuccessMessage(
          count: evictedCount,
          requestedBytes: requestedBytes,
          freedBytes: freedBytes,
          unverifiedCount: unverifiedCount
        )
      )
    } catch {
      let partial = evictedCount > 0 ? " after evicting \(evictedCount) file(s)" : ""
      return outcome(.failed, plan, steps, "Evict failed\(partial): \(error.localizedDescription).")
    }
  }

  private func evictSuccessMessage(
    count: Int,
    requestedBytes: Int64,
    freedBytes: Int64,
    unverifiedCount: Int
  ) -> String {
    let freedText = CLIFormatter.formatBytes(freedBytes)
    let requestedText = CLIFormatter.formatBytes(requestedBytes)
    let spaceSummary =
      freedBytes == requestedBytes && unverifiedCount == 0
      ? "reclaiming \(freedText) of local disk space."
      : "requested \(requestedText), verified \(freedText) reclaimed on disk."
    let unverifiedNote =
      unverifiedCount > 0
      ? " (\(unverifiedCount) file(s) could not be re-verified after eviction)"
      : ""
    return "Evicted \(count) uploaded file(s), \(spaceSummary)\(unverifiedNote)"
  }

  func isValidRetriggerPlan(
    target: String,
    staging: String,
    affectedPaths: [String]
  ) -> Bool {
    guard !affectedPaths.isEmpty else { return false }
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
      return !remainder.isEmpty
    }
  }

  func stageAndClone(
    targetPath: String,
    affectedPaths: [String],
    stagingPath: String,
    steps: inout [String]
  ) throws {
    try fileSystem.createDirectory(at: stagingPath)
    let targetPrefix = targetPath + "/"
    let pairs = affectedPaths.map { source -> (source: String, staged: String) in
      let normalized = normalizePath(source)
      let relative = String(normalized.dropFirst(targetPrefix.count))
      return (normalized, "\(stagingPath)/\(relative)")
    }

    var movedPairs: [(source: String, staged: String)] = []
    for pair in pairs {
      do {
        let stagedParent = URL(fileURLWithPath: pair.staged).deletingLastPathComponent().path
        if stagedParent != stagingPath && !fileSystem.fileExists(at: stagedParent) {
          try fileSystem.createDirectory(at: stagedParent)
        }
        try fileSystem.moveItem(from: pair.source, to: pair.staged)
        movedPairs.append(pair)
      } catch {
        let stranded = rollbackMovedItems(movedPairs)
        throw StageRollbackError(stage: "staging move", underlying: error, strandedPaths: stranded)
      }
    }
    steps.append(StepID.stageUntracked)

    var clonedSources: Set<String> = []
    for pair in pairs {
      do {
        try fileSystem.cloneItem(from: pair.staged, to: pair.source)
        clonedSources.insert(pair.source)
      } catch {
        let uncloned = movedPairs.filter { !clonedSources.contains($0.source) }
        let stranded = rollbackMovedItems(uncloned)
        throw StageRollbackError(stage: "APFS clone", underlying: error, strandedPaths: stranded)
      }
    }
    steps.append(StepID.cloneBack)
  }

  private func rollbackMovedItems(_ pairs: [(source: String, staged: String)]) -> [String] {
    var stranded: [String] = []
    for pair in pairs.reversed() {
      do {
        try fileSystem.moveItem(from: pair.staged, to: pair.source)
      } catch {
        stranded.append(pair.staged)
      }
    }
    return stranded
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
    let pidsToSignal: Set<Int32>
    if quitResult.exitCode == 0 && !quitResult.timedOut {
      pidsToSignal = try pollProviderExit(adapter: adapter, oldPIDs: oldPIDs)
    } else {
      pidsToSignal = oldPIDs
    }
    let positivePIDs = pidsToSignal.filter { $0 > 0 }
    guard !positivePIDs.isEmpty else { return }
    for pid in positivePIDs.sorted() {
      try processes.sendSignal(Self.sigterm, to: pid)
    }
    _ = try pollProviderExit(adapter: adapter, oldPIDs: positivePIDs)
  }

  func pollProviderExit(
    adapter: any ProviderAdapter,
    oldPIDs: Set<Int32>
  ) throws -> Set<Int32> {
    guard !oldPIDs.isEmpty else { return [] }
    var remaining = oldPIDs
    for _ in 0..<pollAttempts {
      clock.sleep(seconds: pollIntervalSeconds)
      let alive = Set(try matchingProviderProcesses(for: adapter).map(\.pid))
      remaining = oldPIDs.intersection(alive)
      if remaining.isEmpty {
        return []
      }
    }
    return remaining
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
}

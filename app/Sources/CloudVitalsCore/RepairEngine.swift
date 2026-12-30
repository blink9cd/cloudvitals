import Foundation

/// Validation errors thrown when constructing a `RepairPlan`.
public enum RepairError: Error, LocalizedError, Sendable, Equatable {
  /// `retriggerUntracked` was requested without a non-empty `targetPath`.
  case missingTargetPath
  /// `targetPath` does not reside inside `~/Library/CloudStorage`.
  case pathOutsideCloudStorage(String)
  /// Target folder and staging directory parent reside on different APFS volumes.
  case differentVolumes(target: String, stagingParent: String)
  /// No untracked files were found under the target directory.
  case nothingUntracked(String)
  /// No verified-uploaded local files with allocated disk space were found to evict.
  case nothingToEvict(String)
  /// Available volume space is below the safety margin required for staging.
  case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
  /// `restartProvider` was requested without a non-empty `providerID`.
  case missingProviderID
  /// No registered `ProviderAdapter` matches the requested `providerID`.
  case unknownProvider(String)
  /// A required daemon or process could not be found in the process table.
  case processNotFound(String)

  /// Actionable human-readable description for CLI and GUI error display.
  public var errorDescription: String? {
    switch self {
    case .missingTargetPath:
      return "Missing required target folder path (--path)."
    case .pathOutsideCloudStorage(let path):
      return
        "Path '\(path)' is outside ~/Library/CloudStorage. "
        + "Select a subfolder inside ~/Library/CloudStorage."
    case .differentVolumes(let target, let stagingParent):
      return
        "Target '\(target)' and staging parent '\(stagingParent)' are on different volumes; "
        + "same-volume APFS cloning is required."
    case .nothingUntracked(let path):
      return "No untracked files were found under '\(path)'."
    case .nothingToEvict(let path):
      return
        "No verified-uploaded local files with allocated disk space were found under '\(path)'."
    case .insufficientDiskSpace(let required, let available):
      return
        "Insufficient disk space: \(CLIFormatter.formatBytes(available)) available, "
        + "\(CLIFormatter.formatBytes(required)) required."
    case .missingProviderID:
      return "Missing required provider identifier (--provider)."
    case .unknownProvider(let providerID):
      return "Unknown provider '\(providerID)'."
    case .processNotFound(let name):
      return "Required process '\(name)' is not currently running."
    }
  }
}

/// Plans and executes safe, post-condition-verified repairs for cloud storage sync issues.
public struct RepairEngine: Sendable {
  enum StepID {
    static let signalFileProvider = "signal-fileproviderd"
    static let verifyFileProviderRespawn = "verify-fileproviderd-respawn"
    static let stageUntracked = "stage-untracked"
    static let cloneBack = "clone-back"
    static let verifyUpload = "verify-upload"
    static let cleanupStaging = "cleanup-staging"
    static let quitProvider = "quit-provider"
    static let relaunchProvider = "relaunch-provider"
    static let verifyProviderRestart = "verify-provider-restart"
    static let evictUploaded = "evict-uploaded"
  }

  static let fileProviderDaemon = "fileproviderd"
  static let sigterm: Int32 = 15
  static let minimumFreeBytes: Int64 = 100 * 1024 * 1024
  static let commandTimeoutSeconds: Double = 15.0
  static let maxSampleVerificationCount = 5
  static let stagingPrefixName = "CloudVitals-Staging-"

  let runner: any ProcessRunning
  let fileSystem: any FileSystemScanning
  let processes: any ProcessInspecting
  let clock: any ClockProviding
  let adapters: [any ProviderAdapter]
  let pollAttempts: Int
  let pollIntervalSeconds: Double

  /// Creates a repair engine backed by injectable host seams.
  public init(
    runner: any ProcessRunning,
    fileSystem: any FileSystemScanning,
    processes: any ProcessInspecting,
    clock: any ClockProviding,
    adapters: [any ProviderAdapter] = [],
    pollAttempts: Int = 5,
    pollIntervalSeconds: Double = 1.0
  ) {
    self.runner = runner
    self.fileSystem = fileSystem
    self.processes = processes
    self.clock = clock
    self.adapters = adapters
    self.pollAttempts = max(1, pollAttempts)
    self.pollIntervalSeconds = pollIntervalSeconds
  }

  /// Validates preconditions and builds a previewable `RepairPlan` without mutating host state.
  public func buildPlan(request: RepairRequest) throws -> RepairPlan {
    switch request.action {
    case .bounceFileProvider: return try buildBouncePlan(request: request)
    case .retriggerUntracked: return try buildRetriggerPlan(request: request)
    case .restartProvider: return try buildRestartPlan(request: request)
    case .evictUploaded: return try buildEvictPlan(request: request)
    }
  }

  /// Executes a validated `RepairPlan`, or returns `.previewed` without mutating state on dry run.
  public func execute(
    plan: RepairPlan,
    dryRun: Bool,
    onProgress: (@Sendable (RepairProgress) -> Void)? = nil
  ) -> RepairOutcome {
    if dryRun {
      return outcome(.previewed, plan, [], "Dry run preview only; no changes were made.")
    }
    switch plan.request.action {
    case .bounceFileProvider: return executeBounce(plan: plan, onProgress: onProgress)
    case .retriggerUntracked: return executeRetrigger(plan: plan, onProgress: onProgress)
    case .restartProvider: return executeRestart(plan: plan, onProgress: onProgress)
    case .evictUploaded: return executeEvict(plan: plan, onProgress: onProgress)
    }
  }
}

extension RepairEngine {
  func buildBouncePlan(request: RepairRequest) throws -> RepairPlan {
    guard let daemon = findDaemon(in: try processes.listProcesses()) else {
      throw RepairError.processNotFound(Self.fileProviderDaemon)
    }
    let steps = [
      step(
        StepID.signalFileProvider,
        "Signal fileproviderd",
        "Send SIGTERM to fileproviderd (PID \(daemon.pid))."
      ),
      step(
        StepID.verifyFileProviderRespawn,
        "Verify respawn",
        "Poll until launchd respawns fileproviderd with a new PID."
      ),
    ]
    return RepairPlan(request: request, steps: steps)
  }

  func buildRetriggerPlan(request: RepairRequest) throws -> RepairPlan {
    let rawTarget = request.targetPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !rawTarget.isEmpty else { throw RepairError.missingTargetPath }
    let target = normalizePath(rawTarget)
    let root = normalizePath(fileSystem.cloudStorageRoot)
    guard target.hasPrefix(root + "/") else {
      throw RepairError.pathOutsideCloudStorage(rawTarget)
    }
    let untracked = try fileSystem.scanFolder(at: target).filter(isUntrackedFile)
    guard !untracked.isEmpty else { throw RepairError.nothingUntracked(target) }

    let available = try fileSystem.availableCapacityBytes(at: target)
    guard available >= Self.minimumFreeBytes else {
      throw RepairError.insufficientDiskSpace(
        requiredBytes: Self.minimumFreeBytes,
        availableBytes: available
      )
    }
    let home = normalizePath(fileSystem.homeDirectory)
    guard fileSystem.sameVolume(pathA: target, pathB: home) else {
      throw RepairError.differentVolumes(target: target, stagingParent: home)
    }

    let targetPrefix = target + "/"
    var affectedSet: Set<String> = []
    for entry in untracked {
      guard isValidRelativePath(entry.relativePath) else {
        throw RepairError.pathOutsideCloudStorage(entry.relativePath)
      }
      let candidate = normalizePath("\(target)/\(entry.relativePath)")
      guard candidate.hasPrefix(targetPrefix) else {
        throw RepairError.pathOutsideCloudStorage(entry.relativePath)
      }
      affectedSet.insert(candidate)
    }
    let affected = affectedSet.sorted()
    let stamp = Int(clock.now().timeIntervalSince1970)
    let uuid8 = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
      .lowercased()
    let staging = "\(home)/\(Self.stagingPrefixName)\(stamp)-\(uuid8)"
    let steps = retriggerSteps(
      count: affected.count,
      target: target,
      staging: staging,
      keepStaging: request.keepStaging
    )
    return RepairPlan(request: request, steps: steps, affectedPaths: affected, stagingPath: staging)
  }

  func retriggerSteps(
    count: Int,
    target: String,
    staging: String,
    keepStaging: Bool
  ) -> [RepairStep] {
    let cleanup =
      keepStaging
      ? "Preserve \(staging) as requested by keepStaging."
      : "Remove \(staging) once upload verification succeeds."
    let stagedWord = count == 1 ? "file" : "files"
    return [
      step(
        StepID.stageUntracked,
        "Stage untracked files",
        "Move \(pluralize(count, "untracked file")) to \(staging) while preserving relative paths."
      ),
      step(
        StepID.cloneBack,
        "APFS clone back",
        "Copy-on-write clone staged \(stagedWord) back into \(target)."
      ),
      step(
        StepID.verifyUpload,
        "Verify upload activity",
        "Poll cloud sync metadata until sampled untracked files begin uploading."
      ),
      step(StepID.cleanupStaging, "Clean up staging", cleanup),
    ]
  }

  func buildRestartPlan(request: RepairRequest) throws -> RepairPlan {
    let rawProvider = request.providerID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !rawProvider.isEmpty else { throw RepairError.missingProviderID }
    guard let adapter = adapter(for: rawProvider) else {
      throw RepairError.unknownProvider(rawProvider)
    }
    let steps = [
      step(
        StepID.quitProvider,
        "Quit \(adapter.displayName)",
        "Request clean quit via AppleScript, falling back to SIGTERM if needed."
      ),
      step(
        StepID.relaunchProvider,
        "Relaunch \(adapter.displayName)",
        "Open \(adapter.applicationName) using open -a."
      ),
      step(
        StepID.verifyProviderRestart,
        "Verify provider PID",
        "Poll until a fresh PID appears for \(adapter.displayName)."
      ),
    ]
    return RepairPlan(request: request, steps: steps)
  }

  func buildEvictPlan(request: RepairRequest) throws -> RepairPlan {
    let rawTarget = request.targetPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !rawTarget.isEmpty else { throw RepairError.missingTargetPath }
    let target = normalizePath(rawTarget)
    let root = normalizePath(fileSystem.cloudStorageRoot)
    guard target.hasPrefix(root + "/") else {
      throw RepairError.pathOutsideCloudStorage(rawTarget)
    }
    let evictable = try fileSystem.scanFolder(at: target).filter {
      $0.isSafeToEvict && $0.allocatedBytes > 0
    }
    guard !evictable.isEmpty else { throw RepairError.nothingToEvict(target) }
    let targetPrefix = target + "/"
    let affected = try evictable.map { entry -> String in
      guard isValidRelativePath(entry.relativePath) else {
        throw RepairError.pathOutsideCloudStorage(entry.relativePath)
      }
      let candidate = normalizePath("\(target)/\(entry.relativePath)")
      guard candidate.hasPrefix(targetPrefix) else {
        throw RepairError.pathOutsideCloudStorage(entry.relativePath)
      }
      return candidate
    }.sorted()
    let reclaimableBytes = evictable.reduce(Int64(0)) { $0 + $1.allocatedBytes }
    let formattedBytes = CLIFormatter.formatBytes(reclaimableBytes)
    let evictStep = step(
      StepID.evictUploaded,
      "Evict uploaded local copies",
      "Evict \(pluralize(affected.count, "verified-uploaded file")) to reclaim \(formattedBytes) of local SSD space."
    )
    return RepairPlan(request: request, steps: [evictStep], affectedPaths: affected)
  }

  func matchesProcess(_ snapshot: ProcessSnapshot, named name: String) -> Bool {
    URL(fileURLWithPath: snapshot.command).lastPathComponent == name
  }

  func findDaemon(in snapshots: [ProcessSnapshot]) -> ProcessSnapshot? {
    let userUID = processes.currentUID
    return snapshots.first { snapshot in
      matchesProcess(snapshot, named: Self.fileProviderDaemon)
        && (snapshot.uid == nil || snapshot.uid == userUID)
    }
  }

  func matchingProviderProcesses(for adapter: any ProviderAdapter) throws -> [ProcessSnapshot] {
    let userUID = processes.currentUID
    return try processes.listProcesses().filter { snapshot in
      guard snapshot.uid == nil || snapshot.uid == userUID else { return false }
      return matchesProcess(snapshot, named: adapter.extensionProcessName)
        || matchesProcess(snapshot, named: adapter.applicationName)
    }
  }

  func adapter(for providerID: String) -> (any ProviderAdapter)? {
    adapters.first { $0.providerID == providerID }
  }

  func isUntrackedFile(_ entry: FileSyncMetadata) -> Bool {
    !entry.isDirectory && !entry.isUploaded && !entry.isUploading && !entry.isExcludedFromSync
  }

  func isValidRelativePath(_ relativePath: String) -> Bool {
    guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return false }
    return relativePath.split(separator: "/").allSatisfy { $0 != "." && $0 != ".." }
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

struct StageRollbackError: Error, LocalizedError {
  let stage: String
  let underlying: Error
  let strandedPaths: [String]

  var errorDescription: String? {
    if strandedPaths.isEmpty {
      return "\(stage) failed (\(underlying.localizedDescription)); moved items were rolled back"
    }
    let joined = strandedPaths.joined(separator: ", ")
    return
      "\(stage) failed (\(underlying.localizedDescription)); "
      + "rollback incomplete, files remaining in staging: \(joined)"
  }
}

import Foundation

/// Validation errors thrown when constructing a `RepairPlan`.
public enum RepairError: Error, Sendable, Equatable {
  /// `retriggerUntracked` was requested without a non-empty `targetPath`.
  case missingTargetPath
  /// `targetPath` does not reside inside `~/Library/CloudStorage`.
  case pathOutsideCloudStorage(String)
  /// No untracked files were found under the target directory.
  case nothingUntracked(String)
  /// Available volume space is below the safety margin required for staging.
  case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
  /// `restartProvider` was requested without a non-empty `providerID`.
  case missingProviderID
  /// No registered `ProviderAdapter` matches the requested `providerID`.
  case unknownProvider(String)
  /// A required daemon or process could not be found in the process table.
  case processNotFound(String)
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
    }
  }

  /// Executes a validated `RepairPlan`, or returns `.previewed` without mutating state on dry run.
  public func execute(plan: RepairPlan, dryRun: Bool) -> RepairOutcome {
    if dryRun {
      return outcome(.previewed, plan, [], "Dry run preview only; no changes were made.")
    }
    switch plan.request.action {
    case .bounceFileProvider: return executeBounce(plan: plan)
    case .retriggerUntracked: return executeRetrigger(plan: plan)
    case .restartProvider: return executeRestart(plan: plan)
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
    var topLevelSet: Set<String> = []
    for entry in untracked {
      guard let component = topLevelComponent(of: entry.relativePath) else {
        throw RepairError.pathOutsideCloudStorage(entry.relativePath)
      }
      topLevelSet.insert(component)
    }
    let topLevel = topLevelSet.sorted()
    let affected = topLevel.map { "\(target)/\($0)" }
    let stamp = Int(clock.now().timeIntervalSince1970)
    let uuid8 = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
      .lowercased()
    let staging =
      "\(normalizePath(fileSystem.homeDirectory))/\(Self.stagingPrefixName)\(stamp)-\(uuid8)"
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
    return [
      step(
        StepID.stageUntracked,
        "Stage untracked entries",
        "Move \(count) untracked top-level entry(s) to \(staging)."
      ),
      step(
        StepID.cloneBack,
        "APFS clone back",
        "Copy-on-write clone staged entries back into \(target)."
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
}

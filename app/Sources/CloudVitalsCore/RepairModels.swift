import Foundation

/// Supported safe repair actions that `RepairEngine` can plan and execute.
public enum RepairAction: String, Sendable, Equatable, Codable, CaseIterable {
  /// Gracefully terminate `fileproviderd` so `launchd` respawns it with a fresh FSEvents stream.
  case bounceFileProvider = "bounce-fileprovider"
  /// Stage untracked entries and APFS copy-on-write clone them back to trigger fresh FSEvents.
  case retriggerUntracked = "retrigger-untracked"
  /// Cleanly quit and relaunch a cloud storage provider application.
  case restartProvider = "restart-provider"
  /// Evict local copies of verified-uploaded files to reclaim disk space.
  case evictUploaded = "evict-uploaded"
}

/// Input parameters describing a requested repair operation.
public struct RepairRequest: Sendable, Equatable, Codable {
  /// Which repair action to plan or execute.
  public let action: RepairAction
  /// Target directory path inside `~/Library/CloudStorage` (required for `retriggerUntracked` and `evictUploaded`).
  public let targetPath: String?
  /// Provider identifier (required for `restartProvider`).
  public let providerID: String?
  /// Whether to keep the staging directory even after verification succeeds.
  public let keepStaging: Bool

  /// Creates a repair request.
  public init(
    action: RepairAction,
    targetPath: String? = nil,
    providerID: String? = nil,
    keepStaging: Bool = false
  ) {
    self.action = action
    self.targetPath = targetPath
    self.providerID = providerID
    self.keepStaging = keepStaging
  }
}

/// A single human-readable step in a `RepairPlan`.
public struct RepairStep: Sendable, Equatable, Codable, Identifiable {
  /// Stable step identifier.
  public let id: String
  /// Short title of the step.
  public let summary: String
  /// Detailed description of what the step will perform.
  public let detail: String

  /// Creates a repair step.
  public init(id: String, summary: String, detail: String) {
    self.id = id
    self.summary = summary
    self.detail = detail
  }
}

/// Validated, previewable plan produced by `RepairEngine.buildPlan`.
public struct RepairPlan: Sendable, Equatable, Codable {
  /// Original repair request.
  public let request: RepairRequest
  /// Ordered list of steps to execute.
  public let steps: [RepairStep]
  /// Paths affected by this plan.
  public let affectedPaths: [String]
  /// Staging directory path used by `retriggerUntracked`, if applicable.
  public let stagingPath: String?

  /// Creates a repair plan.
  public init(
    request: RepairRequest,
    steps: [RepairStep],
    affectedPaths: [String] = [],
    stagingPath: String? = nil
  ) {
    self.request = request
    self.steps = steps
    self.affectedPaths = affectedPaths
    self.stagingPath = stagingPath
  }
}

/// Final disposition of a repair run.
public enum RepairStatus: String, Sendable, Equatable, Codable, CaseIterable {
  /// Dry-run preview only; zero host mutations were performed.
  case previewed
  /// Repair steps executed and post-conditions were verified.
  case succeeded
  /// Repair failed or post-conditions were not met.
  case failed
}

/// Live progress update emitted while `RepairEngine.execute` runs.
public struct RepairProgress: Sendable, Equatable {
  /// Number of items completed so far (`0` for indeterminate service steps).
  public let completed: Int
  /// Total number of items to process (`0` for indeterminate service steps).
  public let total: Int
  /// Short human-readable phase description (for example, `"Evicting uploaded files..."`).
  public let phase: String
  /// Current filename or target item being processed, if applicable.
  public let currentItem: String?

  /// Creates a repair progress snapshot.
  public init(completed: Int = 0, total: Int = 0, phase: String, currentItem: String? = nil) {
    self.completed = completed
    self.total = total
    self.phase = phase
    self.currentItem = currentItem
  }
}

/// Outcome returned by `RepairEngine.execute`.
public struct RepairOutcome: Sendable, Equatable, Codable {
  /// Final repair status.
  public let status: RepairStatus
  /// Plan that was previewed or executed.
  public let plan: RepairPlan
  /// Step identifiers that ran during execution.
  public let executedSteps: [String]
  /// Human-readable verification summary or failure reason.
  public let verificationMessage: String
  /// Path to any preserved staging directory left intact on disk.
  public let preservedStagingPath: String?

  /// Creates a repair outcome.
  public init(
    status: RepairStatus,
    plan: RepairPlan,
    executedSteps: [String] = [],
    verificationMessage: String,
    preservedStagingPath: String? = nil
  ) {
    self.status = status
    self.plan = plan
    self.executedSteps = executedSteps
    self.verificationMessage = verificationMessage
    self.preservedStagingPath = preservedStagingPath
  }
}

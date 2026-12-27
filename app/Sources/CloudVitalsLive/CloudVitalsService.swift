import CloudVitalsCore
import Foundation

/// Namespace exposing the CloudVitalsLive package version for downstream executables.
public enum CloudVitalsLiveMarker: Sendable {
  /// Semantic package version string.
  public static let version = "0.3.0"
}

/// High-level service orchestrating CloudVitals diagnostics, folder scans, and safe repairs.
///
/// Designed for shared use by both the `cloudvitals` CLI and `CloudVitalsApp` menu-bar app.
public struct CloudVitalsService: Sendable {
  private static let fileProviderCtlPath = "/usr/bin/fileproviderctl"
  private static let pluginkitPath = "/usr/bin/pluginkit"
  private static let logPath = "/usr/bin/log"
  private static let pluginkitTimeoutSeconds: Double = 5.0
  private static let logTimeoutSeconds: Double = 10.0
  private static let dumpTimeoutSeconds: Double = 30.0
  private static let checkTimeoutSeconds: Double = 30.0

  /// Subprocess runner seam.
  public let runner: any ProcessRunning
  /// Filesystem scanning and staging seam.
  public let fileSystem: any FileSystemScanning
  /// Process table inspection and signaling seam.
  public let processes: any ProcessInspecting
  /// Wall-clock and sleep seam.
  public let clock: any ClockProviding
  /// Registered provider-specific diagnostic adapters.
  public let adapters: [any ProviderAdapter]

  /// Creates a service with live macOS seams by default (all seams remain injectable for testing).
  public init(
    runner: any ProcessRunning = LiveCommandRunner(),
    fileSystem: any FileSystemScanning = LiveFileSystemScanner(),
    processes: any ProcessInspecting = LiveProcessInspector(),
    clock: any ClockProviding = LiveClock(),
    adapters: [any ProviderAdapter] = [GoogleDriveAdapter(), OneDriveAdapter(), DropboxAdapter()]
  ) {
    self.runner = runner
    self.fileSystem = fileSystem
    self.processes = processes
    self.clock = clock
    self.adapters = adapters
  }

  /// Discovers FileProvider domains by combining `fileproviderctl dump -l` with `~/Library/CloudStorage`.
  public func listDomains() throws -> [DomainInfo] {
    let dumpSummary = readDumpSummary()
    let mounts = try fileSystem.listDomainMounts()
    return DomainMerger.merge(dumpDomains: dumpSummary?.domains ?? [], mountPaths: mounts)
  }

  /// Runs read-only FileProvider, FSEvents, snapshot, and provider diagnostics.
  public func runDoctor(
    path: String? = nil,
    providerID: String? = nil
  ) throws -> DiagnosticReport {
    var degradedProbes: [String] = []
    let processList = try processes.listProcesses()
    let allExtensions = listPluginkitExtensions(degradedProbes: &degradedProbes)
    let scopedExtensions = filterExtensions(allExtensions, byProviderID: providerID)
    let isProviderScoped = !(providerID?.isEmpty ?? true)
    let rawDump = readDumpSummary(
      extensions: scopedExtensions,
      allowUnfilteredFallback: !isProviderScoped,
      degradedProbes: &degradedProbes
    )
    let mounts = (try? fileSystem.listDomainMounts()) ?? []
    let allDomains = DomainMerger.merge(
      dumpDomains: rawDump?.domains ?? [],
      mountPaths: mounts
    )
    let filteredDomains = filterDomains(allDomains, byProviderID: providerID)
    let scopedDump = filterDumpSummary(
      rawDump,
      matchingDomains: filteredDomains,
      providerID: providerID
    )

    let extraFindings = unknownProviderFindings(
      providerID: providerID,
      filteredDomains: filteredDomains,
      scopedExtensions: scopedExtensions
    )

    let resolvedTarget = path.map(expandPath)
    let firstMount = filteredDomains.first(where: { !$0.mountPath.isEmpty })?.mountPath
    let checkTarget = resolvedTarget ?? firstMount
    let snapshotCheck = checkTarget.flatMap {
      runSnapshotCheck(at: $0, degradedProbes: &degradedProbes)
    }
    let driveState = readProviderEngineState(providerID: providerID)
    let allLogErrors = readRecentFileProviderErrors(degradedProbes: &degradedProbes)
    let scopedLogErrors = filterLogErrors(allLogErrors, byProviderID: providerID)

    return DiagnosticsEngine.evaluate(
      processes: processList,
      domains: filteredDomains,
      snapshotCheck: snapshotCheck,
      dumpSummary: scopedDump,
      driveState: driveState,
      targetPath: resolvedTarget,
      extensions: scopedExtensions,
      recentFileProviderErrors: scopedLogErrors,
      currentUID: processes.currentUID,
      degradedProbes: degradedProbes,
      extraFindings: extraFindings
    )
  }

  /// Scans `path` without materializing dataless files and aggregates upload progress.
  public func inspectFolder(path: String) throws -> FolderSyncReport {
    let resolvedPath = expandPath(path)
    let entries = try fileSystem.scanFolder(at: resolvedPath)
    let progress = isInsideCloudStorage(resolvedPath) ? readDumpSummary()?.transferProgress : nil
    return FolderStatusAggregator.aggregate(
      rootPath: resolvedPath,
      entries: entries,
      transferProgress: progress
    )
  }

  /// Expands leading `~` and standardizes `rawPath` using the service's configured home directory.
  public func resolvedPath(for rawPath: String) -> String {
    expandPath(rawPath)
  }

  /// Scans `path` for filenames and paths that can block cloud synchronization.
  public func lintFolder(path: String) throws -> [SyncBlocker] {
    let resolvedPath = expandPath(path)
    let entries = try fileSystem.scanFolder(at: resolvedPath)
    return FilenameLint.scan(entries: entries)
  }

  /// Validates preconditions and builds a previewable `RepairPlan` without mutating host state.
  public func planRepair(request: RepairRequest) throws -> RepairPlan {
    let normalizedRequest = RepairRequest(
      action: request.action,
      targetPath: request.targetPath.map(expandPath),
      providerID: request.providerID,
      keepStaging: request.keepStaging
    )
    return try makeRepairEngine().buildPlan(request: normalizedRequest)
  }

  /// Executes a validated `RepairPlan` or returns a `.previewed` outcome when `dryRun` is `true`.
  public func executeRepair(plan: RepairPlan, dryRun: Bool) -> RepairOutcome {
    makeRepairEngine().execute(plan: plan, dryRun: dryRun)
  }
}

extension CloudVitalsService {
  private func makeRepairEngine() -> RepairEngine {
    RepairEngine(
      runner: runner,
      fileSystem: fileSystem,
      processes: processes,
      clock: clock,
      adapters: adapters
    )
  }

  private func readDumpSummary(extensions: [ExtensionStatus]? = nil) -> DumpSummary? {
    var ignoredProbes: [String] = []
    return readDumpSummary(extensions: extensions, degradedProbes: &ignoredProbes)
  }

  private func readDumpSummary(
    extensions: [ExtensionStatus]? = nil,
    allowUnfilteredFallback: Bool = true,
    degradedProbes: inout [String]
  ) -> DumpSummary? {
    let allExtensions = extensions ?? listPluginkitExtensions(degradedProbes: &degradedProbes)
    let providers =
      allExtensions
      .filter { !$0.id.hasPrefix("com.apple.") }
      .map(\.id)
    guard !providers.isEmpty || allowUnfilteredFallback else {
      return nil
    }
    guard let rawOutput = runProviderDumps(for: providers, degradedProbes: &degradedProbes) else {
      return nil
    }

    let parsed = FileProviderParsers.parseDumpSummary(rawOutput)
    let activeDomains = parsed.domains.filter { domain in
      !domain.mountPath.isEmpty || domain.extensionPID != nil || domain.fsEventUUID != nil
    }
    return DumpSummary(
      domains: activeDomains,
      transferProgress: parsed.transferProgress,
      domainTransferProgress: parsed.domainTransferProgress,
      stuckRetries: parsed.stuckRetries
    )
  }

  private func runProviderDumps(
    for providers: [String],
    degradedProbes: inout [String]
  ) -> String? {
    if providers.isEmpty {
      guard
        let result = try? runner.run(
          executable: Self.fileProviderCtlPath,
          arguments: ["dump", "-l"],
          timeoutSeconds: Self.dumpTimeoutSeconds
        )
      else {
        degradedProbes.append("fileproviderctl-dump: failed to launch")
        return nil
      }
      if result.timedOut {
        degradedProbes.append("fileproviderctl-dump: timed out")
        return nil
      }
      return result.stdout.isEmpty ? nil : result.stdout
    }
    let chunks = providers.compactMap { providerID -> String? in
      guard Self.isValidProviderID(providerID) else {
        return nil
      }
      guard
        let result = try? runner.run(
          executable: Self.fileProviderCtlPath,
          arguments: ["dump", "-l", providerID],
          timeoutSeconds: Self.dumpTimeoutSeconds
        )
      else {
        degradedProbes.append("fileproviderctl-dump(\(providerID)): failed to launch")
        return nil
      }
      if result.timedOut {
        degradedProbes.append("fileproviderctl-dump(\(providerID)): timed out")
        return nil
      }
      return result.stdout.isEmpty ? nil : result.stdout
    }
    return chunks.isEmpty ? nil : chunks.joined(separator: "\n")
  }

  private func listPluginkitExtensions(degradedProbes: inout [String]) -> [ExtensionStatus] {
    guard
      let result = try? runner.run(
        executable: Self.pluginkitPath,
        arguments: ["-m", "-p", "com.apple.fileprovider-nonui"],
        timeoutSeconds: Self.pluginkitTimeoutSeconds
      )
    else {
      degradedProbes.append("pluginkit: failed to launch")
      return []
    }
    if result.timedOut {
      degradedProbes.append("pluginkit: timed out")
      return []
    }
    guard result.exitCode == 0 else {
      degradedProbes.append("pluginkit: exit \(result.exitCode)")
      return []
    }
    return FileProviderParsers.parsePluginkitOutput(result.stdout)
  }

  private func readRecentFileProviderErrors(degradedProbes: inout [String]) -> [String] {
    guard
      let result = try? runner.run(
        executable: Self.logPath,
        arguments: [
          "show", "--last", "5m", "--style", "compact", "--predicate",
          "subsystem == \"com.apple.FileProvider\" AND messageType >= error",
        ],
        timeoutSeconds: Self.logTimeoutSeconds
      )
    else {
      degradedProbes.append("unified-log: failed to launch")
      return []
    }
    if result.timedOut {
      degradedProbes.append("unified-log: timed out")
      return []
    }
    guard result.exitCode == 0 else {
      degradedProbes.append("unified-log: exit \(result.exitCode)")
      return []
    }
    guard !result.stdout.isEmpty else {
      return []
    }
    return FileProviderParsers.parseUnifiedLogErrors(result.stdout)
  }

  private func runSnapshotCheck(
    at targetPath: String,
    degradedProbes: inout [String]
  ) -> SnapshotCheckResult? {
    guard !targetPath.isEmpty else {
      return nil
    }
    guard
      let result = try? runner.run(
        executable: Self.fileProviderCtlPath,
        arguments: ["check", "-P", "-v", "-a", targetPath],
        timeoutSeconds: Self.checkTimeoutSeconds
      )
    else {
      degradedProbes.append("fileproviderctl-check: failed to launch")
      return nil
    }
    if result.timedOut {
      degradedProbes.append("fileproviderctl-check: timed out")
      return nil
    }
    guard !result.stdout.isEmpty else {
      return nil
    }
    return FileProviderParsers.parseCheckOutput(result.stdout)
  }

  private func readProviderEngineState(providerID: String?) -> DriveEngineState? {
    let matchingAdapters: [any ProviderAdapter]
    if let providerID, !providerID.isEmpty {
      let needle = providerID.lowercased()
      matchingAdapters = adapters.filter { $0.providerID.lowercased() == needle }
    } else {
      matchingAdapters = adapters
    }
    for adapter in matchingAdapters {
      if let state = try? adapter.readEngineState() {
        return state
      }
    }
    return nil
  }
}

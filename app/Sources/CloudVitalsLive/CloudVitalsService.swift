import CloudVitalsCore
import Foundation

/// Namespace exposing the CloudVitalsLive package version for downstream executables.
public enum CloudVitalsLiveMarker: Sendable {
  /// Semantic package version string.
  public static let version = "0.4.1"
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
    providerID: String? = nil,
    logWindow: String = "1h",
    logLimit: Int = 50
  ) throws -> DiagnosticReport {
    var degradedProbes: [String] = []
    let processList = try processes.listProcesses()
    let scoped = collectScopedDomainState(
      providerID: providerID,
      degradedProbes: &degradedProbes
    )
    let resolvedTarget = path.map(expandPath)
    let checkTarget =
      resolvedTarget
      ?? scoped.domains.first(where: {
        !$0.mountPath.isEmpty && !$0.mountPath.hasPrefix("<FPFS>")
      })?.mountPath
    let snapshotCheck = checkTarget.flatMap {
      runSnapshotCheck(at: $0, degradedProbes: &degradedProbes)
    }
    let allLogErrors = readRecentFileProviderErrors(
      logWindow: Self.validatedLogWindow(logWindow),
      logLimit: Self.clampedLogLimit(logLimit),
      degradedProbes: &degradedProbes
    )
    let installedProviders = buildInstalledProviders(
      domains: scoped.domains,
      extensions: scoped.extensions,
      providerID: providerID
    )

    return DiagnosticsEngine.evaluate(
      processes: processList,
      domains: scoped.domains,
      snapshotCheck: snapshotCheck,
      dumpSummary: scoped.dump,
      driveState: readProviderEngineState(providerID: providerID),
      targetPath: checkTarget,
      extensions: scoped.extensions,
      recentFileProviderErrors: filterLogErrors(allLogErrors, byProviderID: providerID),
      currentUID: processes.currentUID,
      degradedProbes: degradedProbes,
      extraFindings: scoped.extraFindings,
      canceledUploads: readCanceledUploads(providerID: providerID),
      installedProviders: installedProviders
    )
  }

  private struct ScopedDomainState {
    let domains: [DomainInfo]
    let extensions: [ExtensionStatus]
    let dump: DumpSummary?
    let extraFindings: [DiagnosticFinding]
  }

  private func collectScopedDomainState(
    providerID: String?,
    degradedProbes: inout [String]
  ) -> ScopedDomainState {
    let allExtensions = listPluginkitExtensions(degradedProbes: &degradedProbes)
    let scopedExtensions = filterExtensions(allExtensions, byProviderID: providerID)
    let isProviderScoped = !(providerID?.isEmpty ?? true)
    let rawDump = readDumpSummary(
      extensions: scopedExtensions,
      allowUnfilteredFallback: !isProviderScoped,
      degradedProbes: &degradedProbes
    )
    let mounts = (try? fileSystem.listDomainMounts()) ?? []
    let allDomains = DomainMerger.merge(dumpDomains: rawDump?.domains ?? [], mountPaths: mounts)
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
    return ScopedDomainState(
      domains: filteredDomains,
      extensions: scopedExtensions,
      dump: scopedDump,
      extraFindings: extraFindings
    )
  }

  /// Scans `path` without materializing dataless files and aggregates upload progress.
  public func inspectFolder(
    path: String,
    maxLargestLocalFiles: Int = CloudVitalsService.defaultLargestLocalFilesLimit,
    onProgress: (@Sendable (FolderScanProgress) -> Void)? = nil,
    shouldStop: (@Sendable () -> Bool)? = nil
  ) throws -> FolderSyncReport {
    let resolvedPath = expandPath(path)
    let entries = try fileSystem.scanFolder(
      at: resolvedPath,
      onProgress: onProgress,
      shouldStop: shouldStop
    )
    let progress =
      shouldStop?() == true
      ? nil
      : folderTransferProgress(for: resolvedPath, shouldStop: shouldStop)
    let clampedLimit = Self.clampedLargestLocalFilesLimit(maxLargestLocalFiles)
    return FolderStatusAggregator.aggregate(
      rootPath: resolvedPath,
      entries: entries,
      transferProgress: progress,
      maxLargestLocalFiles: clampedLimit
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
    let isICloud = FolderStatusAggregator.isICloudPath(resolvedPath)
    let lintEntries =
      isICloud
      ? entries.filter { !FolderStatusAggregator.isInsideAppleMediaBundle($0.relativePath) }
      : entries
    return FilenameLint.scan(
      entries: lintEntries,
      profile: FilenameLint.profile(forRootPath: resolvedPath)
    )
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
  public func executeRepair(
    plan: RepairPlan,
    dryRun: Bool,
    onProgress: (@Sendable (RepairProgress) -> Void)? = nil
  ) -> RepairOutcome {
    makeRepairEngine().execute(plan: plan, dryRun: dryRun, onProgress: onProgress)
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

  func readDumpSummary(
    extensions: [ExtensionStatus]? = nil,
    shouldStop: (@Sendable () -> Bool)? = nil
  ) -> DumpSummary? {
    var ignoredProbes: [String] = []
    return readDumpSummary(
      extensions: extensions,
      shouldStop: shouldStop,
      degradedProbes: &ignoredProbes
    )
  }

  private func readDumpSummary(
    extensions: [ExtensionStatus]? = nil,
    allowUnfilteredFallback: Bool = true,
    shouldStop: (@Sendable () -> Bool)? = nil,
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
    guard
      let rawOutput = runProviderDumps(
        for: providers,
        shouldStop: shouldStop,
        degradedProbes: &degradedProbes
      )
    else {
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
    shouldStop: (@Sendable () -> Bool)? = nil,
    degradedProbes: inout [String]
  ) -> String? {
    if providers.isEmpty {
      if shouldStop?() == true { return nil }
      let result = try? runner.run(
        executable: Self.fileProviderCtlPath,
        arguments: ["dump", "-l"],
        timeoutSeconds: Self.dumpTimeoutSeconds
      )
      return extractProbeOutput(
        result,
        probeName: "fileproviderctl-dump",
        degradedProbes: &degradedProbes
      )
    }
    var chunks: [String] = []
    for providerID in providers {
      if shouldStop?() == true { return nil }
      guard Self.isValidProviderID(providerID) else { continue }
      let result = try? runner.run(
        executable: Self.fileProviderCtlPath,
        arguments: ["dump", "-l", providerID],
        timeoutSeconds: Self.dumpTimeoutSeconds
      )
      if let output = extractProbeOutput(
        result,
        probeName: "fileproviderctl-dump(\(providerID))",
        degradedProbes: &degradedProbes
      ) {
        chunks.append(output)
      }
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

  private func readRecentFileProviderErrors(
    logWindow: String,
    logLimit: Int,
    degradedProbes: inout [String]
  ) -> [String] {
    guard
      let result = try? runner.run(
        executable: Self.logPath,
        arguments: [
          "show", "--last", logWindow, "--style", "compact", "--predicate",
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
    return FileProviderParsers.parseUnifiedLogErrors(result.stdout, limit: logLimit)
  }

  private func runSnapshotCheck(
    at targetPath: String,
    degradedProbes: inout [String]
  ) -> SnapshotCheckResult? {
    guard !targetPath.isEmpty else {
      return nil
    }
    let result = try? runner.run(
      executable: Self.fileProviderCtlPath,
      arguments: ["check", "-P", "-v", "-a", targetPath],
      timeoutSeconds: Self.checkTimeoutSeconds
    )
    guard
      let stdout = extractProbeOutput(
        result,
        probeName: "fileproviderctl-check",
        degradedProbes: &degradedProbes
      )
    else {
      return nil
    }
    return FileProviderParsers.parseCheckOutput(stdout)
  }
}

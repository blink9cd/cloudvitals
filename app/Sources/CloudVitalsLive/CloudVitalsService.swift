import CloudVitalsCore
import Foundation

/// Namespace exposing the CloudVitalsLive package version for downstream executables.
public enum CloudVitalsLiveMarker: Sendable {
  /// Semantic package version string.
  public static let version = "0.1.0"
}

/// High-level service orchestrating CloudVitals diagnostics, folder scans, and safe repairs.
///
/// Designed for shared use by both the `cloudvitals` CLI and `CloudVitalsApp` menu-bar app.
public struct CloudVitalsService: Sendable {
  private static let fileProviderCtlPath = "/usr/bin/fileproviderctl"
  private static let pluginkitPath = "/usr/bin/pluginkit"
  private static let pluginkitTimeoutSeconds: Double = 5.0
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
    let processList = try processes.listProcesses()
    let extensions = listPluginkitExtensions()
    let dumpSummary = readDumpSummary(extensions: extensions)
    let mounts = (try? fileSystem.listDomainMounts()) ?? []
    let allDomains = DomainMerger.merge(
      dumpDomains: dumpSummary?.domains ?? [],
      mountPaths: mounts
    )
    let filteredDomains = filterDomains(allDomains, byProviderID: providerID)

    let resolvedTarget = path.map(expandPath)
    let firstMount = filteredDomains.first(where: { !$0.mountPath.isEmpty })?.mountPath
    let checkTarget = resolvedTarget ?? firstMount
    let snapshotCheck = checkTarget.flatMap(runSnapshotCheck(at:))
    let driveState = readProviderEngineState(providerID: providerID)

    return DiagnosticsEngine.evaluate(
      processes: processList,
      domains: filteredDomains,
      snapshotCheck: snapshotCheck,
      dumpSummary: dumpSummary,
      driveState: driveState,
      targetPath: resolvedTarget,
      extensions: extensions
    )
  }

  /// Scans `path` without materializing dataless files and aggregates upload progress.
  public func inspectFolder(path: String) throws -> FolderSyncReport {
    let resolvedPath = expandPath(path)
    let entries = try fileSystem.scanFolder(at: resolvedPath)
    let progress = readDumpSummary()?.transferProgress
    return FolderStatusAggregator.aggregate(
      rootPath: resolvedPath,
      entries: entries,
      transferProgress: progress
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
  public func executeRepair(plan: RepairPlan, dryRun: Bool) -> RepairOutcome {
    makeRepairEngine().execute(plan: plan, dryRun: dryRun)
  }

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
    let allExtensions = extensions ?? listPluginkitExtensions()
    let providers =
      allExtensions
      .filter { !$0.id.hasPrefix("com.apple.") }
      .map(\.id)
    guard let rawOutput = runProviderDumps(for: providers) else {
      return nil
    }

    let parsed = FileProviderParsers.parseDumpSummary(rawOutput)
    let activeDomains = parsed.domains.filter { domain in
      !domain.mountPath.isEmpty || domain.extensionPID != nil || domain.fsEventUUID != nil
    }
    return DumpSummary(
      domains: activeDomains,
      transferProgress: parsed.transferProgress,
      stuckRetries: parsed.stuckRetries
    )
  }

  private func runProviderDumps(for providers: [String]) -> String? {
    if providers.isEmpty {
      guard
        let result = try? runner.run(
          executable: Self.fileProviderCtlPath,
          arguments: ["dump", "-l"],
          timeoutSeconds: Self.dumpTimeoutSeconds
        ),
        !result.timedOut,
        !result.stdout.isEmpty
      else {
        return nil
      }
      return result.stdout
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
        ),
        !result.timedOut,
        !result.stdout.isEmpty
      else {
        return nil
      }
      return result.stdout
    }
    return chunks.isEmpty ? nil : chunks.joined(separator: "\n")
  }

  private func listPluginkitExtensions() -> [ExtensionStatus] {
    guard
      let result = try? runner.run(
        executable: Self.pluginkitPath,
        arguments: ["-m", "-p", "com.apple.fileprovider-nonui"],
        timeoutSeconds: Self.pluginkitTimeoutSeconds
      ),
      !result.timedOut,
      result.exitCode == 0
    else {
      return []
    }
    return FileProviderParsers.parsePluginkitOutput(result.stdout)
  }

  private func runSnapshotCheck(at targetPath: String) -> SnapshotCheckResult? {
    guard !targetPath.isEmpty else {
      return nil
    }
    guard
      let result = try? runner.run(
        executable: Self.fileProviderCtlPath,
        arguments: ["check", "-P", "-v", "-a", targetPath],
        timeoutSeconds: Self.checkTimeoutSeconds
      ),
      !result.timedOut,
      !result.stdout.isEmpty
    else {
      return nil
    }
    return FileProviderParsers.parseCheckOutput(result.stdout)
  }

  private func readProviderEngineState(providerID: String?) -> DriveEngineState? {
    let matchingAdapters: [any ProviderAdapter]
    if let providerID, !providerID.isEmpty {
      matchingAdapters = adapters.filter { $0.providerID == providerID }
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

  private func filterDomains(
    _ domains: [DomainInfo],
    byProviderID providerID: String?
  ) -> [DomainInfo] {
    guard let providerID, !providerID.isEmpty else {
      return domains
    }
    let needle = providerID.lowercased()
    let adapterMatch = adapters.first { $0.providerID.lowercased() == needle }
    let displayNeedle = adapterMatch?.displayName.lowercased()
    return domains.filter { domain in
      let idLower = domain.id.lowercased()
      let nameLower = domain.displayName.lowercased()
      let mountLower = domain.mountPath.lowercased()
      if idLower.contains(needle) || nameLower.contains(needle) || mountLower.contains(needle) {
        return true
      }
      if let displayNeedle {
        let compact = displayNeedle.replacingOccurrences(of: " ", with: "")
        return nameLower.contains(displayNeedle) || mountLower.contains(compact)
          || idLower.contains(compact)
      }
      return false
    }
  }

  private func expandPath(_ rawPath: String) -> String {
    if rawPath == "~" {
      return fileSystem.homeDirectory
    }
    if rawPath.hasPrefix("~/") {
      let suffix = String(rawPath.dropFirst(2))
      return URL(fileURLWithPath: fileSystem.homeDirectory)
        .appendingPathComponent(suffix)
        .standardizedFileURL.path
    }
    return standardizePath(rawPath)
  }

  private static func isValidProviderID(_ value: String) -> Bool {
    guard !value.isEmpty, !value.hasPrefix("-") else { return false }
    return value.utf8.allSatisfy { byte in
      (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
        || byte == 0x2E
        || byte == 0x5F
        || byte == 0x2D
    }
  }

  private func standardizePath(_ path: String) -> String {
    guard !path.isEmpty else { return "" }
    return URL(fileURLWithPath: path).standardizedFileURL.path
  }
}

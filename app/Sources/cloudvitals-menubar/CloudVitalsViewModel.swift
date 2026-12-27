// Observable state bridging CloudVitalsService to the menu-bar popover and diagnostic window.
import CloudVitalsCore
import CloudVitalsLive
import Foundation
import MenubarKitCore
import Observation
import ServiceManagement

/// Shared observable view model driving both the menu-bar popover and diagnostics window.
@Observable
@MainActor
final class CloudVitalsViewModel {
  private static let refreshIntervalSeconds: UInt64 = 60
  private static let defaultsKey = "cloudvitals.acknowledgedProblems"
  private static let showMenuBarIconKey = "cloudvitals.showMenuBarIcon"
  private static let launchAgentRelativePath =
    "Library/LaunchAgents/local.cloudvitals.menubar.plist"

  /// Latest read-only diagnostic report from `CloudVitalsService.runDoctor`.
  var report: DiagnosticReport?
  /// Timestamp when `runDoctor` last completed.
  var lastCheckedAt: Date?
  /// Whether a background `doctor` refresh is currently running.
  var isRefreshing = false
  /// Error description from the most recent failed `doctor` refresh, if any.
  var refreshError: String?
  /// Persisted acknowledgments for diagnostic findings.
  var acknowledgments: Acknowledgments

  /// Currently selected folder path for Folder Monitor and `retrigger-untracked`.
  var selectedFolderPath: String
  /// Latest folder scan result from `CloudVitalsService.inspectFolder`.
  var folderReport: FolderSyncReport?
  /// Whether a folder scan is currently running.
  var isInspectingFolder = false
  /// Error description from the most recent failed folder scan, if any.
  var folderError: String?

  /// Dry-run repair plan awaiting user confirmation in the sheet.
  var pendingRepairPlan: RepairPlan?
  /// Most recent repair execution outcome.
  var repairOutcome: RepairOutcome?
  /// Whether a repair plan is currently being built.
  var isPlanningRepair = false
  /// Whether a confirmed repair plan is currently executing.
  var isExecutingRepair = false
  /// Error description from repair planning, if any.
  var repairError: String?
  /// Whether `retrigger-untracked` should preserve its staging folder after verification.
  var keepStaging = false
  /// Currently selected provider identifier for the Guided Repair `Restart Provider` action.
  var selectedProviderID: String { didSet { hasAutoSelectedProvider = true } }

  /// Current `SMAppService.mainApp` login item registration state.
  var startAtLogin: Bool
  /// Whether app startup is already managed by the user's LaunchAgent plist.
  var isManagedByLaunchAgent: Bool
  /// Whether a login item toggle operation is in progress.
  var isUpdatingLoginItem = false
  /// Error description from toggling Start at Login, if any.
  var loginItemError: String?

  /// Whether the menu-bar tray icon is shown (`false` keeps the app Dock-only).
  var showMenuBarIcon: Bool {
    didSet {
      guard oldValue != showMenuBarIcon else { return }
      UserDefaults.standard.set(showMenuBarIcon, forKey: Self.showMenuBarIconKey)
      if !showMenuBarIcon {
        requestDiagnosticsWindow()
      }
    }
  }

  /// Callback invoked to open or focus the single Diagnostics window.
  var onRequestDiagnosticsWindow: (() -> Void)?

  private let service: CloudVitalsService
  private let acknowledgmentStore: any AcknowledgmentStore
  private var pollingTask: Task<Void, Never>?
  private var hasAutoSelectedProvider = false

  /// Creates a view model backed by `service` and `acknowledgmentStore`.
  init(
    service: CloudVitalsService = CloudVitalsService(),
    acknowledgmentStore: (any AcknowledgmentStore)? = nil
  ) {
    let store =
      acknowledgmentStore
      ?? UserDefaultsAcknowledgmentStore(defaults: .standard, key: Self.defaultsKey)
    self.service = service
    self.acknowledgmentStore = store
    self.acknowledgments = store.load()
    self.selectedFolderPath = service.fileSystem.cloudStorageRoot
    self.selectedProviderID = service.adapters.first?.providerID ?? "google-drive"
    self.startAtLogin = SMAppService.mainApp.status == .enabled
    self.isManagedByLaunchAgent = Self.launchAgentExists(in: service.fileSystem)
    let persistedShowMenuBar =
      UserDefaults.standard.object(forKey: Self.showMenuBarIconKey) as? Bool ?? true
    let launchWindowMode = CommandLine.arguments.contains("--window")
    self.showMenuBarIcon = launchWindowMode ? false : persistedShowMenuBar
  }

  /// Opens or focuses the single Diagnostics window via the app delegate callback.
  func requestDiagnosticsWindow() { onRequestDiagnosticsWindow?() }

  /// Active and acknowledged diagnostic findings split via `MenubarKitCore.ProblemSplit`.
  var problemSplit: ProblemSplit<DiagnosticFinding> {
    ProblemSplit(report?.findings ?? [], acknowledgments: acknowledgments) { $0.problem }
  }

  /// Effective menu-bar indicator light (`red`, `amber`, `blue`, `green`, or `waiting`).
  var light: Light {
    if problemSplit.count > 0 { return problemSplit.worst ?? .unknown }
    return report?.light ?? .waiting
  }

  /// Discovered CloudStorage domains from the latest report.
  var domains: [DomainInfo] { report?.domains ?? [] }

  /// Root CloudStorage directory path (`~/Library/CloudStorage`).
  var cloudStorageRoot: String { service.fileSystem.cloudStorageRoot }

  /// Live FileProvider byte transfer progress, if active.
  var transferProgress: TransferProgress? { report?.transferProgress }

  /// Live FileProvider byte transfer progress scoped to a specific domain identifier.
  func transferProgress(for domainID: String) -> TransferProgress? {
    report?.domainTransferProgress[domainID]
  }

  /// Registered cloud providers available for Guided Repair `Restart Provider`.
  var availableProviders: [(id: String, name: String)] {
    service.adapters.map { (id: $0.providerID, name: $0.displayName) }
  }

  /// Default provider identifier for `restart-provider` actions.
  var defaultProviderID: String { service.adapters.first?.providerID ?? "google-drive" }

  /// Infers a registered provider identifier matching a diagnostic finding, if any.
  func inferredProviderID(for finding: DiagnosticFinding) -> String? {
    let candidates = [finding.domainID, finding.cliCommand, finding.id, finding.title]
      .compactMap { $0 }
    for candidate in candidates {
      if let matched = matchProviderID(in: candidate) {
        return matched
      }
    }
    return nil
  }

  /// Human-readable timestamp of the last completed diagnostic check.
  var lastCheckedText: String {
    guard let lastCheckedAt else { return "Never" }
    return StatusTime.text(lastCheckedAt, now: Date(), calendar: .current)
  }

  /// Starts periodic background `doctor` refreshes if not already running.
  func startBackgroundPolling() {
    guard pollingTask == nil else { return }
    pollingTask = Task { [weak self] in
      repeat {
        guard let self else { break }
        await self.performDoctorRefresh()
      } while (try? await Task.sleep(for: .seconds(Self.refreshIntervalSeconds))) != nil
    }
  }

  /// Triggers a `doctor` refresh if none has completed yet.
  func refreshIfNeeded() {
    if lastCheckedAt == nil && !isRefreshing {
      refreshDoctor()
    }
    syncLoginItemStatus()
  }

  /// Launches an asynchronous `doctor` refresh.
  func refreshDoctor() {
    Task {
      await performDoctorRefresh()
    }
  }

  /// Launches an asynchronous scan of `path` (or `selectedFolderPath` when `nil`).
  func inspectFolder(path: String? = nil) {
    guard !isInspectingFolder else { return }
    if let path {
      selectedFolderPath = path
    }
    let targetPath = selectedFolderPath
    isInspectingFolder = true
    folderError = nil
    let activeService = service
    Task {
      do {
        let result = try await Task.detached(priority: .userInitiated) {
          try activeService.inspectFolder(path: targetPath)
        }.value
        self.folderReport = result
      } catch {
        self.folderReport = nil
        self.folderError = error.localizedDescription
      }
      self.isInspectingFolder = false
    }
  }

  /// Builds a dry-run `RepairPlan` and stores it in `pendingRepairPlan` for confirmation.
  func planRepair(
    action: RepairAction,
    targetPath: String? = nil,
    providerID: String? = nil
  ) {
    guard !isPlanningRepair && !isExecutingRepair else { return }
    isPlanningRepair = true
    repairError = nil
    let request = RepairRequest(
      action: action,
      targetPath: targetPath,
      providerID: providerID,
      keepStaging: keepStaging
    )
    let activeService = service
    Task {
      do {
        let plan = try await Task.detached(priority: .userInitiated) {
          try activeService.planRepair(request: request)
        }.value
        self.pendingRepairPlan = plan
      } catch {
        self.repairError = error.localizedDescription
      }
      self.isPlanningRepair = false
    }
  }

  /// Executes `pendingRepairPlan` with `dryRun: false` and refreshes diagnostics afterward.
  func executePendingRepair() {
    guard let plan = pendingRepairPlan, !isExecutingRepair else { return }
    isExecutingRepair = true
    repairError = nil
    let activeService = service
    Task {
      let outcome = await Task.detached(priority: .userInitiated) {
        activeService.executeRepair(plan: plan, dryRun: false)
      }.value
      self.repairOutcome = outcome
      self.pendingRepairPlan = nil
      self.isExecutingRepair = false
      await self.performDoctorRefresh()
    }
  }

  /// Cancels the pending repair confirmation sheet without mutating host state.
  func dismissPendingRepair() {
    guard !isExecutingRepair else { return }
    pendingRepairPlan = nil
  }

  /// Acknowledges a single finding so it moves out of the active Attention Needed list.
  func acknowledge(_ finding: DiagnosticFinding) {
    guard let problem = finding.problem else { return }
    acknowledgmentStore.update(&acknowledgments) { current in
      current.acknowledge(problem)
    }
  }

  /// Acknowledges all currently active findings.
  func acknowledgeAll() {
    let active = problemSplit.activeProblems
    guard !active.isEmpty else { return }
    acknowledgmentStore.update(&acknowledgments) { current in
      current.acknowledge(active)
    }
  }

  /// Restores a previously acknowledged finding by its identifier.
  func undoAcknowledgment(id: String) {
    acknowledgmentStore.update(&acknowledgments) { current in
      current.undo(id)
    }
  }
}

extension CloudVitalsViewModel {
  /// Toggles the macOS login item registration via `SMAppService.mainApp`.
  func toggleStartAtLogin() {
    guard !isManagedByLaunchAgent, !isUpdatingLoginItem else { return }
    isUpdatingLoginItem = true
    loginItemError = nil
    let desiredState = !startAtLogin
    do {
      if desiredState {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
      syncLoginItemStatus()
    } catch {
      loginItemError = error.localizedDescription
      syncLoginItemStatus()
    }
    isUpdatingLoginItem = false
  }

  private func syncLoginItemStatus() {
    startAtLogin = SMAppService.mainApp.status == .enabled
    isManagedByLaunchAgent = Self.launchAgentExists(in: service.fileSystem)
  }

  private func performDoctorRefresh() async {
    guard !isRefreshing else { return }
    isRefreshing = true
    refreshError = nil
    let activeService = service
    do {
      let freshReport = try await Task.detached(priority: .utility) {
        try activeService.runDoctor()
      }.value
      self.report = freshReport
      self.lastCheckedAt = Date()
      applyDiscoveredDefaults(from: freshReport)
      if freshReport.degradedProbes.isEmpty {
        let shownProblems = freshReport.findings.compactMap(\.problem)
        self.acknowledgmentStore.update(&self.acknowledgments) { current in
          current.reconcile(shown: shownProblems, readable: true, absent: .recovered)
        }
      }
    } catch {
      self.refreshError = error.localizedDescription
    }
    self.isRefreshing = false
  }

  private func applyDiscoveredDefaults(from report: DiagnosticReport) {
    if selectedFolderPath == service.fileSystem.cloudStorageRoot,
      let firstMount = report.domains.first(where: {
        !$0.mountPath.isEmpty && !$0.mountPath.hasPrefix("<FPFS>")
      })?.mountPath
    {
      selectedFolderPath = firstMount
    }
    if !hasAutoSelectedProvider,
      let firstDomain = report.domains.first,
      let inferred = matchProviderID(in: firstDomain)
    {
      selectedProviderID = inferred
      hasAutoSelectedProvider = true
    }
  }

  private func matchProviderID(in domain: DomainInfo) -> String? {
    for candidate in [domain.id, domain.displayName, domain.mountPath] {
      if let matched = matchProviderID(in: candidate) {
        return matched
      }
    }
    return nil
  }

  private func matchProviderID(in text: String) -> String? {
    let lower = text.lowercased()
    for adapter in service.adapters {
      let idLower = adapter.providerID.lowercased()
      let displayLower = adapter.displayName.lowercased()
      let compactDisplay = displayLower.replacingOccurrences(of: " ", with: "")
      let extLower = adapter.extensionProcessName.lowercased()
      var needles = [idLower, displayLower, compactDisplay, extLower]
      if idLower == "google-drive" {
        needles.append("drivefs")
      } else if idLower == "dropbox" {
        needles.append("getdropbox")
      }
      if needles.contains(where: { !($0.isEmpty) && lower.contains($0) }) {
        return adapter.providerID
      }
    }
    return nil
  }

  private static func launchAgentExists(in fileSystem: any FileSystemScanning) -> Bool {
    let plistPath = URL(fileURLWithPath: fileSystem.homeDirectory)
      .appendingPathComponent(launchAgentRelativePath)
      .standardizedFileURL.path
    return fileSystem.fileExists(at: plistPath)
  }
}

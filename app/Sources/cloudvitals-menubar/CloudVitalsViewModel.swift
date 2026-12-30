// Observable state bridging CloudVitalsService to the menu-bar popover and diagnostic window.
import CloudVitalsCore
import CloudVitalsLive
import Foundation
import MenubarKitCore
import Observation

/// Cached folder scan result paired with the timestamp when the scan completed.
struct CachedFolderScan {
  let report: FolderSyncReport
  let scannedAt: Date
}

/// Top-level sections in the Diagnostics window.
enum DiagnosticsTab: String, CaseIterable, Identifiable {
  case health = "Health"
  case folderMonitor = "Folder Monitor"
  case guidedRepair = "Guided Repair"
  case settings = "Settings"

  var id: String { rawValue }
}

/// Shared observable view model driving both the menu-bar popover and diagnostics window.
@Observable
@MainActor
final class CloudVitalsViewModel {
  private static let defaultsKey = "cloudvitals.acknowledgedProblems"
  private static let showMenuBarIconKey = "cloudvitals.showMenuBarIcon"
  private static let refreshIntervalKey = "cloudvitals.refreshIntervalSeconds"
  private static let logWindowKey = "cloudvitals.logWindow"
  private static let logLimitKey = "cloudvitals.logLimit"
  private static let largestFilesLimitKey = "cloudvitals.largestFilesLimit"
  private static let syncBlockersLimitKey = "cloudvitals.syncBlockersLimit"
  private static let defaultRefreshInterval = 60

  /// Allowed background polling intervals in seconds (`0` disables automatic polling).
  static let allowedRefreshIntervals: [Int] = [0, 30, 60, 300]

  /// Allowed display counts for Largest Files On Disk in Folder Monitor.
  static let allowedLargestFilesLimits: [Int] = [10, 20, 50, 100]
  /// Default display count for Largest Files On Disk.
  static let defaultLargestFilesLimit = 10
  /// Maximum selectable UI limit requested from `CloudVitalsService.inspectFolder`.
  static let maxSelectableLargestFilesLimit = 100
  /// Allowed display counts for Sync-Blocking Filenames in Folder Monitor.
  static let allowedSyncBlockersLimits: [Int] = [10, 25, 50, 100, 250]
  /// Default display count for Sync-Blocking Filenames.
  static let defaultSyncBlockersLimit = 50

  /// Currently selected tab in the Diagnostics window.
  var selectedTab: DiagnosticsTab = .health

  /// Latest read-only diagnostic report from `CloudVitalsService.runDoctor`.
  var report: DiagnosticReport?
  /// Timestamp when `runDoctor` last completed.
  var lastCheckedAt: Date?
  /// Whether a background `doctor` refresh is currently running.
  var isRefreshing = false
  /// Error description from the most recent failed `doctor` refresh, if any.
  var refreshError: String?
  /// Error description from the most recent failed Trash recycle action, if any.
  var trashError: String?
  /// Persisted acknowledgments for diagnostic findings.
  var acknowledgments: Acknowledgments

  /// Currently selected folder path for Folder Monitor.
  var selectedFolderPath: String
  /// Dedicated target folder path for Guided Repair folder actions (`~/Library/CloudStorage/...`).
  var repairTargetFolderPath: String {
    didSet { selectedUnconfiguredRepairProvider = nil }
  }
  /// Optional unconfigured installed provider selected in Guided Repair's Target folder menu.
  var selectedUnconfiguredRepairProvider: InstalledProviderStatus?
  /// Latest folder scan result from `CloudVitalsService.inspectFolder`.
  var folderReport: FolderSyncReport?
  /// Per-folder cached scan results keyed by standardized filesystem path.
  var folderReportsByPath: [String: CachedFolderScan] = [:]
  /// Timestamp when the currently running folder scan started, if any.
  var folderScanStartedAt: Date?
  /// Live progress reported while a folder scan is traversing disk.
  var folderScanProgress: FolderScanProgress?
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
  /// Live progress reported while a repair plan is executing.
  var repairProgress: RepairProgress?
  /// Timestamp when the active repair execution started, if any.
  var repairStartedAt: Date?
  /// Error description from repair planning, if any.
  var repairError: String?
  /// Whether `retrigger-untracked` should preserve its staging folder after verification.
  var keepStaging = false
  /// Currently selected provider identifier for the Guided Repair `Restart Provider` action.
  var selectedProviderID: String { didSet { hasAutoSelectedProvider = true } }

  /// Current Start at Login state (LaunchAgent override or `SMAppService.mainApp`).
  var startAtLogin: Bool
  /// Whether app startup is managed by the user's LaunchAgent plist.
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

  /// Background polling cadence in seconds (`0` disables automatic polling).
  var refreshIntervalSeconds: Int {
    didSet {
      guard oldValue != refreshIntervalSeconds else { return }
      UserDefaults.standard.set(refreshIntervalSeconds, forKey: Self.refreshIntervalKey)
      restartBackgroundPolling()
    }
  }

  /// Unified log lookback window (`5m`, `15m`, `1h`, `6h`, `24h`).
  var logWindow: String {
    didSet {
      guard oldValue != logWindow else { return }
      UserDefaults.standard.set(logWindow, forKey: Self.logWindowKey)
      refreshDoctor()
    }
  }

  /// Maximum number of unique FileProvider log entries returned per scan.
  var logLimit: Int {
    didSet {
      guard oldValue != logLimit else { return }
      UserDefaults.standard.set(logLimit, forKey: Self.logLimitKey)
      refreshDoctor()
    }
  }

  /// Maximum number of largest local files shown in Folder Monitor.
  var largestFilesLimit: Int {
    didSet {
      guard oldValue != largestFilesLimit else { return }
      UserDefaults.standard.set(largestFilesLimit, forKey: Self.largestFilesLimitKey)
    }
  }

  /// Maximum number of sync-blocking filenames shown in Folder Monitor.
  var syncBlockersLimit: Int {
    didSet {
      guard oldValue != syncBlockersLimit else { return }
      UserDefaults.standard.set(syncBlockersLimit, forKey: Self.syncBlockersLimitKey)
    }
  }

  /// Callback invoked to open or focus the single Diagnostics window.
  var onRequestDiagnosticsWindow: (() -> Void)?

  let service: CloudVitalsService
  let loginController: LaunchAgentLoginController
  let acknowledgmentStore: any AcknowledgmentStore
  var pollingTask: Task<Void, Never>?
  var inspectTask: Task<Void, Never>?
  var activeScanStopFlag: ScanStopFlag?
  var inspectGeneration: UInt64 = 0
  var repairGeneration: UInt64 = 0
  var needsFollowUpDoctorRefresh = false
  var hasAutoSelectedProvider = false

  /// Creates a view model backed by `service` and `acknowledgmentStore`.
  init(
    service: CloudVitalsService = CloudVitalsService(),
    acknowledgmentStore: (any AcknowledgmentStore)? = nil
  ) {
    let store =
      acknowledgmentStore
      ?? UserDefaultsAcknowledgmentStore(defaults: .standard, key: Self.defaultsKey)
    let controller = LaunchAgentLoginController(
      runner: service.runner,
      fileSystem: service.fileSystem
    )
    self.service = service
    self.loginController = controller
    self.acknowledgmentStore = store
    self.acknowledgments = store.load()
    self.selectedFolderPath = service.fileSystem.cloudStorageRoot
    self.repairTargetFolderPath = service.fileSystem.cloudStorageRoot
    self.selectedProviderID = service.adapters.first?.providerID ?? "google-drive"
    self.isManagedByLaunchAgent = false
    self.startAtLogin = false

    let persistedShowMenuBar =
      UserDefaults.standard.object(forKey: Self.showMenuBarIconKey) as? Bool ?? true
    let launchWindowMode = CommandLine.arguments.contains("--window")
    self.showMenuBarIcon = launchWindowMode ? false : persistedShowMenuBar

    self.refreshIntervalSeconds = Self.loadAllowedInt(
      forKey: Self.refreshIntervalKey,
      allowed: Self.allowedRefreshIntervals,
      defaultValue: Self.defaultRefreshInterval
    )

    let storedWindow =
      UserDefaults.standard.string(forKey: Self.logWindowKey)
      ?? CloudVitalsService.defaultLogWindow
    self.logWindow =
      CloudVitalsService.allowedLogWindows.contains(storedWindow)
      ? storedWindow
      : CloudVitalsService.defaultLogWindow

    let storedLimit = UserDefaults.standard.object(forKey: Self.logLimitKey) as? Int ?? 50
    self.logLimit = min(
      CloudVitalsService.maxLogLimit,
      max(CloudVitalsService.minLogLimit, storedLimit)
    )

    self.largestFilesLimit = Self.loadAllowedInt(
      forKey: Self.largestFilesLimitKey,
      allowed: Self.allowedLargestFilesLimits,
      defaultValue: Self.defaultLargestFilesLimit
    )
    self.syncBlockersLimit = Self.loadAllowedInt(
      forKey: Self.syncBlockersLimitKey,
      allowed: Self.allowedSyncBlockersLimits,
      defaultValue: Self.defaultSyncBlockersLimit
    )

    syncLoginItemStatus()
  }

  private static func loadAllowedInt(
    forKey key: String,
    allowed: [Int],
    defaultValue: Int
  ) -> Int {
    guard let stored = UserDefaults.standard.object(forKey: key) as? Int,
      allowed.contains(stored)
    else {
      return defaultValue
    }
    return stored
  }

  /// Opens or focuses the single Diagnostics window via the app delegate callback.
  func requestDiagnosticsWindow() { onRequestDiagnosticsWindow?() }

  /// Opens the Diagnostics window directly to `tab`.
  func openWindow(tab: DiagnosticsTab) {
    selectedTab = tab
    requestDiagnosticsWindow()
  }

  /// Opens the Diagnostics window directly to Folder Monitor and inspects `path`.
  func openFolderMonitor(path: String) {
    selectedTab = .folderMonitor
    requestDiagnosticsWindow()
    inspectFolder(path: path)
  }

  /// Active and acknowledged diagnostic findings split via `MenubarKitCore.ProblemSplit`.
  var problemSplit: ProblemSplit<DiagnosticFinding> {
    ProblemSplit(allFindings, acknowledgments: acknowledgments) { $0.problem }
  }

  /// Effective menu-bar indicator light (`red`, `amber`, `blue`, `green`, or `waiting`).
  var light: Light {
    guard let report else { return .waiting }
    if problemSplit.count > 0 { return problemSplit.worst ?? .unknown }
    return (report.transferProgress?.activeJobCount ?? 0) > 0 ? .finding : .good
  }

  /// Discovered CloudStorage domains from the latest report.
  var domains: [DomainInfo] { report?.domains ?? [] }

  /// Discovered cloud providers on this Mac (active, offline, disabled, or not configured).
  var installedProviders: [InstalledProviderStatus] { report?.installedProviders ?? [] }

  /// Root CloudStorage directory path (`~/Library/CloudStorage`).
  var cloudStorageRoot: String { service.fileSystem.cloudStorageRoot }

  /// Whether `path` is a subfolder strictly inside `~/Library/CloudStorage`.
  func isPathInsideCloudStorage(_ path: String) -> Bool {
    let target = URL(fileURLWithPath: path).standardizedFileURL.path
    let root = URL(fileURLWithPath: cloudStorageRoot).standardizedFileURL.path
    let prefix = root.hasSuffix("/") ? root : root + "/"
    return target.hasPrefix(prefix) && target != root
  }

  /// Whether `repairTargetFolderPath` is a valid CloudStorage subfolder for folder repairs.
  var isRepairTargetValid: Bool {
    selectedUnconfiguredRepairProvider == nil && isPathInsideCloudStorage(repairTargetFolderPath)
  }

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

  /// Timestamp when the currently selected folder report was last scanned, if cached.
  var currentFolderScannedAt: Date? {
    let normalized = URL(fileURLWithPath: selectedFolderPath).standardizedFileURL.path
    return folderReportsByPath[normalized]?.scannedAt
  }

  /// Human-readable timestamp of when the currently selected folder report was last scanned.
  var currentFolderScannedText: String? {
    guard let scannedAt = currentFolderScannedAt else { return nil }
    return StatusTime.text(scannedAt, now: Date(), calendar: .current)
  }

  /// Starts periodic background `doctor` refreshes if not already running.
  func startBackgroundPolling() {
    guard pollingTask == nil else { return }
    let interval = refreshIntervalSeconds
    pollingTask = Task { [weak self] in
      if interval <= 0 {
        guard let self else { return }
        if self.lastCheckedAt == nil {
          await self.performDoctorRefresh()
        }
        return
      }
      repeat {
        guard let self else { break }
        await self.performDoctorRefresh()
      } while (try? await Task.sleep(for: .seconds(interval))) != nil
    }
  }

  private func restartBackgroundPolling() {
    pollingTask?.cancel()
    pollingTask = nil
    startBackgroundPolling()
  }
}

// Asynchronous folder scan, repair, acknowledgment, and login-item actions for CloudVitalsViewModel.
import CloudVitalsCore
import CloudVitalsLive
import Foundation
import MenubarKitCore

extension CloudVitalsViewModel {
  /// Cancels any in-flight folder scan and returns the UI to an interactive state immediately.
  func cancelFolderScan() {
    inspectGeneration &+= 1
    activeScanStopFlag?.stop()
    activeScanStopFlag = nil
    inspectTask?.cancel()
    inspectTask = nil
    isInspectingFolder = false
    folderScanStartedAt = nil
    folderScanProgress = nil
  }

  /// Selects `path` without auto-scanning, restoring any cached scan for that folder.
  func selectFolder(path: String) {
    let normalizedNew = URL(fileURLWithPath: path).standardizedFileURL.path
    let normalizedCurrent = URL(fileURLWithPath: selectedFolderPath).standardizedFileURL.path
    if isInspectingFolder && normalizedNew != normalizedCurrent {
      cancelFolderScan()
    }
    selectedFolderPath = path
    folderError = nil
    folderReport = folderReportsByPath[normalizedNew]?.report
  }

  /// Launches an asynchronous scan of `path` (or `selectedFolderPath` when `nil`).
  func inspectFolder(path: String? = nil) {
    let previousPath = URL(fileURLWithPath: selectedFolderPath).standardizedFileURL.path
    if isInspectingFolder {
      cancelFolderScan()
    }
    if let path {
      selectedFolderPath = path
      let normalizedNew = URL(fileURLWithPath: path).standardizedFileURL.path
      if normalizedNew != previousPath {
        folderReport = nil
      }
    }
    let targetPath = selectedFolderPath
    let normalizedTarget = URL(fileURLWithPath: targetPath).standardizedFileURL.path
    inspectGeneration &+= 1
    let token = inspectGeneration
    let stopFlag = ScanStopFlag()
    activeScanStopFlag = stopFlag
    isInspectingFolder = true
    folderScanStartedAt = Date()
    folderScanProgress = nil
    folderError = nil
    let activeService = service
    let maxLargestFiles = Self.maxSelectableLargestFilesLimit
    let onProgress: @Sendable (FolderScanProgress) -> Void = { [weak self] update in
      Task { @MainActor in
        guard let self, self.inspectGeneration == token else { return }
        self.folderScanProgress = update
      }
    }
    inspectTask = Task { [weak self] in
      do {
        let result = try await Task.detached(priority: .userInitiated) {
          try activeService.inspectFolder(
            path: targetPath, maxLargestLocalFiles: maxLargestFiles,
            onProgress: onProgress, shouldStop: { stopFlag.isStopped }
          )
        }.value
        self?.finishFolderScan(token: token, normalizedTarget: normalizedTarget, report: result)
      } catch LiveFileSystemError.scanStopped {
        self?.finishFolderScan(token: token, normalizedTarget: normalizedTarget, report: nil)
      } catch {
        self?.finishFolderScan(
          token: token, normalizedTarget: normalizedTarget,
          report: nil, errorMessage: error.localizedDescription
        )
      }
    }
  }

  private func finishFolderScan(
    token: UInt64,
    normalizedTarget: String,
    report: FolderSyncReport?,
    errorMessage: String? = nil
  ) {
    guard inspectGeneration == token else { return }
    if let report {
      folderReportsByPath[normalizedTarget] = CachedFolderScan(report: report, scannedAt: Date())
      folderReport = report
    } else if let errorMessage {
      folderReport = nil
      folderError = errorMessage
    }
    isInspectingFolder = false
    folderScanStartedAt = nil
    folderScanProgress = nil
    activeScanStopFlag = nil
    inspectTask = nil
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
    repairGeneration &+= 1
    let token = repairGeneration
    isExecutingRepair = true
    repairProgress = nil
    repairStartedAt = Date()
    repairError = nil
    let activeService = service
    let onProgress: @Sendable (RepairProgress) -> Void = { [weak self] update in
      Task { @MainActor in
        guard let self, self.repairGeneration == token else { return }
        self.repairProgress = update
      }
    }
    Task { [weak self] in
      let outcome = await Task.detached(priority: .userInitiated) {
        activeService.executeRepair(plan: plan, dryRun: false, onProgress: onProgress)
      }.value
      guard let self else { return }
      self.repairGeneration &+= 1
      self.repairOutcome = outcome
      self.pendingRepairPlan = nil
      self.isExecutingRepair = false
      self.repairProgress = nil
      self.repairStartedAt = nil
      if outcome.status == .succeeded,
        plan.request.action == .evictUploaded || plan.request.action == .retriggerUntracked,
        let targetPath = plan.request.targetPath
      {
        self.invalidateFolderCache(under: targetPath)
      }
      await self.performDoctorRefresh()
    }
  }

  private func invalidateFolderCache(under targetPath: String) {
    let target = URL(fileURLWithPath: targetPath).standardizedFileURL.path
    let targetPrefix = target.hasSuffix("/") ? target : target + "/"
    let isAffected: (String) -> Bool = { path in
      let pathPrefix = path.hasSuffix("/") ? path : path + "/"
      return path == target || path.hasPrefix(targetPrefix) || target.hasPrefix(pathPrefix)
    }
    let staleKeys = folderReportsByPath.keys.filter(isAffected)
    for key in staleKeys {
      folderReportsByPath.removeValue(forKey: key)
    }
    let selected = URL(fileURLWithPath: selectedFolderPath).standardizedFileURL.path
    if isAffected(selected) {
      folderReport = nil
      inspectFolder(path: selectedFolderPath)
    }
  }

  /// Cancels the pending repair confirmation sheet without mutating host state.
  func dismissPendingRepair() {
    guard !isExecutingRepair else { return }
    pendingRepairPlan = nil
  }

  /// Clears the post-execution repair outcome banner once the user acknowledges it.
  func dismissRepairOutcome() {
    repairOutcome = nil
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

  /// Toggles Start at Login via `cloudvitals.py --mode enable/disable` or `SMAppService`.
  func toggleStartAtLogin() {
    guard !isUpdatingLoginItem else { return }
    isUpdatingLoginItem = true
    loginItemError = nil
    let desiredState = !startAtLogin
    let controller = loginController
    Task {
      let result = await Task.detached(priority: .userInitiated) {
        controller.setStartAtLogin(desiredState)
      }.value
      switch result {
      case .updated(let isEnabled):
        self.startAtLogin = isEnabled
      case .failed(let message):
        self.loginItemError = message
        self.syncLoginItemStatus()
      }
      self.isUpdatingLoginItem = false
    }
  }

  func syncLoginItemStatus() {
    let controller = loginController
    Task {
      let (managed, enabled) = await Task.detached(priority: .utility) {
        (controller.launchAgentExists(), controller.readStartAtLogin())
      }.value
      self.isManagedByLaunchAgent = managed
      self.startAtLogin = enabled
    }
  }

  func performDoctorRefresh() async {
    if isRefreshing {
      needsFollowUpDoctorRefresh = true
      return
    }
    repeat {
      needsFollowUpDoctorRefresh = false
      await runSingleDoctorRefresh()
    } while needsFollowUpDoctorRefresh
  }

  private func runSingleDoctorRefresh() async {
    isRefreshing = true
    refreshError = nil
    let activeService = service
    let window = logWindow
    let limit = logLimit
    do {
      let freshReport = try await Task.detached(priority: .utility) {
        try activeService.runDoctor(logWindow: window, logLimit: limit)
      }.value
      self.report = freshReport
      self.lastCheckedAt = Date()
      applyDiscoveredDefaults(from: freshReport)
      if freshReport.degradedProbes.isEmpty {
        reconcileAcknowledgments()
      }
    } catch {
      self.refreshError = error.localizedDescription
    }
    self.isRefreshing = false
  }

  func applyDiscoveredDefaults(from report: DiagnosticReport) {
    if let unconfigured = selectedUnconfiguredRepairProvider {
      if let updated = report.installedProviders.first(where: { $0.id == unconfigured.id }) {
        if let folderPath = updated.folderPath {
          repairTargetFolderPath = folderPath
        } else {
          selectedUnconfiguredRepairProvider = updated
        }
      } else {
        selectedUnconfiguredRepairProvider = nil
      }
    }
    if let firstMount = report.domains.first(where: {
      !$0.mountPath.isEmpty && !$0.mountPath.hasPrefix("<FPFS>")
    })?.mountPath {
      if selectedFolderPath == service.fileSystem.cloudStorageRoot {
        selectedFolderPath = firstMount
      }
      if repairTargetFolderPath == service.fileSystem.cloudStorageRoot {
        repairTargetFolderPath = firstMount
      }
    }
    if !hasAutoSelectedProvider {
      if let firstProviderID = report.installedProviders.first(where: { $0.providerID != nil })?
        .providerID
      {
        selectedProviderID = firstProviderID
        hasAutoSelectedProvider = true
      } else if let firstDomain = report.domains.first,
        let inferred = matchProviderID(in: firstDomain)
      {
        selectedProviderID = inferred
        hasAutoSelectedProvider = true
      } else if report.installedProviders.contains(where: { $0.displayName == "iCloud Drive" }) {
        selectedProviderID = "icloud-drive"
        hasAutoSelectedProvider = true
      }
    }
  }

  func matchProviderID(in domain: DomainInfo) -> String? {
    ProviderMatcher.matchProviderID(
      inCandidates: [domain.id, domain.displayName, domain.mountPath],
      adapters: service.adapters
    )
  }

  func matchProviderID(in text: String) -> String? {
    ProviderMatcher.matchProviderID(in: text, adapters: service.adapters)
  }
}

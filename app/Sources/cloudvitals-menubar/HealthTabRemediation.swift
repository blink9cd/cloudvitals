// Remediation action resolution helpers for HealthTabView diagnostic findings.
import AppKit
import CloudVitalsCore
import Darwin
import Foundation

extension HealthTabView {
  func remediation(for finding: DiagnosticFinding) -> ProbeRemediationAction? {
    switch finding.code {
    case .staleFSEvents:
      return .openGuidedRepair(.bounceFileProvider, providerID: nil)
    case .stuckRetry:
      return stuckRetryRemediation(for: finding)
    case .highCPU:
      return highCPURemediation(for: finding)
    case .providerOffline, .providerSyncActive:
      return .openGuidedRepair(
        .restartProvider,
        providerID: viewModel.inferredProviderID(for: finding)
      )
    case .disabledExtension:
      return .openFileProvidersSettings
    case .snapshotDrift:
      return .openFolderMonitor(path: folderPath(for: finding))
    case .syncBlockers, .untrackedFiles, .uploadErrors:
      return .openFolderMonitor(path: folderPath(for: finding))
    case .canceledUploads:
      guard let summary = viewModel.report?.canceledUploads else { return nil }
      let targetPath = summary.items.count == 1 ? summary.items[0].fullPath : summary.rootPath
      return .revealCanceledUploads(targetPath)
    case .healthy:
      return nil
    }
  }

  private func stuckRetryRemediation(for finding: DiagnosticFinding) -> ProbeRemediationAction? {
    if finding.recommendedAction == .bounceFileProvider {
      return .openGuidedRepair(.bounceFileProvider, providerID: nil)
    }
    return folderPath(for: finding).map { .openFolderMonitor(path: $0) }
  }

  private func highCPURemediation(for finding: DiagnosticFinding) -> ProbeRemediationAction {
    if finding.recommendedAction == .restartProvider
      || !finding.id.hasPrefix("high-cpu-fileproviderd-")
    {
      return .openGuidedRepair(
        .restartProvider,
        providerID: viewModel.inferredProviderID(for: finding)
      )
    }
    return .openGuidedRepair(.bounceFileProvider, providerID: nil)
  }

  private func folderPath(for finding: DiagnosticFinding) -> String? {
    finding.domainID.flatMap { domainID in
      viewModel.installedProviders.first { $0.id == domainID }?.folderPath
    }
  }

  func secondaryRemediation(for finding: DiagnosticFinding) -> ProbeRemediationAction? {
    guard finding.code == .canceledUploads, ProbeRemediationAction.googleDriveAppURL() != nil else {
      return nil
    }
    return .openGoogleDrive
  }

  func tertiaryRemediation(for finding: DiagnosticFinding) -> ProbeRemediationAction? {
    guard finding.code == .canceledUploads,
      let items = viewModel.report?.canceledUploads?.items,
      !items.isEmpty
    else {
      return nil
    }
    return .trashCanceledUploads(items.map(\.fullPath))
  }

  func recycleCanceledUploads(_ paths: [String]) {
    viewModel.trashError = nil
    var rootStat = Darwin.stat()
    guard let rootPath = viewModel.report?.canceledUploads?.rootPath,
      Darwin.lstat(rootPath, &rootStat) == 0,
      (rootStat.st_mode & S_IFMT) == S_IFDIR
    else {
      viewModel.trashError = "Canceled uploads folder is no longer available."
      viewModel.refreshDoctor()
      return
    }
    let resolvedRoot =
      URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL.path
    let resolvedRootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
    var verifiedURLs: [URL] = []
    for path in paths {
      let candidateURL = URL(fileURLWithPath: path).standardizedFileURL
      var fileStat = stat()
      guard Darwin.lstat(candidateURL.path, &fileStat) == 0,
        (fileStat.st_mode & S_IFMT) == S_IFREG
      else { continue }
      let resolvedParent =
        candidateURL.deletingLastPathComponent()
        .resolvingSymlinksInPath().standardizedFileURL.path
      guard resolvedParent == resolvedRoot || resolvedParent.hasPrefix(resolvedRootPrefix) else {
        continue
      }
      verifiedURLs.append(
        URL(fileURLWithPath: resolvedParent)
          .appendingPathComponent(candidateURL.lastPathComponent)
      )
    }
    guard !verifiedURLs.isEmpty else {
      viewModel.trashError =
        "No verified regular files remained inside canceled_uploads to move to Trash."
      viewModel.refreshDoctor()
      return
    }
    NSWorkspace.shared.recycle(verifiedURLs) { _, error in
      Task { @MainActor in
        if let error {
          viewModel.trashError = error.localizedDescription
        }
        await viewModel.performDoctorRefresh()
      }
    }
  }

  func makeProbes(
    baseID: String,
    title: String,
    matching: [DiagnosticFinding],
    okDetail: String,
    acknowledgedIDs: Set<String>
  ) -> [ProbeCardModel] {
    guard viewModel.report != nil else {
      let status: ProbeDisplayStatus = viewModel.isRefreshing ? .checking : .unavailable
      let detail =
        viewModel.isRefreshing
        ? "Running diagnostic probe..."
        : "Waiting for initial diagnostic scan."
      return [staticProbeCard(id: baseID, title: title, status: status, explanation: detail)]
    }
    guard !matching.isEmpty else {
      let healthy = staticProbeCard(
        id: baseID,
        title: title,
        status: .severity(.ok),
        explanation: okDetail
      )
      return [healthy]
    }
    let activeMatching = matching.filter { !acknowledgedIDs.contains($0.id) }
    if activeMatching.isEmpty {
      let acknowledged = staticProbeCard(
        id: baseID,
        title: title,
        status: .acknowledged,
        explanation: "Acknowledged (expand Acknowledged below to review or undo).",
        isAcknowledged: true
      )
      return [acknowledged]
    }
    return activeMatching.map { finding in
      activeProbeCardModel(
        baseID: baseID,
        title: activeMatching.count > 1 ? finding.title : title,
        finding: finding
      )
    }
  }

  private func staticProbeCard(
    id: String,
    title: String,
    status: ProbeDisplayStatus,
    explanation: String,
    isAcknowledged: Bool = false
  ) -> ProbeCardModel {
    ProbeCardModel(
      id: id,
      title: title,
      status: status,
      explanation: explanation,
      finding: nil,
      remediation: nil,
      isAcknowledged: isAcknowledged
    )
  }

  private func activeProbeCardModel(
    baseID: String,
    title: String,
    finding: DiagnosticFinding
  ) -> ProbeCardModel {
    let isActionable = finding.severity == .warning || finding.severity == .error
    let displayStatus: ProbeDisplayStatus =
      finding.code == .providerSyncActive ? .syncing : .severity(finding.severity)
    return ProbeCardModel(
      id: "\(baseID)-\(finding.id)",
      title: title,
      status: displayStatus,
      explanation: finding.detail,
      finding: isActionable ? finding : nil,
      remediation: isActionable ? remediation(for: finding) : nil,
      secondaryRemediation: isActionable ? secondaryRemediation(for: finding) : nil,
      tertiaryRemediation: isActionable ? tertiaryRemediation(for: finding) : nil,
      isAcknowledged: false
    )
  }
}

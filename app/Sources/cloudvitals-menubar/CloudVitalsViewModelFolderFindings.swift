// Cooperative scan stop flag and cached folder-scan finding aggregation for CloudVitalsViewModel.
import CloudVitalsCore
import Foundation

/// Thread-safe cooperative stop flag shared with background folder scans.
final class ScanStopFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false

  var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }

  func stop() {
    lock.lock()
    stopped = true
    lock.unlock()
  }
}

extension CloudVitalsViewModel {
  /// Combined diagnostic findings from the latest report plus cached folder-scan findings.
  var allFindings: [DiagnosticFinding] {
    var combined = report?.findings ?? []
    for provider in installedProviders {
      guard let cached = cachedFolderReport(for: provider) else { continue }
      combined.append(contentsOf: folderFindings(for: provider, report: cached))
    }
    return combined
  }

  private func folderFindings(
    for provider: InstalledProviderStatus,
    report cached: FolderSyncReport
  ) -> [DiagnosticFinding] {
    let targetPath = provider.folderPath ?? selectedFolderPath
    let quotedPath = DiagnosticsEngine.posixShellQuote(targetPath)
    var findings: [DiagnosticFinding] = []
    let activeBlockers = cached.activeSyncBlockers.count
    if activeBlockers > 0 {
      let blockerText = pluralize(activeBlockers, "sync-blocking filename")
      findings.append(
        DiagnosticFinding(
          id: "sync-blockers-\(provider.id)",
          code: .syncBlockers,
          severity: .warning,
          title: "Sync-blocking filenames",
          detail: "\(blockerText) detected in \(provider.displayName)",
          domainID: provider.id,
          cliCommand: "cloudvitals lint --path \(quotedPath)"
        )
      )
    }
    if cached.untrackedCount > 0 {
      let untrackedText = pluralize(cached.untrackedCount, "untracked file")
      findings.append(
        DiagnosticFinding(
          id: "untracked-files-\(provider.id)",
          code: .untrackedFiles,
          severity: .warning,
          title: "Untracked files",
          detail: "\(untrackedText) on disk in \(provider.displayName)",
          domainID: provider.id,
          cliCommand: "cloudvitals status --path \(quotedPath)"
        )
      )
    }
    if cached.errorCount > 0 {
      let errorText = pluralize(cached.errorCount, "upload error")
      findings.append(
        DiagnosticFinding(
          id: "upload-errors-\(provider.id)",
          code: .uploadErrors,
          severity: .error,
          title: "Upload errors",
          detail: "\(errorText) reported in \(provider.displayName)",
          domainID: provider.id,
          cliCommand: "cloudvitals status --path \(quotedPath)"
        )
      )
    }
    return findings
  }
}

/// Cached folder-scan issue totals for a single cloud provider.
struct FolderIssueCounts {
  let blockers: Int
  let untracked: Int
  let errors: Int

  var total: Int { blockers + untracked + errors }
}

extension CloudVitalsViewModel {
  private static let folderFindingPrefixes = [
    "sync-blockers-",
    "untracked-files-",
    "upload-errors-",
  ]

  /// Reconciles persisted acknowledgments for doctor findings and exact-root scanned folders only,
  /// preserving persisted folder-scan acknowledgments for providers without a full root scan.
  func reconcileAcknowledgments() {
    let shownProblems = allFindings.compactMap(\.problem)
    let shownIDs = Set(shownProblems.map(\.id))
    let scannedProviderIDs = Set(
      installedProviders
        .filter { hasExactRootFolderScan(for: $0) }
        .map(\.id)
    )
    acknowledgmentStore.update(&acknowledgments) { current in
      let recoveredIDs = Self.recoveredAcknowledgmentIDs(
        persistedIDs: current.stored.keys,
        shownIDs: shownIDs,
        scannedProviderIDs: scannedProviderIDs
      )
      current.reconcile(
        shown: shownProblems,
        healthy: recoveredIDs,
        readable: true,
        absent: .unknown
      )
    }
  }

  private static func recoveredAcknowledgmentIDs(
    persistedIDs: some Sequence<String>,
    shownIDs: Set<String>,
    scannedProviderIDs: Set<String>
  ) -> Set<String> {
    var recovered: Set<String> = []
    for id in persistedIDs where !shownIDs.contains(id) {
      if let prefix = folderFindingPrefixes.first(where: { id.hasPrefix($0) }) {
        let providerID = String(id.dropFirst(prefix.count))
        if scannedProviderIDs.contains(providerID) {
          recovered.insert(id)
        }
      } else {
        recovered.insert(id)
      }
    }
    return recovered
  }

  /// Returns whether `folderReportsByPath` holds an exact root-path scan for `provider`.
  private func hasExactRootFolderScan(for provider: InstalledProviderStatus) -> Bool {
    guard let rawPath = provider.folderPath, !rawPath.isEmpty else { return false }
    let normalizedRoot = URL(fileURLWithPath: rawPath).standardizedFileURL.path
    return folderReportsByPath[normalizedRoot] != nil
  }

  /// Returns active (non-acknowledged) sync-blocker count for `provider`'s folder.
  func activeSyncBlockerCount(for provider: InstalledProviderStatus) -> Int {
    activeFolderIssueCounts(for: provider).blockers
  }

  /// Returns cached blocker, untracked, and upload-error counts for `provider`'s folder,
  /// zeroing out categories whose findings are currently acknowledged.
  func activeFolderIssueCounts(for provider: InstalledProviderStatus) -> FolderIssueCounts {
    let raw = folderIssueCounts(for: provider)
    guard raw.total > 0 else { return raw }
    let acknowledgedIDs = Set(problemSplit.acknowledged.map(\.id))
    return FolderIssueCounts(
      blockers: acknowledgedIDs.contains("sync-blockers-\(provider.id)") ? 0 : raw.blockers,
      untracked: acknowledgedIDs.contains("untracked-files-\(provider.id)") ? 0 : raw.untracked,
      errors: acknowledgedIDs.contains("upload-errors-\(provider.id)") ? 0 : raw.errors
    )
  }

  /// Returns cached blocker, untracked, and upload-error counts for `provider`'s folder.
  func folderIssueCounts(for provider: InstalledProviderStatus) -> FolderIssueCounts {
    guard let cached = cachedFolderReport(for: provider) else {
      return FolderIssueCounts(blockers: 0, untracked: 0, errors: 0)
    }
    return FolderIssueCounts(
      blockers: cached.activeSyncBlockers.count,
      untracked: cached.untrackedCount,
      errors: cached.errorCount
    )
  }

  /// Returns the best cached `FolderSyncReport` for `provider` (exact mount match or nested scan).
  func cachedFolderReport(for provider: InstalledProviderStatus) -> FolderSyncReport? {
    guard let rawPath = provider.folderPath, !rawPath.isEmpty else { return nil }
    let root = URL(fileURLWithPath: rawPath).standardizedFileURL.path
    if let exact = folderReportsByPath[root] {
      return exact.report
    }
    let prefix = root.hasSuffix("/") ? root : root + "/"
    let nested = folderReportsByPath.filter { $0.key.hasPrefix(prefix) }
    let best = nested.max { lhs, rhs in
      let lhsIssues =
        lhs.value.report.activeSyncBlockers.count + lhs.value.report.untrackedCount
        + lhs.value.report.errorCount
      let rhsIssues =
        rhs.value.report.activeSyncBlockers.count + rhs.value.report.untrackedCount
        + rhs.value.report.errorCount
      if lhsIssues != rhsIssues { return lhsIssues < rhsIssues }
      if lhs.value.report.totalFiles != rhs.value.report.totalFiles {
        return lhs.value.report.totalFiles < rhs.value.report.totalFiles
      }
      return lhs.key.count < rhs.key.count
    }
    return best?.value.report
  }
}

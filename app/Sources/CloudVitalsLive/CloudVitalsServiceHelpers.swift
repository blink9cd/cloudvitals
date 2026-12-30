import CloudVitalsCore
import Foundation

/// Filtering, scoping, and path-normalization helpers for `CloudVitalsService`.
extension CloudVitalsService {
  func unknownProviderFindings(
    providerID: String?,
    filteredDomains: [DomainInfo],
    scopedExtensions: [ExtensionStatus]
  ) -> [DiagnosticFinding] {
    guard let providerID, !providerID.isEmpty,
      filteredDomains.isEmpty,
      scopedExtensions.isEmpty,
      !adapters.contains(where: { $0.providerID.lowercased() == providerID.lowercased() })
    else {
      return []
    }
    let finding = DiagnosticFinding(
      id: "unknown-provider-\(providerID.lowercased())",
      code: .providerOffline,
      severity: .warning,
      title: "No matching provider found for '\(providerID)'",
      detail:
        "The --provider filter '\(providerID)' did not match any registered adapter, "
        + "PlugInKit extension, or CloudStorage domain."
    )
    return [finding]
  }

  func filterDomains(
    _ domains: [DomainInfo],
    byProviderID providerID: String?
  ) -> [DomainInfo] {
    guard let providerID, !providerID.isEmpty else {
      return domains
    }
    let needles = providerMatchNeedles(for: providerID)
    return domains.filter { domain in
      let fields = [
        domain.id.lowercased(),
        domain.displayName.lowercased(),
        domain.mountPath.lowercased(),
      ]
      return fields.contains { field in
        needles.contains { field.contains($0) }
      }
    }
  }

  func filterExtensions(
    _ extensions: [ExtensionStatus],
    byProviderID providerID: String?
  ) -> [ExtensionStatus] {
    guard let providerID, !providerID.isEmpty else { return extensions }
    let needles = providerMatchNeedles(for: providerID)
    return extensions.filter { ext in
      let idLower = ext.id.lowercased()
      return needles.contains { idLower.contains($0) }
    }
  }

  func filterDumpSummary(
    _ summary: DumpSummary?,
    matchingDomains: [DomainInfo],
    providerID: String?
  ) -> DumpSummary? {
    guard let summary else { return nil }
    guard let providerID, !providerID.isEmpty else { return summary }
    let allowedIDs = Set(matchingDomains.map(\.id))
    let filteredProgress = summary.domainTransferProgress.filter { allowedIDs.contains($0.key) }
    let aggregateProgress: TransferProgress?
    if filteredProgress.isEmpty {
      aggregateProgress = nil
    } else {
      let completed = filteredProgress.values.reduce(Int64(0)) { $0 + $1.completedBytes }
      let total = filteredProgress.values.reduce(Int64(0)) { $0 + $1.totalBytes }
      let jobs = filteredProgress.values.reduce(0) { $0 + $1.activeJobCount }
      aggregateProgress = TransferProgress(
        completedBytes: completed,
        totalBytes: total,
        activeJobCount: jobs
      )
    }
    let filteredRetries = summary.stuckRetries.filter { item in
      guard let itemDomain = item.domainID else { return false }
      return allowedIDs.contains(itemDomain)
    }
    return DumpSummary(
      domains: matchingDomains,
      transferProgress: aggregateProgress,
      domainTransferProgress: filteredProgress,
      stuckRetries: filteredRetries
    )
  }

  func filterLogErrors(
    _ lines: [String],
    byProviderID providerID: String?
  ) -> [String] {
    guard let providerID, !providerID.isEmpty else { return lines }
    let needles = providerMatchNeedles(for: providerID)
    return lines.filter { line in
      let lower = line.lowercased()
      return needles.contains { lower.contains($0) }
    }
  }

  func providerMatchNeedles(for providerID: String) -> [String] {
    ProviderMatcher.matchNeedles(forProviderID: providerID, adapters: adapters)
  }

  func extractProbeOutput(
    _ result: ProcessResult?,
    probeName: String,
    degradedProbes: inout [String]
  ) -> String? {
    guard let result else {
      degradedProbes.append("\(probeName): failed to launch")
      return nil
    }
    if result.timedOut {
      degradedProbes.append("\(probeName): timed out")
      return nil
    }
    if result.stdout.isEmpty {
      if result.exitCode != 0 {
        degradedProbes.append("\(probeName): exit \(result.exitCode)")
      }
      return nil
    }
    return result.stdout
  }

  func folderTransferProgress(
    for resolvedPath: String,
    shouldStop: (@Sendable () -> Bool)? = nil
  ) -> TransferProgress? {
    guard isInsideCloudStorage(resolvedPath),
      let dump = readDumpSummary(shouldStop: shouldStop)
    else {
      return nil
    }
    let mounts = (try? fileSystem.listDomainMounts()) ?? []
    let domains = DomainMerger.merge(dumpDomains: dump.domains, mountPaths: mounts)
    let normalizedTarget = standardizePath(resolvedPath)
    guard
      let matchedDomain = domains.first(where: { domain in
        guard !domain.mountPath.isEmpty else { return false }
        let normalizedMount = standardizePath(domain.mountPath)
        return normalizedTarget == normalizedMount
          || normalizedTarget.hasPrefix(normalizedMount + "/")
      })
    else {
      return nil
    }
    return dump.domainTransferProgress[matchedDomain.id]
  }

  func isInsideCloudStorage(_ path: String) -> Bool {
    let root = standardizePath(fileSystem.cloudStorageRoot)
    let normalized = standardizePath(path)
    return normalized == root || normalized.hasPrefix(root + "/")
  }

  func expandPath(_ rawPath: String) -> String {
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

  static func isValidProviderID(_ value: String) -> Bool {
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

  func standardizePath(_ path: String) -> String {
    guard !path.isEmpty else { return "" }
    return URL(fileURLWithPath: path).standardizedFileURL.path
  }

  /// Supported `--last` lookback windows accepted by `runDoctor(logWindow:logLimit:)`.
  public static let allowedLogWindows: [String] = ["5m", "15m", "1h", "6h", "24h"]
  /// Default lookback window when an unsupported value is supplied.
  public static let defaultLogWindow = "1h"
  /// Minimum allowed unified log entry limit.
  public static let minLogLimit = 1
  /// Maximum allowed unified log entry limit.
  public static let maxLogLimit = 500
  /// Default maximum number of largest local files returned by `inspectFolder`.
  public static let defaultLargestLocalFilesLimit = 10
  /// Minimum allowed largest-local-files limit for `inspectFolder`.
  public static let minLargestLocalFilesLimit = 1
  /// Maximum allowed largest-local-files limit for `inspectFolder`.
  public static let maxLargestLocalFilesLimit = 500
  private static let iCloudDriveExtensionID = "com.apple.CloudDocs.iCloudDriveFileProvider"
  private static let iCloudDriveRelativePath = "Library/Mobile Documents/com~apple~CloudDocs"

  static func validatedLogWindow(_ rawWindow: String) -> String {
    allowedLogWindows.contains(rawWindow) ? rawWindow : defaultLogWindow
  }

  static func clampedLogLimit(_ rawLimit: Int) -> Int {
    min(maxLogLimit, max(minLogLimit, rawLimit))
  }

  static func clampedLargestLocalFilesLimit(_ rawLimit: Int) -> Int {
    min(maxLargestLocalFilesLimit, max(minLargestLocalFilesLimit, rawLimit))
  }

  func buildInstalledProviders(
    domains: [DomainInfo],
    extensions: [ExtensionStatus],
    providerID: String?
  ) -> [InstalledProviderStatus] {
    var seenIDs: Set<String> = []
    var representedAdapterIDs: Set<String> = []
    var results = mountedProviderStatuses(
      domains: domains,
      seenIDs: &seenIDs,
      representedAdapterIDs: &representedAdapterIDs
    )
    if let icloud = iCloudDriveProviderStatus(providerID: providerID),
      seenIDs.insert(icloud.id).inserted
    {
      results.append(icloud)
    }
    results.append(
      contentsOf: unmountedExtensionStatuses(
        extensions: extensions,
        domains: domains,
        seenIDs: &seenIDs,
        representedAdapterIDs: representedAdapterIDs
      )
    )
    return results
  }

  private func mountedProviderStatuses(
    domains: [DomainInfo],
    seenIDs: inout Set<String>,
    representedAdapterIDs: inout Set<String>
  ) -> [InstalledProviderStatus] {
    var results: [InstalledProviderStatus] = []
    for domain in domains {
      let inferredID = inferredAdapterID(
        candidates: [domain.id, domain.displayName, domain.mountPath]
      )
      if let inferredID { representedAdapterIDs.insert(inferredID) }
      let isActive = domain.extensionPID != nil
      let folderPath =
        (!domain.mountPath.isEmpty && !domain.mountPath.hasPrefix("<FPFS>"))
        ? standardizePath(domain.mountPath)
        : nil
      guard seenIDs.insert(domain.id).inserted else { continue }
      results.append(
        InstalledProviderStatus(
          id: domain.id,
          displayName: domain.displayName,
          state: isActive ? .active : .offline,
          detail: isActive ? "Synced mount in CloudStorage" : "Extension not running",
          folderPath: folderPath,
          providerID: inferredID
        )
      )
    }
    return results
  }

  private func iCloudDriveProviderStatus(providerID: String?) -> InstalledProviderStatus? {
    let cloudDocsPath = URL(fileURLWithPath: fileSystem.homeDirectory)
      .appendingPathComponent(Self.iCloudDriveRelativePath)
      .standardizedFileURL.path
    guard shouldIncludeICloudDrive(providerID: providerID),
      fileSystem.fileExists(at: cloudDocsPath)
    else {
      return nil
    }
    return InstalledProviderStatus(
      id: Self.iCloudDriveExtensionID,
      displayName: "iCloud Drive",
      state: .active,
      detail: "Active in Mobile Documents; inspectable in Folder Monitor",
      folderPath: cloudDocsPath,
      providerID: nil
    )
  }

  private func unmountedExtensionStatuses(
    extensions: [ExtensionStatus],
    domains: [DomainInfo],
    seenIDs: inout Set<String>,
    representedAdapterIDs: Set<String>
  ) -> [InstalledProviderStatus] {
    var results: [InstalledProviderStatus] = []
    for ext in extensions {
      guard !ext.id.hasPrefix("com.apple.") else { continue }
      let extAdapterID = inferredAdapterID(candidates: [ext.id])
      let isMounted =
        domains.contains { domain in
          domain.id == ext.id || domain.id.hasPrefix(ext.id + "/")
        } || (extAdapterID.map { representedAdapterIDs.contains($0) } ?? false)
      guard !isMounted, seenIDs.insert(ext.id).inserted else { continue }
      let displayName = displayNameForExtension(ext.id, adapterID: extAdapterID)
      let state: ProviderInstallState = ext.isEnabled ? .notConfigured : .disabled
      let detail =
        ext.isEnabled
        ? "Extension installed; no folder mounted in CloudStorage"
        : "Disabled in System Settings -> Login Items & Extensions"
      results.append(
        InstalledProviderStatus(
          id: ext.id,
          displayName: displayName,
          state: state,
          detail: detail,
          folderPath: nil,
          providerID: extAdapterID
        )
      )
    }
    return results
  }

  private func shouldIncludeICloudDrive(providerID: String?) -> Bool {
    guard let providerID, !providerID.isEmpty else { return true }
    let lower = providerID.lowercased()
    return lower.contains("icloud") || lower.contains("clouddocs")
  }

  private func inferredAdapterID(candidates: [String]) -> String? {
    ProviderMatcher.matchProviderID(inCandidates: candidates, adapters: adapters)
  }

  private func displayNameForExtension(_ extensionID: String, adapterID: String?) -> String {
    if let adapterID,
      let adapter = adapters.first(where: { $0.providerID == adapterID })
    {
      return adapter.displayName
    }
    let lower = extensionID.lowercased()
    if lower.contains("com.box.") || lower.contains("box.desktop") || lower.contains("boxdrive") {
      return "Box"
    }
    if lower.contains("pcloud") { return "pCloud" }
    if lower.contains("mega") { return "MEGA" }
    if lower.contains("nextcloud") { return "Nextcloud" }
    if lower.contains("owncloud") { return "ownCloud" }
    if lower.contains("synology") { return "Synology Drive" }
    return extensionID
  }
}

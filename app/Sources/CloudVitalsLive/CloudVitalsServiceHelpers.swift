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
    let needle = providerID.lowercased()
    var needles: [String] = [needle]
    if let adapterMatch = adapters.first(where: { $0.providerID.lowercased() == needle }) {
      let displayLower = adapterMatch.displayName.lowercased()
      let compact = displayLower.replacingOccurrences(of: " ", with: "")
      let extLower = adapterMatch.extensionProcessName.lowercased()
      needles.append(contentsOf: [displayLower, compact, extLower])
      if needle == "google-drive" {
        needles.append("drivefs")
      } else if needle == "dropbox" {
        needles.append("getdropbox")
      }
    }
    return needles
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
}

import Foundation

/// Pure helper that merges live `fileproviderctl dump` domains with discovered `CloudStorage` mount paths.
public enum DomainMerger {
  /// Combines `dumpDomains` and `mountPaths`, resolving obfuscated (`<FPFS>/...`) or empty mount paths
  /// against real `CloudStorage` folders and appending any unmatched mount folders as offline domains.
  public static func merge(
    dumpDomains: [DomainInfo],
    mountPaths: [String]
  ) -> [DomainInfo] {
    let uniqueMounts = deduplicatedMounts(from: mountPaths)
    var claimedMounts: Set<String> = []
    for domain in dumpDomains where !isUnresolvedMountPath(domain.mountPath) {
      claimedMounts.insert(standardizePath(domain.mountPath))
    }

    var merged: [DomainInfo] = []
    merged.reserveCapacity(dumpDomains.count + uniqueMounts.count)

    for domain in dumpDomains {
      guard isUnresolvedMountPath(domain.mountPath) else {
        merged.append(domain)
        continue
      }
      if let matchedMount = uniqueMatchingMount(
        for: domain.displayName,
        in: uniqueMounts,
        excluding: claimedMounts
      ) {
        claimedMounts.insert(matchedMount)
        merged.append(
          DomainInfo(
            id: domain.id,
            displayName: domain.displayName,
            mountPath: matchedMount,
            extensionPID: domain.extensionPID,
            fsEventUUID: domain.fsEventUUID,
            fsEventStreamID: domain.fsEventStreamID
          )
        )
      } else {
        merged.append(domain)
      }
    }

    for mount in uniqueMounts where !claimedMounts.contains(mount) {
      claimedMounts.insert(mount)
      let folderName = URL(fileURLWithPath: mount).lastPathComponent
      merged.append(DomainInfo(id: folderName, displayName: folderName, mountPath: mount))
    }

    return merged
  }

  private static func deduplicatedMounts(from mountPaths: [String]) -> [String] {
    var uniqueMounts: [String] = []
    var seenMounts: Set<String> = []
    for raw in mountPaths {
      let standardized = standardizePath(raw)
      if !standardized.isEmpty, seenMounts.insert(standardized).inserted {
        uniqueMounts.append(standardized)
      }
    }
    return uniqueMounts
  }

  private static func isUnresolvedMountPath(_ path: String) -> Bool {
    path.isEmpty || path.hasPrefix("<FPFS>")
  }

  private static func uniqueMatchingMount(
    for displayName: String,
    in mountPaths: [String],
    excluding claimedMounts: Set<String>
  ) -> String? {
    let prefix = compactLowercase(displayName)
    guard !prefix.isEmpty else { return nil }
    let candidates = mountPaths.filter { mount in
      guard !claimedMounts.contains(mount) else { return false }
      let folderName = URL(fileURLWithPath: mount).lastPathComponent
      return compactLowercase(folderName).hasPrefix(prefix)
    }
    // Only pair automatically when a single unclaimed mount matches, avoiding multi-account mis-pairing.
    guard candidates.count == 1 else { return nil }
    return candidates[0]
  }

  private static func compactLowercase(_ value: String) -> String {
    value.lowercased().filter { $0.isLetter || $0.isNumber }
  }

  private static func standardizePath(_ path: String) -> String {
    guard !path.isEmpty else { return "" }
    return URL(fileURLWithPath: path).standardizedFileURL.path
  }
}

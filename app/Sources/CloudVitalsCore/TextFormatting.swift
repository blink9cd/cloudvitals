import Foundation

/// Returns `"<count> <singular>"` when `count == 1`, or `"<count> <plural>"` otherwise.
public func pluralize(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
  let word = count == 1 ? singular : (plural ?? "\(singular)s")
  return "\(count) \(word)"
}

/// Trims surrounding whitespace and strips a single trailing period, preserving ellipses.
public func stripTrailingPeriod(_ text: String) -> String {
  let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
  if trimmed.hasSuffix("."), !trimmed.hasSuffix("..") {
    return String(trimmed.dropLast())
  }
  return trimmed
}

/// Returns a short, single-line trailing summary for a compact menu-bar `ProblemRow`.
public func compactTrayDetail(
  for finding: DiagnosticFinding,
  canceledUploads: CanceledUploadsSummary? = nil
) -> String {
  if finding.code == .canceledUploads, let summary = canceledUploads, summary.totalBytes > 0 {
    return CLIFormatter.formatBytes(summary.totalBytes)
  }
  if let countFormat = compactCountFormat[finding.code] {
    if let count = leadingCount(in: finding.detail) {
      return pluralize(count, countFormat.singular)
    }
    return countFormat.fallback
  }
  if let label = compactStaticDetail[finding.code] {
    return label
  }
  return "Healthy"
}

private let compactCountFormat: [FindingCode: (singular: String, fallback: String)] = [
  .stuckRetry: ("item", "Wedged"),
  .canceledUploads: ("file", "Leftover files"),
  .syncBlockers: ("blocker", "Blockers"),
  .untrackedFiles: ("file", "Untracked"),
  .uploadErrors: ("error", "Errors"),
]

private let compactStaticDetail: [FindingCode: String] = [
  .snapshotDrift: "Drift detected",
  .staleFSEvents: "Restart needed",
  .providerOffline: "Offline",
  .disabledExtension: "Disabled",
  .highCPU: "High CPU",
  .providerSyncActive: "Syncing",
]

private func leadingCount(in text: String) -> Int? {
  let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
  guard let firstToken = trimmed.split(separator: " ", maxSplits: 1).first else {
    return nil
  }
  return Int(firstToken)
}

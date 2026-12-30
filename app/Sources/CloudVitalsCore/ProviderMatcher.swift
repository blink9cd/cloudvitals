import Foundation

/// Shared provider-matching helpers for mapping domain IDs, extensions, and logs to adapters.
public enum ProviderMatcher: Sendable {
  /// Returns lowercase substring needles identifying `adapter` across domains, logs, and extensions.
  public static func matchNeedles(for adapter: any ProviderAdapter) -> [String] {
    let idLower = adapter.providerID.lowercased()
    let displayLower = adapter.displayName.lowercased()
    let compact = displayLower.replacingOccurrences(of: " ", with: "")
    let extLower = adapter.extensionProcessName.lowercased()
    var needles = [idLower, displayLower, compact, extLower]
    if idLower == "google-drive" {
      needles.append("drivefs")
    } else if idLower == "dropbox" {
      needles.append("getdropbox")
    }
    return needles.filter { !$0.isEmpty }
  }

  /// Returns lowercase substring needles for `providerID`, enriched when it matches a registered adapter.
  public static func matchNeedles(
    forProviderID providerID: String,
    adapters: [any ProviderAdapter]
  ) -> [String] {
    let needle = providerID.lowercased()
    guard !needle.isEmpty else { return [] }
    if let adapterMatch = adapters.first(where: { $0.providerID.lowercased() == needle }) {
      return matchNeedles(for: adapterMatch)
    }
    return [needle]
  }

  /// Returns the canonical `providerID` of the first adapter matching `text`, if any.
  public static func matchProviderID(
    in text: String,
    adapters: [any ProviderAdapter]
  ) -> String? {
    guard !text.isEmpty else { return nil }
    let lower = text.lowercased()
    for adapter in adapters
    where matchNeedles(for: adapter).contains(where: { lower.contains($0) }) {
      return adapter.providerID
    }
    return nil
  }

  /// Returns the canonical `providerID` of the first adapter matching any string in `candidates`.
  public static func matchProviderID(
    inCandidates candidates: [String],
    adapters: [any ProviderAdapter]
  ) -> String? {
    for candidate in candidates where !candidate.isEmpty {
      if let matched = matchProviderID(in: candidate, adapters: adapters) {
        return matched
      }
    }
    return nil
  }
}

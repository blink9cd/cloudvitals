// Grouped table showing all discovered cloud storage providers on this Mac.
import CloudVitalsCore
import SwiftUI

/// Displays every discovered cloud storage provider with status pill and direct action button.
struct InstalledProvidersSectionView: View {
  let providers: [InstalledProviderStatus]
  let isLoading: Bool
  let issueCounts: (InstalledProviderStatus) -> FolderIssueCounts
  let transferProgress: (InstalledProviderStatus) -> TransferProgress?
  let onInspectFolder: (String) -> Void
  let onOpenGuidedRepair: (RepairAction, String?) -> Void
  let onOpenFileProvidersSettings: () -> Void

  private var summary: (label: String, tint: Color) {
    if providers.isEmpty {
      return isLoading ? ("Checking...", .secondary) : ("None", .secondary)
    }
    let issueCount = providers.filter {
      $0.state == .offline || $0.state == .disabled
        || ($0.state == .active && issueCounts($0).total > 0)
    }.count
    let syncingCount = providers.filter {
      $0.state == .active && (transferProgress($0)?.activeJobCount ?? 0) > 0
    }.count
    let activeCount = providers.filter { $0.state == .active && issueCounts($0).total == 0 }.count
    if issueCount > 0 {
      let label =
        activeCount > 0
        ? "\(activeCount) Active, \(issueCount) Attention"
        : "\(issueCount) Attention"
      return (label, .orange)
    }
    if syncingCount > 0 {
      return ("\(syncingCount) Syncing", .blue)
    }
    return ("\(activeCount) Active", activeCount > 0 ? .green : .secondary)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HealthSectionHeader(
        title: "Cloud Providers on This Mac",
        symbolName: "icloud",
        summaryLabel: summary.label,
        summaryTint: summary.tint
      )
      VStack(alignment: .leading, spacing: 0) {
        if providers.isEmpty {
          Text(
            verbatim: isLoading
              ? "Scanning installed FileProvider extensions and CloudStorage mounts..."
              : "No cloud storage providers detected on this Mac."
          )
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 14)
          .padding(.vertical, 12)
        } else {
          ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
            InstalledProviderRow(
              provider: provider,
              issueCounts: issueCounts(provider),
              transferProgress: transferProgress(provider),
              onInspectFolder: onInspectFolder,
              onOpenGuidedRepair: onOpenGuidedRepair,
              onOpenFileProvidersSettings: onOpenFileProvidersSettings
            )
            if index < providers.count - 1 {
              Divider()
                .padding(.leading, 14)
            }
          }
        }
      }
      .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.045)))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(Color.primary.opacity(0.10), lineWidth: 1)
      )
    }
  }
}

/// One row in the Cloud Providers on This Mac table.
private struct InstalledProviderRow: View {
  let provider: InstalledProviderStatus
  let issueCounts: FolderIssueCounts
  let transferProgress: TransferProgress?
  let onInspectFolder: (String) -> Void
  let onOpenGuidedRepair: (RepairAction, String?) -> Void
  let onOpenFileProvidersSettings: () -> Void

  private var isSyncing: Bool {
    provider.state == .active && (transferProgress?.activeJobCount ?? 0) > 0
  }

  private var hasFolderIssues: Bool {
    provider.state == .active && issueCounts.total > 0
  }

  private var pillLabel: String {
    switch provider.state {
    case .active:
      if hasFolderIssues { return "Attention" }
      return isSyncing ? "Syncing" : "Active"
    case .notConfigured: return "Not Configured"
    case .offline: return "Offline"
    case .disabled: return "Disabled"
    }
  }

  private var pillTint: Color {
    switch provider.state {
    case .active:
      if hasFolderIssues { return issueCounts.errors > 0 ? .red : .orange }
      return isSyncing ? .blue : .green
    case .notConfigured: return .secondary
    case .offline, .disabled: return .orange
    }
  }

  private var detailText: String {
    guard hasFolderIssues else { return provider.detail }
    var parts: [String] = []
    if issueCounts.blockers > 0 {
      parts.append(pluralize(issueCounts.blockers, "sync-blocking filename"))
    }
    if issueCounts.untracked > 0 {
      parts.append(pluralize(issueCounts.untracked, "untracked file"))
    }
    if issueCounts.errors > 0 {
      parts.append(pluralize(issueCounts.errors, "upload error"))
    }
    return "\(provider.detail) · \(parts.joined(separator: ", ")) found"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) {
            Text(verbatim: provider.displayName)
              .font(.subheadline.weight(.semibold))
            Text(verbatim: pillLabel)
              .font(.caption.weight(.semibold))
              .padding(.horizontal, 8)
              .padding(.vertical, 2)
              .background(Capsule().fill(pillTint.opacity(0.18)))
              .foregroundStyle(pillTint)
          }
          Text(verbatim: stripTrailingPeriod(detailText))
            .font(.caption.italic())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(detailText)
        }
        Spacer()
        actionButton
      }
      if let progress = transferProgress, progress.activeJobCount > 0 {
        VStack(alignment: .leading, spacing: 3) {
          ProgressView(value: progress.fractionCompleted)
            .progressViewStyle(.linear)
            .controlSize(.small)
          Text(verbatim: progressSummary(progress))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
  }

  private func progressSummary(_ progress: TransferProgress) -> String {
    let completed = formatFolderBytes(progress.completedBytes)
    let total = formatFolderBytes(progress.totalBytes)
    return "\(completed) of \(total) (\(pluralize(progress.activeJobCount, "active job")))"
  }

  @ViewBuilder
  private var actionButton: some View {
    if provider.state == .offline {
      Button("Open Guided Repair") {
        onOpenGuidedRepair(.restartProvider, provider.providerID)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.small)
    } else if provider.state == .disabled {
      Button("Open Settings") {
        onOpenFileProvidersSettings()
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
    } else if let folderPath = provider.folderPath {
      Button("Inspect Folder") {
        onInspectFolder(folderPath)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
    }
  }
}

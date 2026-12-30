// Guided Repair tab and dry-run confirmation sheet for DiagnosticsWindowView.
import AppKit
import CloudVitalsCore
import SwiftUI

/// Tab 3: Guided Repair cards that always preview a dry-run `RepairPlan` before executing.
struct GuidedRepairTabView: View {
  private static let iCloudDriveProviderID = "icloud-drive"

  let viewModel: CloudVitalsViewModel
  var highlightedRepairAction: RepairAction?

  private var keepStagingBinding: Binding<Bool> {
    Binding(
      get: { viewModel.keepStaging },
      set: { viewModel.keepStaging = $0 }
    )
  }

  private var selectedProviderBinding: Binding<String> {
    Binding(
      get: { viewModel.selectedProviderID },
      set: { viewModel.selectedProviderID = $0 }
    )
  }

  private var restartProviderOptions: [(id: String, name: String)] {
    guard !viewModel.installedProviders.isEmpty else {
      return viewModel.availableProviders
    }
    var items: [(id: String, name: String)] = []
    var seenIDs: Set<String> = []
    for provider in viewModel.installedProviders {
      if let adapterID = provider.providerID {
        guard seenIDs.insert(adapterID).inserted else { continue }
        let name =
          viewModel.availableProviders.first { $0.id == adapterID }?.name
          ?? provider.displayName
        items.append((id: adapterID, name: name))
      } else if provider.displayName == "iCloud Drive"
        || provider.id.lowercased().contains("icloud")
      {
        guard seenIDs.insert(Self.iCloudDriveProviderID).inserted else { continue }
        items.append((id: Self.iCloudDriveProviderID, name: "iCloud Drive"))
      }
    }
    return items.isEmpty ? viewModel.availableProviders : items
  }

  private var isICloudSelectedForRestart: Bool {
    viewModel.selectedProviderID == Self.iCloudDriveProviderID
  }

  private var selectedProviderName: String {
    restartProviderOptions.first { $0.id == viewModel.selectedProviderID }?.name
      ?? viewModel.selectedProviderID
  }

  private var isSelectedProviderNotConfigured: Bool {
    let matching = viewModel.installedProviders.filter {
      $0.providerID == viewModel.selectedProviderID
    }
    guard !matching.isEmpty else { return false }
    return matching.allSatisfy { $0.state == .notConfigured }
  }

  private var isRepairBusy: Bool {
    viewModel.isPlanningRepair || viewModel.isExecutingRepair
  }

  private var isFolderRepairDisabled: Bool {
    isRepairBusy || !viewModel.isRepairTargetValid
  }

  private var repairTargetPresets: [RepairTargetPreset] {
    var items: [RepairTargetPreset] = []
    var seenPaths: Set<String> = []
    var seenIDs: Set<String> = []
    for provider in viewModel.installedProviders {
      if let folderPath = provider.folderPath {
        let standardized = URL(fileURLWithPath: folderPath).standardizedFileURL.path
        let isICloud = FolderStatusAggregator.isICloudPath(standardized)
        guard viewModel.isPathInsideCloudStorage(standardized) || isICloud else { continue }
        guard seenPaths.insert(standardized).inserted else { continue }
        seenIDs.insert(provider.id)
        items.append(
          RepairTargetPreset(
            id: provider.id,
            name: provider.displayName,
            path: standardized,
            provider: provider
          )
        )
      } else if seenIDs.insert(provider.id).inserted {
        items.append(
          RepairTargetPreset(
            id: provider.id,
            name: provider.displayName,
            path: nil,
            provider: provider
          )
        )
      }
    }
    for domain in viewModel.domains {
      guard !domain.mountPath.isEmpty,
        !domain.mountPath.hasPrefix("<FPFS>"),
        viewModel.isPathInsideCloudStorage(domain.mountPath)
      else { continue }
      let standardized = URL(fileURLWithPath: domain.mountPath).standardizedFileURL.path
      guard seenPaths.insert(standardized).inserted else { continue }
      items.append(
        RepairTargetPreset(
          id: domain.id,
          name: domain.displayName,
          path: standardized,
          provider: nil
        )
      )
    }
    return items
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        pageHeader
        targetFolderBar
        if let repairError = viewModel.repairError {
          Text(verbatim: repairError)
            .font(.callout)
            .foregroundStyle(.red)
        }
        if let outcome = viewModel.repairOutcome {
          RepairOutcomeBanner(outcome: outcome) {
            viewModel.dismissRepairOutcome()
          }
        }
        serviceRecoverySection
        folderActionsSection
      }
      .padding(.trailing, 14)
    }
  }

  private var pageHeader: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: "Guided Repair")
        .font(.title3.weight(.semibold))
      Text(
        verbatim:
          "Every action previews a safe dry-run plan before making any changes. "
          + "Nothing is deleted without your confirmation."
      )
      .font(.callout)
      .foregroundStyle(.secondary)
    }
  }

  private var targetFolderBar: some View {
    GuidedRepairTargetFolderBar(
      targetPath: viewModel.repairTargetFolderPath,
      selectedUnconfiguredProvider: viewModel.selectedUnconfiguredRepairProvider,
      isTargetValid: viewModel.isRepairTargetValid,
      presets: repairTargetPresets,
      onSelectPreset: { preset in
        if let path = preset.path {
          viewModel.repairTargetFolderPath = path
        } else if let provider = preset.provider {
          viewModel.selectedUnconfiguredRepairProvider = provider
        }
      },
      onChooseCustomFolder: {
        pickTargetFolder()
      }
    )
  }

  private var serviceRecoverySection: some View {
    VStack(alignment: .leading, spacing: 12) {
      RepairSectionHeader(
        title: "Service & Sync Recovery",
        symbolName: "arrow.triangle.2.circlepath.circle"
      )
      RepairActionCard(
        descriptor: RepairCardDescriptor(
          title: "Bounce FileProvider",
          symbolName: "arrow.triangle.2.circlepath",
          badgeLabel: "Non-destructive",
          badgeTint: .green,
          appliesTo: "All providers (Google Drive, OneDrive, Dropbox, and iCloud Drive)",
          whenToUse:
            "Use when uploads stall, Finder stops showing sync badges, or FileProvider "
            + "stops seeing new files.",
          detail:
            "Sends SIGTERM to fileproviderd so macOS relaunches it with a fresh FSEvents stream.",
          isHighlighted: highlightedRepairAction == .bounceFileProvider
        ),
        disabled: isRepairBusy
      ) {
        viewModel.planRepair(action: .bounceFileProvider)
      }
      RepairActionCard(
        descriptor: RepairCardDescriptor(
          title: "Restart Provider",
          symbolName: "power.circle",
          badgeLabel: "Non-destructive",
          badgeTint: .green,
          appliesTo: "Third-party provider apps (Google Drive, OneDrive, Dropbox)",
          whenToUse:
            "Use when a cloud app (such as Google Drive, OneDrive, or Dropbox) appears offline "
            + "or its sync engine is unresponsive.",
          detail:
            "Cleanly quits and relaunches \(selectedProviderName) and verifies a "
            + "new process starts.",
          isHighlighted: highlightedRepairAction == .restartProvider
        ),
        disabled: isRepairBusy || isICloudSelectedForRestart,
        onPreview: {
          viewModel.planRepair(
            action: .restartProvider,
            providerID: viewModel.selectedProviderID
          )
        },
        footer: {
          Divider()
          HStack(spacing: 10) {
            Text(verbatim: "Provider:")
              .font(.caption.weight(.medium))
              .foregroundStyle(.secondary)
            Picker("Provider", selection: selectedProviderBinding) {
              ForEach(restartProviderOptions, id: \.id) { provider in
                Text(verbatim: provider.name).tag(provider.id)
              }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: 200, alignment: .leading)
            .disabled(isRepairBusy)
          }
          if isICloudSelectedForRestart {
            Text(
              verbatim:
                "iCloud Drive is built into macOS and has no standalone app to restart. "
                + "Use Bounce FileProvider above instead."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          } else if isSelectedProviderNotConfigured {
            Text(
              verbatim:
                "\(selectedProviderName) is installed, but no folder is mounted in "
                + "~/Library/CloudStorage on this Mac."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          }
        }
      )
    }
  }
}

extension GuidedRepairTabView {
  private var folderActionsSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      RepairSectionHeader(
        title: "Folder & Disk Actions",
        symbolName: "folder.badge.gearshape"
      )
      RepairActionCard(
        descriptor: RepairCardDescriptor(
          title: "Re-trigger Untracked Files",
          symbolName: "arrow.up.doc",
          badgeLabel: "APFS Clone Safe",
          badgeTint: .blue,
          appliesTo: "Subfolders inside ~/Library/CloudStorage (Google Drive, OneDrive, Dropbox)",
          whenToUse:
            "Use when local files in your CloudStorage folder never entered the upload queue.",
          detail:
            "Stages untracked files, APFS copy-on-write clones them back to trigger sync, "
            + "and verifies pickup before cleanup.",
          isHighlighted: highlightedRepairAction == .retriggerUntracked
        ),
        disabled: isFolderRepairDisabled,
        onPreview: {
          viewModel.planRepair(
            action: .retriggerUntracked,
            targetPath: viewModel.repairTargetFolderPath
          )
        },
        footer: {
          Divider()
          Toggle("Keep staging folder after verification", isOn: keepStagingBinding)
            .font(.caption)
            .foregroundStyle(.secondary)
            .disabled(isFolderRepairDisabled)
        }
      )
      RepairActionCard(
        descriptor: RepairCardDescriptor(
          title: "Evict Uploaded Files",
          symbolName: "icloud.and.arrow.down",
          badgeLabel: "Frees Local Disk",
          badgeTint: .teal,
          appliesTo: "Subfolders inside ~/Library/CloudStorage (Google Drive, OneDrive, Dropbox)",
          whenToUse:
            "Use to reclaim SSD space for files that are already verified as uploaded "
            + "in the cloud.",
          detail:
            "Evicts local copies of verified-uploaded files in the target folder while "
            + "keeping cloud copies intact.",
          isHighlighted: highlightedRepairAction == .evictUploaded
        ),
        disabled: isFolderRepairDisabled
      ) {
        viewModel.planRepair(
          action: .evictUploaded,
          targetPath: viewModel.repairTargetFolderPath
        )
      }
    }
  }

  private func pickTargetFolder() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = URL(fileURLWithPath: viewModel.repairTargetFolderPath)
    if panel.runModal() == .OK, let url = panel.url {
      viewModel.repairTargetFolderPath = url.standardizedFileURL.path
    }
  }
}

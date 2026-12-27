// Guided Repair tab and dry-run confirmation sheet for DiagnosticsWindowView.
import AppKit
import CloudVitalsCore
import SwiftUI

/// Tab 3: Guided Repair cards that always preview a dry-run `RepairPlan` before executing.
struct GuidedRepairTabView: View {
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

  private var selectedProviderName: String {
    viewModel.availableProviders.first { $0.id == viewModel.selectedProviderID }?.name
      ?? viewModel.selectedProviderID
  }

  private var isRepairBusy: Bool {
    viewModel.isPlanningRepair || viewModel.isExecutingRepair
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
          RepairOutcomeBanner(outcome: outcome)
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
    HStack(spacing: 10) {
      Image(systemName: "folder")
        .foregroundStyle(.secondary)
      Text(verbatim: "Target folder:")
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
      Text(verbatim: viewModel.selectedFolderPath)
        .font(.callout.monospaced())
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Change...") {
        pickTargetFolder()
      }
      .controlSize(.small)
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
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
          whenToUse:
            "Use when a cloud app (such as Google Drive, OneDrive, or Dropbox) appears offline "
            + "or its sync engine is unresponsive.",
          detail:
            "Cleanly quits and relaunches \(selectedProviderName) and verifies a "
            + "new process starts.",
          isHighlighted: highlightedRepairAction == .restartProvider
        ),
        disabled: isRepairBusy,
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
              ForEach(viewModel.availableProviders, id: \.id) { provider in
                Text(verbatim: provider.name).tag(provider.id)
              }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: 200, alignment: .leading)
            .disabled(isRepairBusy)
          }
        }
      )
    }
  }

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
          whenToUse:
            "Use when local files in your CloudStorage folder never entered the upload queue.",
          detail:
            "Stages untracked files, APFS copy-on-write clones them back to trigger sync, "
            + "and verifies pickup before cleanup.",
          isHighlighted: highlightedRepairAction == .retriggerUntracked
        ),
        disabled: isRepairBusy,
        onPreview: {
          viewModel.planRepair(
            action: .retriggerUntracked,
            targetPath: viewModel.selectedFolderPath
          )
        },
        footer: {
          Divider()
          Toggle("Keep staging folder after verification", isOn: keepStagingBinding)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      )
      RepairActionCard(
        descriptor: RepairCardDescriptor(
          title: "Evict Uploaded Files",
          symbolName: "icloud.and.arrow.down",
          badgeLabel: "Frees Local Disk",
          badgeTint: .teal,
          whenToUse:
            "Use to reclaim SSD space for files that are already verified as uploaded "
            + "in the cloud.",
          detail:
            "Evicts local copies of verified-uploaded files in the target folder while "
            + "keeping cloud copies intact.",
          isHighlighted: highlightedRepairAction == .evictUploaded
        ),
        disabled: isRepairBusy
      ) {
        viewModel.planRepair(
          action: .evictUploaded,
          targetPath: viewModel.selectedFolderPath
        )
      }
    }
  }

  private func pickTargetFolder() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = URL(fileURLWithPath: viewModel.selectedFolderPath)
    if panel.runModal() == .OK, let url = panel.url {
      viewModel.selectedFolderPath = url.standardizedFileURL.path
    }
  }
}

/// Metadata describing one Guided Repair card.
private struct RepairCardDescriptor {
  let title: String
  let symbolName: String
  let badgeLabel: String
  let badgeTint: Color
  let whenToUse: String
  let detail: String
  let isHighlighted: Bool
}

/// Section header with SF Symbol icon and title for Guided Repair groups.
private struct RepairSectionHeader: View {
  let title: String
  let symbolName: String

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: symbolName)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
      Text(verbatim: title)
        .font(.subheadline.weight(.semibold))
    }
  }
}

/// Reusable card for one Guided Repair action with optional footer controls.
private struct RepairActionCard<Footer: View>: View {
  let descriptor: RepairCardDescriptor
  let disabled: Bool
  let onPreview: () -> Void
  let footer: Footer

  init(
    descriptor: RepairCardDescriptor,
    disabled: Bool,
    onPreview: @escaping () -> Void,
    @ViewBuilder footer: () -> Footer
  ) {
    self.descriptor = descriptor
    self.disabled = disabled
    self.onPreview = onPreview
    self.footer = footer()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 10) {
        Image(systemName: descriptor.symbolName)
          .font(.title3)
          .foregroundStyle(descriptor.badgeTint)
          .frame(width: 24)
        Text(verbatim: descriptor.title)
          .font(.subheadline.weight(.semibold))
        RepairPillBadge(label: descriptor.badgeLabel, tint: descriptor.badgeTint)
        if descriptor.isHighlighted {
          RepairPillBadge(label: "Recommended", tint: .accentColor)
        }
        Spacer()
        previewButton
      }
      VStack(alignment: .leading, spacing: 4) {
        (Text("When to use: ").fontWeight(.medium) + Text(verbatim: descriptor.whenToUse))
          .font(.callout)
        Text(verbatim: descriptor.detail)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      footer
    }
    .padding(16)
    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    .overlay {
      if descriptor.isHighlighted {
        RoundedRectangle(cornerRadius: 10)
          .stroke(Color.accentColor.opacity(0.6), lineWidth: 1.5)
      }
    }
  }

  @ViewBuilder
  private var previewButton: some View {
    if descriptor.isHighlighted {
      Button("Preview Plan...", action: onPreview)
        .buttonStyle(.borderedProminent)
        .disabled(disabled)
    } else {
      Button("Preview Plan...", action: onPreview)
        .buttonStyle(.bordered)
        .disabled(disabled)
    }
  }
}

extension RepairActionCard where Footer == EmptyView {
  init(
    descriptor: RepairCardDescriptor,
    disabled: Bool,
    onPreview: @escaping () -> Void
  ) {
    self.init(descriptor: descriptor, disabled: disabled, onPreview: onPreview) {
      EmptyView()
    }
  }
}

/// Compact tinted pill badge used for safety level and recommendation tags.
private struct RepairPillBadge: View {
  let label: String
  let tint: Color

  var body: some View {
    Text(verbatim: label)
      .font(.caption.weight(.semibold))
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
      .background(Capsule().fill(tint.opacity(0.16)))
      .foregroundStyle(tint)
  }
}

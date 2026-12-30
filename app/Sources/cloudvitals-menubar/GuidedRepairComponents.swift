// Target folder bar, section headers, and action cards for Guided Repair.
import CloudVitalsCore
import SwiftUI

/// One target option in Guided Repair's Target folder menu (mounted folder or unconfigured app).
struct RepairTargetPreset: Identifiable, Equatable {
  let id: String
  let name: String
  let path: String?
  let provider: InstalledProviderStatus?
}

/// Two-line CloudStorage target folder selector with preset menu, Finder reveal, and real path.
struct GuidedRepairTargetFolderBar: View {
  let targetPath: String
  let selectedUnconfiguredProvider: InstalledProviderStatus?
  let isTargetValid: Bool
  let presets: [RepairTargetPreset]
  let onSelectPreset: (RepairTargetPreset) -> Void
  let onChooseCustomFolder: () -> Void

  private var normalizedTargetPath: String {
    URL(fileURLWithPath: targetPath).standardizedFileURL.path
  }

  private var activePreset: RepairTargetPreset? {
    if let unconfigured = selectedUnconfiguredProvider {
      return presets.first { $0.id == unconfigured.id }
    }
    return
      presets
      .compactMap { preset -> (RepairTargetPreset, String)? in
        guard let path = preset.path else { return nil }
        guard normalizedTargetPath == path || normalizedTargetPath.hasPrefix(path + "/") else {
          return nil
        }
        return (preset, path)
      }
      .max { $0.1.count < $1.1.count }?.0
  }

  private var menuTitle: String {
    if let unconfigured = selectedUnconfiguredProvider {
      return unconfigured.displayName
    }
    if let preset = activePreset {
      return preset.name
    }
    if isTargetValid {
      let name = URL(fileURLWithPath: normalizedTargetPath).lastPathComponent
      return name.isEmpty ? "CloudStorage Folder" : name
    }
    return "Choose CloudStorage Folder"
  }

  private var isICloudPath: Bool {
    FolderStatusAggregator.isICloudPath(normalizedTargetPath)
      || activePreset?.name == "iCloud Drive"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Text(verbatim: "Target folder:")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
        Menu {
          ForEach(presets) { preset in
            Button {
              onSelectPreset(preset)
            } label: {
              if preset.id == activePreset?.id {
                Label(preset.name, systemImage: "checkmark")
              } else {
                Text(verbatim: preset.name)
              }
            }
          }
          if !presets.isEmpty {
            Divider()
          }
          Button("Choose Custom Folder...") {
            onChooseCustomFolder()
          }
        } label: {
          Label(menuTitle, systemImage: "folder.badge.gearshape")
        }
        if selectedUnconfiguredProvider == nil {
          RevealInFinderIconButton(rootPath: normalizedTargetPath, relativePath: nil)
        }
        Spacer()
      }

      Text(
        verbatim: selectedUnconfiguredProvider != nil
          ? "Not configured"
          : abbreviateHomePath(normalizedTargetPath)
      )
      .font(.caption.monospaced())
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .truncationMode(.middle)
      .textSelection(.enabled)

      if let unconfigured = selectedUnconfiguredProvider {
        Text(
          verbatim:
            "\(unconfigured.displayName) is installed, but no folder is mounted in "
            + "~/Library/CloudStorage yet. Sign in to \(unconfigured.displayName) to "
            + "configure a sync folder."
        )
        .font(.caption)
        .foregroundStyle(.orange)
      } else if !isTargetValid {
        Text(
          verbatim: isICloudPath
            ? "Folder actions only apply to third-party ~/Library/CloudStorage folders. "
              + "iCloud Drive is managed by macOS in ~/Library/Mobile Documents."
            : "Folder actions (Re-trigger and Evict) require a subfolder inside "
              + "~/Library/CloudStorage."
        )
        .font(.caption)
        .foregroundStyle(.orange)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
  }
}

/// Metadata describing one Guided Repair card.
struct RepairCardDescriptor {
  let title: String
  let symbolName: String
  let badgeLabel: String
  let badgeTint: Color
  let appliesTo: String
  let whenToUse: String
  let detail: String
  let isHighlighted: Bool
}

/// Section header with SF Symbol icon and title for Guided Repair groups.
struct RepairSectionHeader: View {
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
struct RepairActionCard<Footer: View>: View {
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
        Text(verbatim: "Applies to: \(descriptor.appliesTo)")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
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
struct RepairPillBadge: View {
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

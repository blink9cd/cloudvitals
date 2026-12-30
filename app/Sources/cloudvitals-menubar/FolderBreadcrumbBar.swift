// Cloud folder preset menu and clickable breadcrumb navigation bar for Folder Monitor.
import CloudVitalsCore
import SwiftUI

/// One cloud folder preset shown in the Folder Monitor dropdown menu.
struct CloudFolderPreset: Identifiable, Equatable {
  let id: String
  let name: String
  let path: String
}

/// One clickable segment in the Folder Monitor breadcrumb trail.
private struct FolderBreadcrumb: Identifiable {
  let id: String
  let label: String
  let path: String
}

/// Top navigation bar for Folder Monitor with cloud presets, clickable breadcrumbs, and Scan button.
struct FolderBreadcrumbBar: View {
  let selectedPath: String
  let cloudStorageRoot: String
  let installedProviders: [InstalledProviderStatus]
  let isInspecting: Bool
  let onSelectPreset: (String) -> Void
  let onNavigatePath: (String) -> Void
  let onChooseCustomFolder: () -> Void
  let onScan: () -> Void
  let onCancelScan: () -> Void

  private var normalizedSelectedPath: String {
    URL(fileURLWithPath: selectedPath).standardizedFileURL.path
  }

  private var normalizedCloudStorageRoot: String {
    URL(fileURLWithPath: cloudStorageRoot).standardizedFileURL.path
  }

  private var presets: [CloudFolderPreset] {
    var items: [CloudFolderPreset] = []
    var seenPaths: Set<String> = []
    for provider in installedProviders {
      guard let folderPath = provider.folderPath else { continue }
      let standardized = URL(fileURLWithPath: folderPath).standardizedFileURL.path
      guard seenPaths.insert(standardized).inserted else { continue }
      items.append(
        CloudFolderPreset(id: provider.id, name: provider.displayName, path: standardized)
      )
    }
    if seenPaths.insert(normalizedCloudStorageRoot).inserted {
      items.append(
        CloudFolderPreset(
          id: "all-cloudstorage",
          name: "All CloudStorage",
          path: normalizedCloudStorageRoot
        )
      )
    }
    return items
  }

  private var activePreset: CloudFolderPreset? {
    presets
      .filter { preset in
        normalizedSelectedPath == preset.path
          || normalizedSelectedPath.hasPrefix(preset.path + "/")
      }
      .max { $0.path.count < $1.path.count }
  }

  private var breadcrumbs: [FolderBreadcrumb] {
    if let root = activePreset {
      var crumbs = [FolderBreadcrumb(id: root.path, label: root.name, path: root.path)]
      guard normalizedSelectedPath != root.path else { return crumbs }
      let suffix = String(normalizedSelectedPath.dropFirst(root.path.count + 1))
      var runningPath = root.path
      for component in suffix.split(separator: "/") {
        runningPath =
          URL(fileURLWithPath: runningPath)
          .appendingPathComponent(String(component))
          .standardizedFileURL.path
        crumbs.append(
          FolderBreadcrumb(id: runningPath, label: String(component), path: runningPath)
        )
      }
      return crumbs
    }
    let url = URL(fileURLWithPath: normalizedSelectedPath)
    let name = url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
    return [FolderBreadcrumb(id: normalizedSelectedPath, label: name, path: normalizedSelectedPath)]
  }

  private var displayedBreadcrumbs: [FolderBreadcrumb] {
    if activePreset != nil {
      return breadcrumbs.count > 1 ? Array(breadcrumbs.dropFirst()) : []
    }
    return breadcrumbs
  }

  private var canNavigateUp: Bool {
    if let root = activePreset {
      return normalizedSelectedPath != root.path
    }
    return normalizedSelectedPath != "/" && normalizedSelectedPath != normalizedCloudStorageRoot
  }

  private var parentFolderPath: String {
    URL(fileURLWithPath: normalizedSelectedPath)
      .deletingLastPathComponent()
      .standardizedFileURL.path
  }

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 10) {
          if canNavigateUp {
            Button {
              onNavigatePath(parentFolderPath)
            } label: {
              Label("Up", systemImage: "chevron.left")
            }
            .help("Open parent folder")
          }

          Menu {
            ForEach(presets) { preset in
              Button {
                onSelectPreset(preset.path)
              } label: {
                if preset.path == activePreset?.path {
                  Label(preset.name, systemImage: "checkmark")
                } else {
                  Text(verbatim: preset.name)
                }
              }
            }
            Divider()
            Button("Choose Custom Folder...") {
              onChooseCustomFolder()
            }
          } label: {
            Label(activePreset?.name ?? "Cloud Folder", systemImage: "folder.badge.gearshape")
          }

          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
              ForEach(Array(displayedBreadcrumbs.enumerated()), id: \.element.id) { index, crumb in
                if activePreset != nil || index > 0 {
                  Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                }
                if index == displayedBreadcrumbs.count - 1 {
                  Text(verbatim: crumb.label)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                } else {
                  Button(crumb.label) {
                    onNavigatePath(crumb.path)
                  }
                  .buttonStyle(.plain)
                  .font(.callout)
                  .foregroundStyle(.secondary)
                }
              }
            }
            .padding(.vertical, 2)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .help(normalizedSelectedPath)
        }

        Text(verbatim: abbreviateHomePath(normalizedSelectedPath))
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if isInspecting {
        HStack(spacing: 6) {
          ProgressView()
            .controlSize(.small)
          Button("Cancel") {
            onCancelScan()
          }
          .buttonStyle(.bordered)
        }
      } else {
        Button("Scan") {
          onScan()
        }
        .buttonStyle(.borderedProminent)
      }
    }
    .padding(10)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
  }
}

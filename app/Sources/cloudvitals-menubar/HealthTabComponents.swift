// Supporting models and row components for the Health diagnostics tab.
import AppKit
import CloudVitalsCore
import SwiftUI

/// Direct remediation action offered on a Health probe card with an active warning or error.
enum ProbeRemediationAction {
  static let fileProvidersSettingsURLString =
    "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
  private static let googleDriveBundleID = "com.google.drivefs"
  private static let googleDriveFallbackAppPath = "/Applications/Google Drive.app"

  case openGuidedRepair(RepairAction, providerID: String?)
  case openFileProvidersSettings
  case openFolderMonitor(path: String?)
  case revealCanceledUploads(String)
  case openGoogleDrive
  case trashCanceledUploads([String])

  static func googleDriveAppURL() -> URL? {
    if let bundleURL = NSWorkspace.shared.urlForApplication(
      withBundleIdentifier: googleDriveBundleID
    ) {
      return bundleURL
    }
    if FileManager.default.fileExists(atPath: googleDriveFallbackAppPath) {
      return URL(fileURLWithPath: googleDriveFallbackAppPath)
    }
    return nil
  }

  var buttonTitle: String {
    switch self {
    case .openGuidedRepair: "Open Guided Repair"
    case .openFileProvidersSettings: "Open File Providers Settings"
    case .openFolderMonitor: "Inspect in Folder Monitor"
    case .revealCanceledUploads: "Reveal in Finder"
    case .openGoogleDrive: "Open Google Drive"
    case .trashCanceledUploads: "Move to Trash..."
    }
  }
}

/// Visual status for a probe card before or after the first diagnostic report completes.
enum ProbeDisplayStatus: Equatable {
  case checking
  case unavailable
  case syncing
  case acknowledged
  case severity(Severity)

  var severity: Severity? {
    if case .severity(let value) = self { return value }
    return nil
  }
}

/// Summary row describing one diagnostic probe in the Health tab.
struct ProbeCardModel: Identifiable {
  let id: String
  let title: String
  let status: ProbeDisplayStatus
  let explanation: String
  let finding: DiagnosticFinding?
  let remediation: ProbeRemediationAction?
  var secondaryRemediation: ProbeRemediationAction?
  var tertiaryRemediation: ProbeRemediationAction?
  let isAcknowledged: Bool

  var isActiveIssue: Bool {
    guard let severity = status.severity else { return false }
    return severity != .ok && !isAcknowledged
  }
}

/// Section header with SF Symbol icon, title, and optional right-aligned status summary pill.
struct HealthSectionHeader: View {
  let title: String
  let symbolName: String
  var summaryLabel: String?
  var summaryTint: Color = .green

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: symbolName)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
      Text(verbatim: title)
        .font(.subheadline.weight(.semibold))
      Spacer()
      if let summaryLabel {
        Text(verbatim: summaryLabel)
          .font(.caption.weight(.semibold))
          .padding(.horizontal, 8)
          .padding(.vertical, 2)
          .background(Capsule().fill(summaryTint.opacity(0.18)))
          .foregroundStyle(summaryTint)
      }
    }
  }
}

/// Row view for a single diagnostic probe inside a grouped section container.
struct ProbeCardRow: View {
  let probe: ProbeCardModel
  let onRemediate: (ProbeRemediationAction) -> Void
  let onAcknowledge: (DiagnosticFinding) -> Void
  let onUndoAcknowledgment: (String) -> Void

  private var displayDetail: String {
    stripTrailingPeriod(probe.explanation)
  }

  private var showActionBar: Bool {
    probe.remediation != nil || probe.secondaryRemediation != nil
      || probe.tertiaryRemediation != nil || probe.finding != nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Text(verbatim: probe.title)
          .font(.subheadline.weight(.semibold))
        Spacer()
        if probe.isAcknowledged {
          Text(verbatim: "Acknowledged")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.secondary.opacity(0.18)))
            .foregroundStyle(.secondary)
        } else {
          StatusBadge(status: probe.status)
        }
      }
      Text(verbatim: displayDetail)
        .font(.caption.italic())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(probe.explanation)
      if showActionBar {
        HStack(spacing: 8) {
          if let remediation = probe.remediation {
            Button(remediation.buttonTitle) {
              onRemediate(remediation)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
          }
          if let secondary = probe.secondaryRemediation {
            Button(secondary.buttonTitle) {
              onRemediate(secondary)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
          if let tertiary = probe.tertiaryRemediation {
            Button(tertiary.buttonTitle) {
              onRemediate(tertiary)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
          if let finding = probe.finding {
            if probe.isAcknowledged {
              Button("Undo") {
                onUndoAcknowledgment(finding.id)
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            } else {
              Button("Acknowledge") {
                onAcknowledge(finding)
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }
          }
        }
        .padding(.top, 2)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
  }
}

/// Compact status badge pill for diagnostic probes.
private struct StatusBadge: View {
  let status: ProbeDisplayStatus

  private var label: String {
    switch status {
    case .checking: "Checking..."
    case .unavailable: "Unavailable"
    case .syncing: "Syncing"
    case .acknowledged: "Acknowledged"
    case .severity(.ok): "OK"
    case .severity(.warning): "Warning"
    case .severity(.error): "Error"
    }
  }

  private var tint: Color {
    switch status {
    case .checking, .unavailable, .acknowledged: .secondary
    case .syncing: .blue
    case .severity(.ok): .green
    case .severity(.warning): .orange
    case .severity(.error): .red
    }
  }

  var body: some View {
    Text(verbatim: label)
      .font(.caption.weight(.semibold))
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
      .background(Capsule().fill(tint.opacity(0.18)))
      .foregroundStyle(tint)
  }
}

/// Full-bleed dimmed scrim with a centered frosted card shown during the initial Health check.
struct HealthInitialLoadingOverlay: View {
  var body: some View {
    ZStack {
      Color.black.opacity(0.35)
        .ignoresSafeArea()
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      VStack(spacing: 12) {
        ProgressView()
          .controlSize(.large)
        Text(verbatim: "Checking Cloud Storage Health...")
          .font(.headline)
        Text(
          verbatim:
            "Inspecting FileProvider domains, sync status, and recent system logs. "
            + "Large libraries can take 10 to 30 seconds; you can switch tabs while it finishes."
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
      }
      .padding(24)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
      .overlay(
        RoundedRectangle(cornerRadius: 12)
          .stroke(Color.primary.opacity(0.18), lineWidth: 1)
      )
      .shadow(color: Color.black.opacity(0.28), radius: 22, y: 10)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Warning banner listing diagnostic probes that timed out or failed during the latest scan.
struct HealthDegradedProbesBanner: View {
  let probes: [String]

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
        Text(verbatim: "Incomplete Diagnostic Scan (\(pluralize(probes.count, "degraded probe")))")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.orange)
      }
      Text(
        verbatim:
          "One or more system probes timed out or failed; OK cards below reflect only completed probes."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      ForEach(probes, id: \.self) { probe in
        Text(verbatim: "• \(probe)")
          .font(.caption.monospaced())
          .foregroundStyle(.primary)
          .textSelection(.enabled)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .stroke(Color.orange.opacity(0.45), lineWidth: 1)
    )
  }
}

/// Collapsible drawer holding acknowledged Health findings with Undo buttons, matching the tray.
struct HealthAcknowledgedSection: View {
  let findings: [DiagnosticFinding]
  let onUndo: (String) -> Void
  @State private var isExpanded = false

  var body: some View {
    DisclosureGroup(isExpanded: $isExpanded) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(findings.enumerated()), id: \.element.id) { index, finding in
          HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: finding.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
              Text(verbatim: stripTrailingPeriod(finding.detail))
                .font(.caption.italic())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(finding.detail)
            }
            Spacer()
            Button("Undo") {
              onUndo(finding.id)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          if index < findings.count - 1 {
            Divider().padding(.leading, 14)
          }
        }
      }
      .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(Color.primary.opacity(0.08), lineWidth: 1)
      )
      .padding(.top, 6)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "checkmark.circle")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.secondary)
        Text(verbatim: "Acknowledged (\(findings.count))")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.secondary)
      }
    }
  }
}

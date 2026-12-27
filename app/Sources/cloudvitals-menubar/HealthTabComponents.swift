// Supporting models and row components for the Health diagnostics tab.
import CloudVitalsCore
import SwiftUI

/// Visual status for a probe card before or after the first diagnostic report completes.
enum ProbeDisplayStatus {
  case checking
  case unavailable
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

  private var showActionBar: Bool {
    probe.remediation != nil || probe.finding != nil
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
        }
        StatusBadge(status: probe.status)
      }
      Text(verbatim: probe.explanation)
        .font(.callout)
        .foregroundStyle(.secondary)
      if showActionBar {
        HStack(spacing: 8) {
          if let remediation = probe.remediation {
            Button(remediation.buttonTitle) {
              onRemediate(remediation)
            }
            .buttonStyle(.borderedProminent)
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
    case .severity(.ok): "OK"
    case .severity(.warning): "Warning"
    case .severity(.error): "Error"
    }
  }

  private var tint: Color {
    switch status {
    case .checking, .unavailable: .secondary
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

// On-demand 3-tab diagnostic window: Health, Folder Monitor, and Guided Repair.
import AppKit
import CloudVitalsCore
import MenubarKitCore
import MenubarKitViews
import SwiftUI

/// Window identifiers registered by `CloudVitalsApp`.
enum DiagnosticsWindowID {
  /// Identifier for the on-demand diagnostics and guided repair window.
  static let main = "diagnostics"
}

/// On-demand SwiftUI window providing Health probes, Folder Monitor, and Guided Repair.
struct DiagnosticsWindowView: View {
  let viewModel: CloudVitalsViewModel

  private var repairSheetPresented: Binding<Bool> {
    Binding(
      get: { viewModel.pendingRepairPlan != nil },
      set: { isPresented in
        if !isPresented {
          viewModel.dismissPendingRepair()
        }
      }
    )
  }

  var body: some View {
    TabView {
      HealthTabView(viewModel: viewModel)
        .tabItem {
          Label("Health", systemImage: "heart.text.square")
        }
      FolderMonitorTabView(viewModel: viewModel)
        .tabItem {
          Label("Folder Monitor", systemImage: "folder.badge.gearshape")
        }
      GuidedRepairTabView(viewModel: viewModel)
        .tabItem {
          Label("Guided Repair", systemImage: "wrench.and.screwdriver")
        }
    }
    .padding(16)
    .frame(minWidth: 720, minHeight: 500)
    .onAppear {
      viewModel.refreshIfNeeded()
    }
    .sheet(isPresented: repairSheetPresented) {
      if let plan = viewModel.pendingRepairPlan {
        RepairConfirmationSheet(
          plan: plan,
          isExecuting: viewModel.isExecutingRepair,
          onCancel: { viewModel.dismissPendingRepair() },
          onConfirm: { viewModel.executePendingRepair() }
        )
      }
    }
  }
}

/// Summary row describing one diagnostic probe in the Health tab.
private struct ProbeCardModel: Identifiable {
  let id: String
  let title: String
  let severity: Severity
  let explanation: String
  let cliCommand: String
  let showOpenFileProvidersSettings: Bool
}

/// Tab 1: Displays diagnostic probes with severity badges, explanations, settings links, and CLI commands.
private struct HealthTabView: View {
  private static let fileProvidersSettingsURLString =
    "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"

  let viewModel: CloudVitalsViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        LightDot(light: viewModel.light)
        Text(verbatim: "FileProvider & Sync Health")
          .font(.headline)
        Spacer()
        Text(verbatim: "Last checked: \(viewModel.lastCheckedText)")
          .font(.caption)
          .foregroundStyle(.secondary)
        Button {
          viewModel.refreshDoctor()
        } label: {
          Label(viewModel.isRefreshing ? "Checking..." : "Refresh", systemImage: "arrow.clockwise")
        }
        .disabled(viewModel.isRefreshing)
      }
      if let refreshError = viewModel.refreshError {
        Text(verbatim: refreshError)
          .font(.caption)
          .foregroundStyle(.red)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(probeCards()) { probe in
            ProbeCardRow(
              probe: probe,
              onCopy: { viewModel.copyToPasteboard(probe.cliCommand) },
              onOpenFileProvidersSettings: openFileProvidersSettings
            )
          }
        }
      }
    }
  }

  private func openFileProvidersSettings() {
    if let url = URL(string: Self.fileProvidersSettingsURLString) {
      NSWorkspace.shared.open(url)
    }
  }

  private func probeCards() -> [ProbeCardModel] {
    let findings = viewModel.report?.findings ?? []
    return [
      fsEventsProbe(in: findings),
      cpuProbe(in: findings),
      extensionProbe(in: findings),
      snapshotProbe(in: findings),
      retryProbe(in: findings),
      providerProbe(in: findings),
    ]
  }

  private func fsEventsProbe(in findings: [DiagnosticFinding]) -> ProbeCardModel {
    let finding = findings.first { $0.code == .staleFSEvents }
    return ProbeCardModel(
      id: "probe-fsevents",
      title: "1. FSEvents & fileproviderd Liveness",
      severity: finding?.severity ?? .ok,
      explanation: finding?.detail
        ?? "fseventsd and fileproviderd process ages are consistent; event delivery is intact.",
      cliCommand: finding?.cliCommand ?? "cloudvitals doctor",
      showOpenFileProvidersSettings: false
    )
  }

  private func cpuProbe(in findings: [DiagnosticFinding]) -> ProbeCardModel {
    let finding = findings.first { $0.code == .highCPU }
    return ProbeCardModel(
      id: "probe-cpu",
      title: "2. FileProvider CPU & Memory Watchdog",
      severity: finding?.severity ?? .ok,
      explanation: finding?.detail
        ?? "fileproviderd and provider extensions are within normal CPU thresholds.",
      cliCommand: finding?.cliCommand ?? "cloudvitals doctor",
      showOpenFileProvidersSettings: false
    )
  }

  private func extensionProbe(in findings: [DiagnosticFinding]) -> ProbeCardModel {
    let finding = findings.first { $0.code == .disabledExtension }
    let defaultCommand = "pluginkit -m -p com.apple.fileprovider-nonui"
    return ProbeCardModel(
      id: "probe-extensions",
      title: "3. FileProvider Extension Registration",
      severity: finding?.severity ?? .ok,
      explanation: finding?.detail
        ?? "All detected third-party FileProvider extensions are enabled in PlugInKit.",
      cliCommand: finding?.cliCommand ?? defaultCommand,
      showOpenFileProvidersSettings: finding != nil
    )
  }

  private func snapshotProbe(in findings: [DiagnosticFinding]) -> ProbeCardModel {
    let finding = findings.first { $0.code == .snapshotDrift }
    return ProbeCardModel(
      id: "probe-snapshot",
      title: "4. FileProvider Snapshot Integrity",
      severity: finding?.severity ?? .ok,
      explanation: finding?.detail
        ?? "No disk <-> FSSnapshot or FSSnapshot <-> FPSnapshot drift reported.",
      cliCommand: finding?.cliCommand
        ?? "cloudvitals doctor --path \(DiagnosticsEngine.posixShellQuote(viewModel.selectedFolderPath))",
      showOpenFileProvidersSettings: false
    )
  }

  private func retryProbe(in findings: [DiagnosticFinding]) -> ProbeCardModel {
    let finding = findings.first { $0.code == .stuckRetry }
    return ProbeCardModel(
      id: "probe-retry",
      title: "5. FileProvider Retry Queue",
      severity: finding?.severity ?? .ok,
      explanation: finding?.detail
        ?? "No wedged retry entries (next:'never' or excludedFromSync) detected.",
      cliCommand: finding?.cliCommand ?? "cloudvitals doctor --json",
      showOpenFileProvidersSettings: false
    )
  }

  private func providerProbe(in findings: [DiagnosticFinding]) -> ProbeCardModel {
    let finding = findings.first {
      $0.code == .providerOffline || $0.code == .providerSyncActive
    }
    return ProbeCardModel(
      id: "probe-provider",
      title: "6. Provider Sync Engine",
      severity: finding?.severity ?? .ok,
      explanation: finding?.detail
        ?? "Provider extensions and sync engine are healthy with no stalled queues.",
      cliCommand: finding?.cliCommand ?? "cloudvitals domains",
      showOpenFileProvidersSettings: false
    )
  }
}

/// Card view for a single diagnostic probe.
private struct ProbeCardRow: View {
  let probe: ProbeCardModel
  let onCopy: () -> Void
  let onOpenFileProvidersSettings: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(verbatim: probe.title)
          .font(.subheadline.weight(.semibold))
        Spacer()
        SeverityBadge(severity: probe.severity)
      }
      Text(verbatim: probe.explanation)
        .font(.callout)
        .foregroundStyle(.secondary)
      if probe.showOpenFileProvidersSettings {
        Button("Open File Providers Settings", action: onOpenFileProvidersSettings)
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
      }
      HStack(spacing: 8) {
        Text(verbatim: probe.cliCommand)
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer()
        Button("Copy", action: onCopy)
          .buttonStyle(.bordered)
          .controlSize(.small)
      }
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
  }
}

/// Compact severity badge pill.
private struct SeverityBadge: View {
  let severity: Severity

  private var label: String {
    switch severity {
    case .ok: "OK"
    case .warning: "Warning"
    case .error: "Error"
    }
  }

  private var tint: Color {
    switch severity {
    case .ok: .green
    case .warning: .orange
    case .error: .red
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

// Settings tab for App & Startup and System Log Inspection preferences.
import CloudVitalsLive
import SwiftUI

/// Tab 4: Clean macOS Settings-style preferences for startup, polling, and log inspection.
struct SettingsTabView: View {
  let viewModel: CloudVitalsViewModel

  private static let refreshOptions: [(label: String, seconds: Int)] = [
    ("30 seconds", 30),
    ("1 minute", 60),
    ("5 minutes", 300),
    ("Manual", 0),
  ]

  private static let logLimitOptions: [Int] = [20, 50, 100, 200]

  private var showMenuBarIconBinding: Binding<Bool> {
    Binding(
      get: { viewModel.showMenuBarIcon },
      set: { viewModel.showMenuBarIcon = $0 }
    )
  }

  private var startAtLoginBinding: Binding<Bool> {
    Binding(
      get: { viewModel.startAtLogin },
      set: { _ in viewModel.toggleStartAtLogin() }
    )
  }

  private var refreshIntervalBinding: Binding<Int> {
    Binding(
      get: { viewModel.refreshIntervalSeconds },
      set: { viewModel.refreshIntervalSeconds = $0 }
    )
  }

  private var logWindowBinding: Binding<String> {
    Binding(
      get: { viewModel.logWindow },
      set: { viewModel.logWindow = $0 }
    )
  }

  private var logLimitBinding: Binding<Int> {
    Binding(
      get: { viewModel.logLimit },
      set: { viewModel.logLimit = $0 }
    )
  }

  private var largestFilesLimitBinding: Binding<Int> {
    Binding(
      get: { viewModel.largestFilesLimit },
      set: { viewModel.largestFilesLimit = $0 }
    )
  }

  private var syncBlockersLimitBinding: Binding<Int> {
    Binding(
      get: { viewModel.syncBlockersLimit },
      set: { viewModel.syncBlockersLimit = $0 }
    )
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        settingsGroup(title: "App & Startup", symbolName: "gearshape") {
          settingsToggleRow(
            title: "Show Menu-Bar Icon",
            subtitle: "Keep CloudVitals accessible from the macOS menu bar.",
            isOn: showMenuBarIconBinding,
            disabled: false
          )
          Divider().padding(.leading, 14)
          VStack(alignment: .leading, spacing: 4) {
            settingsToggleRow(
              title: "Start at Login",
              subtitle: viewModel.isManagedByLaunchAgent
                ? "Controls the CloudVitals LaunchAgent override via launchctl."
                : "Registers CloudVitals as a macOS login item.",
              isOn: startAtLoginBinding,
              disabled: viewModel.isUpdatingLoginItem
            )
            if let loginError = viewModel.loginItemError {
              Text(verbatim: loginError)
                .font(.caption)
                .foregroundStyle(.red)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
          }
          Divider().padding(.leading, 14)
          settingsPickerRow(
            title: "Background Refresh",
            subtitle: "How often CloudVitals re-runs read-only FileProvider diagnostics."
          ) {
            Picker("Background Refresh", selection: refreshIntervalBinding) {
              ForEach(Self.refreshOptions, id: \.seconds) { option in
                Text(verbatim: option.label).tag(option.seconds)
              }
            }
            .labelsHidden()
            .frame(width: 150)
          }
        }

        settingsGroup(title: "System Log Inspection", symbolName: "doc.text.magnifyingglass") {
          settingsPickerRow(
            title: "Lookback Window",
            subtitle: "Time range queried from macOS unified logs for FileProvider errors."
          ) {
            Picker("Lookback Window", selection: logWindowBinding) {
              ForEach(CloudVitalsService.allowedLogWindows, id: \.self) { window in
                Text(verbatim: window).tag(window)
              }
            }
            .labelsHidden()
            .frame(width: 120)
          }
          Divider().padding(.leading, 14)
          settingsPickerRow(
            title: "Max Log Entries",
            subtitle: "Maximum number of unique FileProvider error groups returned per scan."
          ) {
            Picker("Max Log Entries", selection: logLimitBinding) {
              ForEach(Self.logLimitOptions, id: \.self) { limit in
                Text(verbatim: "\(limit)").tag(limit)
              }
            }
            .labelsHidden()
            .frame(width: 120)
          }
        }

        settingsGroup(title: "Folder Monitor", symbolName: "folder") {
          settingsPickerRow(
            title: "Largest Files Shown",
            subtitle: "Number of largest local files displayed in Folder Monitor."
          ) {
            Picker("Largest Files Shown", selection: largestFilesLimitBinding) {
              ForEach(CloudVitalsViewModel.allowedLargestFilesLimits, id: \.self) { limit in
                Text(verbatim: "\(limit)").tag(limit)
              }
            }
            .labelsHidden()
            .frame(width: 120)
          }
          Divider().padding(.leading, 14)
          settingsPickerRow(
            title: "Max Sync Blockers Shown",
            subtitle: "Maximum number of sync-blocking filenames listed per folder scan."
          ) {
            Picker("Max Sync Blockers Shown", selection: syncBlockersLimitBinding) {
              ForEach(CloudVitalsViewModel.allowedSyncBlockersLimits, id: \.self) { limit in
                Text(verbatim: "\(limit)").tag(limit)
              }
            }
            .labelsHidden()
            .frame(width: 120)
          }
        }
      }
      .padding(.trailing, 14)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func settingsGroup<Content: View>(
    title: String,
    symbolName: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HealthSectionHeader(title: title, symbolName: symbolName)
      VStack(alignment: .leading, spacing: 0) {
        content()
      }
      .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.045)))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(Color.primary.opacity(0.10), lineWidth: 1)
      )
    }
  }

  private func settingsToggleRow(
    title: String,
    subtitle: String,
    isOn: Binding<Bool>,
    disabled: Bool
  ) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title)
          .font(.subheadline.weight(.semibold))
        Text(verbatim: subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Toggle(title, isOn: isOn)
        .labelsHidden()
        .toggleStyle(.switch)
        .disabled(disabled)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
  }

  private func settingsPickerRow<Control: View>(
    title: String,
    subtitle: String,
    @ViewBuilder control: () -> Control
  ) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title)
          .font(.subheadline.weight(.semibold))
        Text(verbatim: subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      control()
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
  }
}

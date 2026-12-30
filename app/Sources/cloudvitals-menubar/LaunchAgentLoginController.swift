// Login-item status and toggle controller supporting both LaunchAgent and SMAppService.
import CloudVitalsCore
import CloudVitalsLive
import Darwin
import Foundation
import MenubarKitCore
import ServiceManagement

/// Result of toggling the Start at Login setting.
enum LoginToggleResult: Sendable {
  case updated(Bool)
  case failed(String)
}

/// Manages Start at Login across LaunchAgent-managed installs and standalone app bundles.
struct LaunchAgentLoginController: Sendable {
  static let launchAgentLabel = "local.cloudvitals.menubar"
  private static let launchAgentRelativePath =
    "Library/LaunchAgents/local.cloudvitals.menubar.plist"
  private static let settingsRelativePath =
    "Library/Application Support/cloudvitals/settings.json"
  private static let switchTimeoutSeconds: Double = 30.0

  let runner: any ProcessRunning
  let fileSystem: any FileSystemScanning

  /// Returns whether the user's LaunchAgent plist is installed on disk.
  func launchAgentExists() -> Bool {
    let plistPath = URL(fileURLWithPath: fileSystem.homeDirectory)
      .appendingPathComponent(Self.launchAgentRelativePath)
      .standardizedFileURL.path
    return fileSystem.fileExists(at: plistPath)
  }

  /// Reads the live Start at Login state, returning `nil` if `launchctl print-disabled` fails.
  func readStartAtLoginStatus() -> Bool? {
    guard launchAgentExists() else {
      return SMAppService.mainApp.status == .enabled
    }
    let command = LaunchdOverrides.command(uid: Darwin.getuid())
    guard
      let result = try? runner.run(
        executable: command.executable,
        arguments: command.arguments,
        timeoutSeconds: command.timeoutSeconds
      ),
      result.exitCode == 0,
      !result.timedOut
    else {
      return nil
    }
    let disabled = LaunchdOverrides.parse(Data(result.stdout.utf8))
    return LaunchdOverrides.isOn(Self.launchAgentLabel, in: disabled)
  }

  /// Reads the live Start at Login state from `launchctl print-disabled` or `SMAppService`.
  func readStartAtLogin() -> Bool {
    readStartAtLoginStatus() ?? false
  }

  /// Toggles Start at Login to `desiredState` via `cloudvitals.py --mode enable/disable`
  /// when LaunchAgent-managed, or via `SMAppService.mainApp` when standalone.
  func setStartAtLogin(_ desiredState: Bool) -> LoginToggleResult {
    if launchAgentExists() {
      return toggleViaLaunchAgent(desiredState)
    }
    do {
      if desiredState {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
      let status = SMAppService.mainApp.status
      if desiredState && status == .requiresApproval {
        return .failed(
          "Approval required: allow CloudVitals in System Settings -> General -> Login Items."
        )
      }
      return .updated(status == .enabled)
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  private func toggleViaLaunchAgent(_ desiredState: Bool) -> LoginToggleResult {
    guard let settings = loadLauncherSettings() else {
      return .failed(
        "CloudVitals settings.json is missing or unreadable; re-run cloudvitals.py --mode install."
      )
    }
    let mode = desiredState ? "enable" : "disable"
    do {
      let result = try runner.run(
        executable: settings.python,
        arguments: [settings.script, "--mode", mode],
        timeoutSeconds: Self.switchTimeoutSeconds
      )
      if result.timedOut {
        return .failed("Timed out while switching Start at Login.")
      }
      if result.exitCode == 0 {
        guard let isEnabled = readStartAtLoginStatus() else {
          return .failed("Unable to confirm Start at Login state from launchctl.")
        }
        return .updated(isEnabled)
      }
      let message =
        firstNonEmptyLine(in: result.stdout)
        ?? firstNonEmptyLine(in: result.stderr)
        ?? "Switch exited with status \(result.exitCode)."
      return .failed(message)
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  private func loadLauncherSettings() -> LauncherSettings? {
    let settingsURL = URL(fileURLWithPath: fileSystem.homeDirectory)
      .appendingPathComponent(Self.settingsRelativePath)
    let fileDescriptor = Darwin.open(settingsURL.path, O_RDONLY | O_NOFOLLOW)
    guard fileDescriptor >= 0 else { return nil }
    defer { _ = Darwin.close(fileDescriptor) }

    var fileStat = Darwin.stat()
    guard Darwin.fstat(fileDescriptor, &fileStat) == 0,
      (fileStat.st_mode & S_IFMT) == S_IFREG,
      fileStat.st_size >= 0,
      fileStat.st_size <= Int64(LauncherSettings.maxFileBytes)
    else {
      return nil
    }

    var data = Data()
    let maxBytes = LauncherSettings.maxFileBytes
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer in
        Darwin.read(fileDescriptor, rawBuffer.baseAddress, rawBuffer.count)
      }
      if bytesRead == 0 {
        break
      }
      if bytesRead < 0 {
        if errno == EINTR { continue }
        return nil
      }
      if data.count + bytesRead > maxBytes {
        return nil
      }
      data.append(buffer, count: bytesRead)
    }
    return LauncherSettings.decode(from: data)
  }

  private func firstNonEmptyLine(in text: String) -> String? {
    text
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty }
  }
}

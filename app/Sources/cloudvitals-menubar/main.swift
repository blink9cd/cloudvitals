// CloudVitals macOS menu-bar tray and single on-demand diagnostics window entry point.
import AppKit
import MenubarKitCore
import SwiftUI

/// App delegate owning the shared view model, background polling, and single diagnostics window.
@MainActor
private final class CloudVitalsAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let viewModel = CloudVitalsViewModel()
  private var standaloneDiagnosticsWindow: NSWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    viewModel.onRequestDiagnosticsWindow = { [weak self] in
      self?.openDiagnosticsWindow()
    }
    viewModel.startBackgroundPolling()
    // Keep launchd login startup quiet in the menu bar without an idle Dock icon,
    // and open the Diagnostics window with a Dock icon on interactive launches.
    if !LaunchContext.isLaunchAgent() || !viewModel.showMenuBarIcon {
      openDiagnosticsWindow()
    } else {
      NSApp.setActivationPolicy(.accessory)
    }
  }

  func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    openDiagnosticsWindow()
    return true
  }

  func windowWillClose(_ notification: Notification) {
    guard viewModel.showMenuBarIcon else { return }
    // Defer activation policy demotion until AppKit finishes ordering out the window,
    // otherwise macOS can leave a stale Dock tile behind.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.viewModel.showMenuBarIcon else { return }
      if self.standaloneDiagnosticsWindow?.isVisible != true {
        NSApp.setActivationPolicy(.accessory)
      }
    }
  }

  private func openDiagnosticsWindow() {
    NSApp.setActivationPolicy(.regular)
    if let existing = standaloneDiagnosticsWindow {
      if existing.isMiniaturized {
        existing.deminiaturize(nil)
      }
      existing.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }
    let hosting = NSHostingController(rootView: DiagnosticsWindowView(viewModel: viewModel))
    let window = NSWindow(contentViewController: hosting)
    window.title = "CloudVitals Diagnostics"
    window.setContentSize(NSSize(width: 880, height: 640))
    window.minSize = NSSize(width: 780, height: 560)
    window.center()
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.makeKeyAndOrderFront(nil)
    standaloneDiagnosticsWindow = window
    NSApp.activate(ignoringOtherApps: true)
  }
}

/// CloudVitals SwiftUI application with optional `MenuBarExtra` and delegate-owned window.
struct CloudVitalsApp: App {
  @NSApplicationDelegateAdaptor(CloudVitalsAppDelegate.self) private var delegate

  var body: some Scene {
    let showMenuBarIcon = Binding(
      get: { delegate.viewModel.showMenuBarIcon },
      set: { delegate.viewModel.showMenuBarIcon = $0 }
    )
    MenuBarExtra(isInserted: showMenuBarIcon) {
      MenuBarPopoverView(viewModel: delegate.viewModel)
    } label: {
      CloudVitalsTrayLabel(viewModel: delegate.viewModel)
    }
    .menuBarExtraStyle(.window)
  }
}

/// Observes `CloudVitalsViewModel` so the menu-bar icon redraws on status or count changes.
private struct CloudVitalsTrayLabel: View {
  let viewModel: CloudVitalsViewModel

  var body: some View {
    TrayIconDrawing.labelView(
      light: viewModel.light,
      problemCount: viewModel.problemSplit.count
    )
  }
}

CloudVitalsApp.main()

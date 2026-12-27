// CloudVitals macOS menu-bar tray and single on-demand diagnostics window entry point.
import AppKit
import SwiftUI

/// App delegate owning the shared view model, background polling, and single diagnostics window.
@MainActor
private final class CloudVitalsAppDelegate: NSObject, NSApplicationDelegate {
  let viewModel = CloudVitalsViewModel()
  private var standaloneDiagnosticsWindow: NSWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    if Bundle.main.bundleURL.pathExtension != "app" {
      NSApp.setActivationPolicy(.regular)
    }
    viewModel.onRequestDiagnosticsWindow = { [weak self] in
      self?.openDiagnosticsWindow()
    }
    viewModel.startBackgroundPolling()
    if !viewModel.showMenuBarIcon {
      openDiagnosticsWindow()
    }
  }

  func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    openDiagnosticsWindow()
    return true
  }

  private func openDiagnosticsWindow() {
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

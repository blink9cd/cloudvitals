// CloudVitals macOS menu-bar tray and on-demand diagnostics window entry point.
import AppKit
import MenubarKitViews
import SwiftUI

/// App delegate owning the shared view model, background polling, and reopen window fallback.
@MainActor
private final class CloudVitalsAppDelegate: NSObject, NSApplicationDelegate {
  let viewModel = CloudVitalsViewModel()
  private let menuWindow = StandaloneMenuWindowController()

  func applicationDidFinishLaunching(_ notification: Notification) {
    viewModel.startBackgroundPolling()
  }

  func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag {
      menuWindow.show { MenuBarPopoverView(viewModel: viewModel) }
    }
    return true
  }
}

/// CloudVitals SwiftUI application with window-style `MenuBarExtra` and diagnostics window.
struct CloudVitalsApp: App {
  @NSApplicationDelegateAdaptor(CloudVitalsAppDelegate.self) private var delegate

  var body: some Scene {
    MenuBarExtra {
      MenuBarPopoverView(viewModel: delegate.viewModel)
    } label: {
      CloudVitalsTrayLabel(viewModel: delegate.viewModel)
    }
    .menuBarExtraStyle(.window)

    Window("CloudVitals Diagnostics", id: DiagnosticsWindowID.main) {
      DiagnosticsWindowView(viewModel: delegate.viewModel)
    }
    .defaultSize(width: 760, height: 560)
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

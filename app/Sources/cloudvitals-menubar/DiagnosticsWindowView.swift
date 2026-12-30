// On-demand 4-tab diagnostic window: Health, Folder Monitor, Guided Repair, and Settings.
import CloudVitalsCore
import SwiftUI

/// On-demand SwiftUI window providing Health probes, Folder Monitor, Guided Repair, and Settings.
struct DiagnosticsWindowView: View {
  let viewModel: CloudVitalsViewModel
  @State private var highlightedRepairAction: RepairAction?

  private var selectedTabBinding: Binding<DiagnosticsTab> {
    Binding(
      get: { viewModel.selectedTab },
      set: { viewModel.selectedTab = $0 }
    )
  }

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
    VStack(spacing: 0) {
      headerBar
      Divider()
      ZStack(alignment: .topLeading) {
        HealthTabView(
          viewModel: viewModel,
          onOpenGuidedRepair: { action, providerID in
            if let providerID,
              viewModel.availableProviders.contains(where: { $0.id == providerID })
            {
              viewModel.selectedProviderID = providerID
            }
            highlightedRepairAction = action
            viewModel.selectedTab = .guidedRepair
          },
          onOpenFolderMonitor: {
            highlightedRepairAction = nil
            viewModel.selectedTab = .folderMonitor
          },
          onInspectFolder: { path in
            highlightedRepairAction = nil
            viewModel.openFolderMonitor(path: path)
          }
        )
        .padding(20)
        .opacity(viewModel.selectedTab == .health ? 1 : 0)
        .allowsHitTesting(viewModel.selectedTab == .health)
        .disabled(viewModel.selectedTab != .health)
        .accessibilityHidden(viewModel.selectedTab != .health)

        FolderMonitorTabView(
          viewModel: viewModel,
          onOpenGuidedRepair: { action in
            if viewModel.isPathInsideCloudStorage(viewModel.selectedFolderPath) {
              viewModel.repairTargetFolderPath = viewModel.selectedFolderPath
            }
            highlightedRepairAction = action
            viewModel.selectedTab = .guidedRepair
          }
        )
        .opacity(viewModel.selectedTab == .folderMonitor ? 1 : 0)
        .allowsHitTesting(viewModel.selectedTab == .folderMonitor)
        .disabled(viewModel.selectedTab != .folderMonitor)
        .accessibilityHidden(viewModel.selectedTab != .folderMonitor)

        GuidedRepairTabView(
          viewModel: viewModel,
          highlightedRepairAction: highlightedRepairAction
        )
        .padding(20)
        .opacity(viewModel.selectedTab == .guidedRepair ? 1 : 0)
        .allowsHitTesting(viewModel.selectedTab == .guidedRepair)
        .disabled(viewModel.selectedTab != .guidedRepair)
        .accessibilityHidden(viewModel.selectedTab != .guidedRepair)

        SettingsTabView(viewModel: viewModel)
          .padding(20)
          .opacity(viewModel.selectedTab == .settings ? 1 : 0)
          .allowsHitTesting(viewModel.selectedTab == .settings)
          .disabled(viewModel.selectedTab != .settings)
          .accessibilityHidden(viewModel.selectedTab != .settings)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .frame(minWidth: 780, idealWidth: 880, minHeight: 560, idealHeight: 640)
    .onChange(of: viewModel.selectedTab) { _, newTab in
      if newTab != .guidedRepair {
        highlightedRepairAction = nil
      }
    }
    .onAppear {
      viewModel.refreshIfNeeded()
    }
    .sheet(isPresented: repairSheetPresented) {
      if let plan = viewModel.pendingRepairPlan {
        RepairConfirmationSheet(
          plan: plan,
          isExecuting: viewModel.isExecutingRepair,
          progress: viewModel.repairProgress,
          startedAt: viewModel.repairStartedAt,
          onCancel: { viewModel.dismissPendingRepair() },
          onConfirm: {
            highlightedRepairAction = nil
            viewModel.executePendingRepair()
          }
        )
      }
    }
  }

  private var headerBar: some View {
    HStack(spacing: 16) {
      Picker("Section", selection: selectedTabBinding) {
        ForEach(DiagnosticsTab.allCases) { tab in
          Text(verbatim: tab.rawValue).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: 520)

      Spacer()
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
  }
}

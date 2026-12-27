// On-demand 3-tab diagnostic window: Health, Folder Monitor, and Guided Repair.
import CloudVitalsCore
import SwiftUI

/// Top-level sections in the Diagnostics window.
private enum DiagnosticsTab: String, CaseIterable, Identifiable {
  case health = "Health"
  case folderMonitor = "Folder Monitor"
  case guidedRepair = "Guided Repair"

  var id: String { rawValue }
}

/// On-demand SwiftUI window providing Health probes, Folder Monitor, and Guided Repair.
struct DiagnosticsWindowView: View {
  let viewModel: CloudVitalsViewModel
  @State private var selectedTab: DiagnosticsTab = .health
  @State private var highlightedRepairAction: RepairAction?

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

  private var showMenuBarIconBinding: Binding<Bool> {
    Binding(
      get: { viewModel.showMenuBarIcon },
      set: { viewModel.showMenuBarIcon = $0 }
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
            selectedTab = .guidedRepair
          },
          onOpenFolderMonitor: {
            highlightedRepairAction = nil
            selectedTab = .folderMonitor
          }
        )
        .padding(20)
        .opacity(selectedTab == .health ? 1 : 0)
        .allowsHitTesting(selectedTab == .health)
        .disabled(selectedTab != .health)
        .accessibilityHidden(selectedTab != .health)

        FolderMonitorTabView(
          viewModel: viewModel,
          onOpenGuidedRepair: { action in
            highlightedRepairAction = action
            selectedTab = .guidedRepair
          }
        )
        .opacity(selectedTab == .folderMonitor ? 1 : 0)
        .allowsHitTesting(selectedTab == .folderMonitor)
        .disabled(selectedTab != .folderMonitor)
        .accessibilityHidden(selectedTab != .folderMonitor)

        GuidedRepairTabView(
          viewModel: viewModel,
          highlightedRepairAction: highlightedRepairAction
        )
        .padding(20)
        .opacity(selectedTab == .guidedRepair ? 1 : 0)
        .allowsHitTesting(selectedTab == .guidedRepair)
        .disabled(selectedTab != .guidedRepair)
        .accessibilityHidden(selectedTab != .guidedRepair)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .frame(minWidth: 780, idealWidth: 880, minHeight: 560, idealHeight: 640)
    .onChange(of: selectedTab) { _, newTab in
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
          onCancel: { viewModel.dismissPendingRepair() },
          onConfirm: { viewModel.executePendingRepair() }
        )
      }
    }
  }

  private var headerBar: some View {
    HStack(spacing: 16) {
      Picker("Section", selection: $selectedTab) {
        ForEach(DiagnosticsTab.allCases) { tab in
          Text(verbatim: tab.rawValue).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: 420)

      Spacer()

      HStack(spacing: 6) {
        Text("Menu-Bar Icon")
          .font(.caption)
          .foregroundStyle(.secondary)
        Toggle("Show Menu-Bar Icon", isOn: showMenuBarIconBinding)
          .labelsHidden()
          .toggleStyle(.switch)
          .controlSize(.small)
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
  }
}

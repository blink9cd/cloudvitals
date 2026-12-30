// Readable, parsed, grouped, and filterable display of recent FileProvider log errors.
import CloudVitalsCore
import CloudVitalsLive
import SwiftUI

/// Renders grouped FileProvider log errors with inline lookback, domain, and text filters.
struct FileProviderLogSectionView: View {
  let groupedEntries: [GroupedFileProviderLogEntry]
  let viewModel: CloudVitalsViewModel
  @State private var selectedDomain = "All"
  @State private var searchText = ""

  private var domainOptions: [String] {
    let unique = Set(groupedEntries.map(\.domainLabel)).sorted()
    return ["All"] + unique
  }

  private var filteredEntries: [GroupedFileProviderLogEntry] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return groupedEntries.filter { entry in
      if selectedDomain != "All" && entry.domainLabel != selectedDomain {
        return false
      }
      guard !query.isEmpty else { return true }
      return entry.message.lowercased().contains(query)
        || entry.domainLabel.lowercased().contains(query)
        || entry.process.lowercased().contains(query)
        || entry.rawLine.lowercased().contains(query)
    }
  }

  private var logWindowBinding: Binding<String> {
    Binding(
      get: { viewModel.logWindow },
      set: { viewModel.logWindow = $0 }
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      filterBar
      if filteredEntries.isEmpty {
        Text(
          verbatim: groupedEntries.isEmpty
            ? "No FileProvider errors in the last \(viewModel.logWindow)."
            : "No log errors match the active filter."
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
      } else {
        ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { index, entry in
          GroupedLogEntryRow(entry: entry)
          if index < filteredEntries.count - 1 {
            Divider()
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    .onChange(of: domainOptions) { _, options in
      if !options.contains(selectedDomain) {
        selectedDomain = "All"
      }
    }
  }

  private var filterBar: some View {
    HStack(spacing: 10) {
      Picker("Window", selection: logWindowBinding) {
        ForEach(CloudVitalsService.allowedLogWindows, id: \.self) { window in
          Text(verbatim: window).tag(window)
        }
      }
      .labelsHidden()
      .frame(width: 78)
      .help("Unified log lookback window")

      Picker("Domain", selection: $selectedDomain) {
        ForEach(domainOptions, id: \.self) { domain in
          Text(verbatim: domain).tag(domain)
        }
      }
      .labelsHidden()
      .frame(width: 140)
      .help("Filter by provider or process")

      TextField("Filter errors...", text: $searchText)
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
    }
  }
}

/// One grouped FileProvider log error row with collapsible raw monospace output.
private struct GroupedLogEntryRow: View {
  let entry: GroupedFileProviderLogEntry
  @State private var showRawLine = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(verbatim: entry.domainLabel)
          .font(.caption.weight(.semibold))
          .padding(.horizontal, 8)
          .padding(.vertical, 2)
          .background(Capsule().fill(Color.accentColor.opacity(0.16)))
          .foregroundStyle(Color.accentColor)

        Text(verbatim: entry.process)
          .font(.caption)
          .foregroundStyle(.secondary)

        Spacer()

        if entry.count > 1 {
          Text(verbatim: "x\(entry.count)")
            .font(.caption.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.orange.opacity(0.18)))
            .foregroundStyle(.orange)
        }

        if !entry.latestTimestamp.isEmpty {
          Text(verbatim: entry.latestTimestamp)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
      }

      Text(verbatim: entry.message)
        .font(.callout)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)

      DisclosureGroup("Raw log line", isExpanded: $showRawLine) {
        Text(verbatim: entry.rawLine)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.top, 4)
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
}

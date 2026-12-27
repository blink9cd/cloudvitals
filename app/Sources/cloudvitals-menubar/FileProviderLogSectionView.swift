// Readable, parsed, and grouped display of recent FileProvider log errors.
import CloudVitalsCore
import SwiftUI

/// Renders grouped FileProvider log errors with domain badges, repeat counts, and raw-line disclosure.
struct FileProviderLogSectionView: View {
  let groupedEntries: [GroupedFileProviderLogEntry]

  var body: some View {
    if !groupedEntries.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(Array(groupedEntries.enumerated()), id: \.element.id) { index, entry in
          GroupedLogEntryRow(entry: entry)
          if index < groupedEntries.count - 1 {
            Divider()
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(14)
      .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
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

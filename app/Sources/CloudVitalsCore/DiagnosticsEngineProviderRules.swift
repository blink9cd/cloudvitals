// Provider-specific diagnostic rules for high CPU, disabled extensions, and canceled uploads.
import Foundation

extension DiagnosticsEngine {
  static func highCPUFindings(
    from processes: [ProcessSnapshot],
    domains: [DomainInfo],
    currentUID: UInt32?
  ) -> [DiagnosticFinding] {
    var results: [DiagnosticFinding] = []
    for process in processes {
      guard matchesUserUID(process, currentUID: currentUID) else { continue }
      guard process.cpuPercent >= highCPUWarningThreshold else { continue }
      guard let lastComponent = process.command.split(separator: "/").last else { continue }
      let processName = String(lastComponent)
      let isDaemon = processName == "fileproviderd"
      let isExtension = processName.contains("FileProvider")
      guard isDaemon || isExtension else { continue }

      let severity: Severity = process.cpuPercent >= highCPUErrorThreshold ? .error : .warning
      let cpuText = String(format: "%.1f%%", process.cpuPercent)
      let memText = String(format: "%.1f%%", process.memoryPercent)
      let action: RepairAction = isDaemon ? .bounceFileProvider : .restartProvider
      let cliCommand: String
      let domainID: String?
      if isDaemon {
        cliCommand = "cloudvitals fix --action bounce-fileprovider --yes"
        domainID = nil
      } else {
        let providerID = inferredProviderID(forExtensionProcess: processName)
        cliCommand = "cloudvitals fix --action restart-provider --provider \(providerID) --yes"
        domainID = matchingDomainID(forExtension: process, providerID: providerID, in: domains)
      }

      results.append(
        DiagnosticFinding(
          id: "high-cpu-\(processName.lowercased())-\(process.pid)",
          code: .highCPU, severity: severity,
          title: "High CPU usage in \(processName) (\(cpuText))",
          detail:
            "\(processName) (PID \(process.pid)) is consuming \(cpuText) CPU and \(memText) memory.",
          domainID: domainID, recommendedAction: action, cliCommand: cliCommand
        )
      )
    }
    return results
  }

  private static func matchingDomainID(
    forExtension process: ProcessSnapshot,
    providerID: String,
    in domains: [DomainInfo]
  ) -> String? {
    if let byPID = domains.first(where: { $0.extensionPID == process.pid }) {
      return byPID.id
    }
    let needles: [String]
    switch providerID {
    case "google-drive": needles = ["drivefs", "google"]
    case "onedrive": needles = ["onedrive"]
    case "dropbox": needles = ["dropbox"]
    default: return nil
    }
    return domains.first { domain in
      let combined = "\(domain.id) \(domain.displayName)".lowercased()
      return needles.contains { combined.contains($0) }
    }?.id
  }

  private static func inferredProviderID(forExtensionProcess processName: String) -> String {
    switch processName {
    case "DFSFileProviderExtension": return "google-drive"
    case "OneDriveFileProvider": return "onedrive"
    case "DropboxFileProvider": return "dropbox"
    default: return "<provider>"
    }
  }

  static func disabledExtensionFindings(
    from extensions: [ExtensionStatus]
  ) -> [DiagnosticFinding] {
    extensions.compactMap { ext in
      guard !ext.isEnabled && !ext.id.hasPrefix("com.apple.") else { return nil }
      return DiagnosticFinding(
        id: "disabled-extension-\(ext.id)",
        code: .disabledExtension,
        severity: .warning,
        title: "Disabled FileProvider extension: \(ext.id)",
        detail:
          "Extension \(ext.id) is disabled. macOS updates can toggle extensions off under "
          + "System Settings -> General -> Login Items & Extensions -> File Providers.",
        domainID: ext.id,
        cliCommand: "pluginkit -e use -i \(posixShellQuote(ext.id))"
      )
    }
  }

  static func canceledUploadsFinding(
    from summary: CanceledUploadsSummary?,
    domains: [DomainInfo]
  ) -> DiagnosticFinding? {
    guard let summary, !summary.items.isEmpty else { return nil }
    let count = summary.items.count
    let sizeText = CLIFormatter.formatBytes(summary.totalBytes)
    let itemWord = count == 1 ? "leftover canceled upload" : "leftover canceled uploads"
    let sampleNames = summary.items.prefix(3).map(\.fileName).joined(separator: ", ")
    let overflow = count > 3 ? " (and \(count - 3) more)" : ""
    let subjectVerb = count == 1 ? "it is" : "they are"
    let objectPronoun = count == 1 ? "it" : "them"
    let detail =
      "\(count) \(itemWord) (\(sizeText)) in DriveFS/canceled_uploads: "
      + "\(sampleNames)\(overflow). Verify \(subjectVerb) safely backed up, "
      + "then clean \(objectPronoun) up to reclaim space and dismiss the Drive notification."
    let matchedDomainID = domains.first { domain in
      let combined = "\(domain.id) \(domain.displayName)".lowercased()
      return ["drivefs", "google"].contains { combined.contains($0) }
    }?.id
    return DiagnosticFinding(
      id: "canceled-uploads",
      code: .canceledUploads,
      severity: .warning,
      title: "Google Drive canceled uploads found",
      detail: detail,
      domainID: matchedDomainID,
      cliCommand: "cloudvitals doctor --provider google-drive"
    )
  }
}

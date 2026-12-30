import CloudVitalsCore
import CloudVitalsLive
import Darwin
import Foundation

/// Entry point for the `cloudvitals` command-line tool.
private enum CloudVitalsCLI {
  private static let exitSuccess: Int32 = 0
  private static let exitFailure: Int32 = 1
  private static let exitUsageError: Int32 = 2

  static func main() -> Int32 {
    let rawProgram = CommandLine.arguments.first ?? "cloudvitals"
    let programName = URL(fileURLWithPath: rawProgram).lastPathComponent
    let arguments = Array(CommandLine.arguments.dropFirst())

    let wantsJSON = arguments.contains("--json")
    switch CLIRouter.parse(arguments: arguments) {
    case .failure(let error):
      emitError(error.message, json: wantsJSON)
      return exitUsageError
    case .success(let command):
      return dispatch(command, programName: programName)
    }
  }

  private static func dispatch(_ command: CLICommand, programName: String) -> Int32 {
    let service = CloudVitalsService()
    let wantsJSON = commandWantsJSON(command)
    do {
      switch command {
      case .help(let topic):
        print(CLIRouter.helpText(programName: programName, topic: topic))
        return exitSuccess
      case .domains(let json):
        return try runDomains(service: service, json: json)
      case .doctor(let path, let providerID, let json):
        return try runDoctor(service: service, path: path, providerID: providerID, json: json)
      case .status(let path, let watch, let intervalSeconds, let json):
        return try runStatus(
          service: service,
          path: path,
          watch: watch,
          intervalSeconds: intervalSeconds,
          json: json
        )
      case .lint(let path, let json):
        return try runLint(service: service, path: path, json: json)
      case .fix(let request, let dryRun, let json):
        return try runFix(service: service, request: request, dryRun: dryRun, json: json)
      }
    } catch let repairError as RepairError {
      emitError("Repair validation error: \(repairError.localizedDescription)", json: wantsJSON)
      return exitUsageError
    } catch {
      emitError("Error: \(error.localizedDescription)", json: wantsJSON)
      return exitFailure
    }
  }

  private static func commandWantsJSON(_ command: CLICommand) -> Bool {
    switch command {
    case .help:
      return false
    case .domains(let json),
      .doctor(_, _, let json),
      .status(_, _, _, let json),
      .lint(_, let json),
      .fix(_, _, let json):
      return json
    }
  }

  private static func runDomains(service: CloudVitalsService, json: Bool) throws -> Int32 {
    let domains = try service.listDomains()
    print(CLIFormatter.renderDomains(domains, json: json))
    return exitSuccess
  }

  private static func runDoctor(
    service: CloudVitalsService,
    path: String?,
    providerID: String?,
    json: Bool
  ) throws -> Int32 {
    let report = try service.runDoctor(path: path, providerID: providerID)
    print(CLIFormatter.renderDiagnosticReport(report, json: json))
    return report.overallSeverity == .ok ? exitSuccess : exitFailure
  }

  private static func runStatus(
    service: CloudVitalsService,
    path: String,
    watch: Bool,
    intervalSeconds: Int,
    json: Bool
  ) throws -> Int32 {
    if !watch {
      let report = try service.inspectFolder(path: path)
      print(CLIFormatter.renderFolderStatus(report, json: json))
      return (report.untrackedCount == 0 && report.errorCount == 0) ? exitSuccess : exitFailure
    }

    while true {
      let report = try service.inspectFolder(path: path)
      if json {
        print(CLIFormatter.encodeCompactJSON(report))
      } else {
        print("--- \(ISO8601DateFormatter().string(from: service.clock.now())) ---")
        print(CLIFormatter.renderFolderStatus(report, json: false))
      }
      fflush(stdout)
      service.clock.sleep(seconds: Double(intervalSeconds))
    }
  }

  private static func runLint(
    service: CloudVitalsService,
    path: String,
    json: Bool
  ) throws -> Int32 {
    let expandedPath = service.resolvedPath(for: path)
    let blockers = try service.lintFolder(path: path)
    print(CLIFormatter.renderSyncBlockers(blockers, rootPath: expandedPath, json: json))
    let hasActiveBlockers = blockers.contains { !$0.isCrossPlatformOnly }
    return hasActiveBlockers ? exitFailure : exitSuccess
  }

  private static func runFix(
    service: CloudVitalsService,
    request: RepairRequest,
    dryRun: Bool,
    json: Bool
  ) throws -> Int32 {
    let plan = try service.planRepair(request: request)
    let outcome = service.executeRepair(plan: plan, dryRun: dryRun)
    print(CLIFormatter.renderRepairOutcome(outcome, json: json))
    return outcome.status == .failed ? exitFailure : exitSuccess
  }

  private static func emitError(_ message: String, json: Bool) {
    if json {
      writeStderr("\(CLIFormatter.encodeErrorJSON(message))\n")
    } else {
      writeStderr("\(message)\n")
    }
  }

  private static func writeStderr(_ text: String) {
    FileHandle.standardError.write(Data(text.utf8))
  }
}

Darwin.exit(CloudVitalsCLI.main())

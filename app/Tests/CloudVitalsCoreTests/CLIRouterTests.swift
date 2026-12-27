import CloudVitalsCore
import Foundation
import Testing

@Test func parseHelpAndTopLevelErrors() {
  #expect(CLIRouter.parse(arguments: []) == .success(.help(topic: nil)))
  #expect(CLIRouter.parse(arguments: ["--help"]) == .success(.help(topic: nil)))
  #expect(CLIRouter.parse(arguments: ["-h"]) == .success(.help(topic: nil)))
  #expect(CLIRouter.parse(arguments: ["help"]) == .success(.help(topic: nil)))
  #expect(
    CLIRouter.parse(arguments: ["help", "doctor"])
      == .failure(.positionalArgumentNotAllowed("doctor"))
  )

  #expect(CLIRouter.parse(arguments: ["domains", "--help"]) == .success(.help(topic: "domains")))
  #expect(CLIRouter.parse(arguments: ["doctor", "-h"]) == .success(.help(topic: "doctor")))
  #expect(CLIRouter.parse(arguments: ["status", "--help"]) == .success(.help(topic: "status")))
  #expect(CLIRouter.parse(arguments: ["fix", "-h"]) == .success(.help(topic: "fix")))
  #expect(CLIRouter.parse(arguments: ["unknown"]) == .failure(.unknownCommand("unknown")))
}

@Test func parseDomainsAndDoctorOptions() {
  #expect(CLIRouter.parse(arguments: ["domains"]) == .success(.domains(json: false)))
  #expect(CLIRouter.parse(arguments: ["domains", "--json"]) == .success(.domains(json: true)))
  #expect(CLIRouter.parse(arguments: ["domains", "--bad"]) == .failure(.unknownOption("--bad")))
  #expect(
    CLIRouter.parse(arguments: ["domains", "extra"])
      == .failure(.positionalArgumentNotAllowed("extra"))
  )

  #expect(
    CLIRouter.parse(arguments: ["doctor"])
      == .success(.doctor(path: nil, providerID: nil, json: false))
  )
  #expect(
    CLIRouter.parse(arguments: [
      "doctor", "--path", "/Volumes/Test/Drive", "--provider", "google-drive", "--json",
    ])
      == .success(.doctor(path: "/Volumes/Test/Drive", providerID: "google-drive", json: true))
  )
  #expect(CLIRouter.parse(arguments: ["doctor", "--path"]) == .failure(.missingValue("--path")))
  #expect(
    CLIRouter.parse(arguments: ["doctor", "--path", "--json"]) == .failure(.missingValue("--path"))
  )
  #expect(
    CLIRouter.parse(arguments: ["doctor", "--provider"]) == .failure(.missingValue("--provider"))
  )
  #expect(
    CLIRouter.parse(arguments: ["doctor", "--unknown"]) == .failure(.unknownOption("--unknown"))
  )
  #expect(
    CLIRouter.parse(arguments: ["doctor", "pos"]) == .failure(.positionalArgumentNotAllowed("pos"))
  )
}

@Test func parseStatusOptionsAndValidation() {
  #expect(CLIRouter.parse(arguments: ["status"]) == .failure(.missingRequiredOption("--path")))
  #expect(
    CLIRouter.parse(arguments: ["status", "--path", "/Volumes/Test/Drive"])
      == .success(
        .status(
          path: "/Volumes/Test/Drive",
          watch: false,
          intervalSeconds: CLIRouter.defaultWatchIntervalSeconds,
          json: false
        )
      )
  )
  #expect(
    CLIRouter.parse(arguments: [
      "status", "--path", "/Volumes/Test/Drive", "--watch", "--interval", "12", "--json",
    ])
      == .success(
        .status(path: "/Volumes/Test/Drive", watch: true, intervalSeconds: 12, json: true)
      )
  )
  #expect(CLIRouter.parse(arguments: ["status", "--path"]) == .failure(.missingValue("--path")))
  #expect(
    CLIRouter.parse(arguments: ["status", "--path", "/Volumes/Test/Drive", "--interval"])
      == .failure(.missingValue("--interval"))
  )
  #expect(
    CLIRouter.parse(arguments: ["status", "--path", "/Volumes/Test/Drive", "--interval", "0"])
      == .failure(.invalidValue(option: "--interval", value: "0"))
  )
  #expect(
    CLIRouter.parse(arguments: ["status", "--path", "/Volumes/Test/Drive", "--interval", "abc"])
      == .failure(.invalidValue(option: "--interval", value: "abc"))
  )
  #expect(CLIRouter.parse(arguments: ["status", "--bogus"]) == .failure(.unknownOption("--bogus")))
  #expect(
    CLIRouter.parse(arguments: ["status", "pos"]) == .failure(.positionalArgumentNotAllowed("pos"))
  )
}

@Test func parseFixSafetyDefaults() {
  #expect(CLIRouter.parse(arguments: ["fix"]) == .failure(.missingRequiredOption("--action")))
  #expect(CLIRouter.parse(arguments: ["fix", "--action"]) == .failure(.missingValue("--action")))
  #expect(
    CLIRouter.parse(arguments: ["fix", "--action", "nope"])
      == .failure(.invalidValue(option: "--action", value: "nope"))
  )
  let bounce = RepairRequest(action: .bounceFileProvider)
  #expect(
    CLIRouter.parse(arguments: ["fix", "--action", "bounce-fileprovider"])
      == .success(.fix(request: bounce, dryRun: true, json: false))
  )
  #expect(
    CLIRouter.parse(arguments: ["fix", "--action", "bounce-fileprovider", "--yes", "--json"])
      == .success(.fix(request: bounce, dryRun: false, json: true))
  )
  #expect(
    CLIRouter.parse(arguments: ["fix", "--action", "bounce-fileprovider", "--yes", "--dry-run"])
      == .success(.fix(request: bounce, dryRun: true, json: false))
  )
}

@Test func parseFixActionRequirementsAndErrors() {
  #expect(
    CLIRouter.parse(arguments: ["fix", "--action", "retrigger-untracked"])
      == .failure(.missingRequiredOption("--path"))
  )
  #expect(
    CLIRouter.parse(arguments: [
      "fix", "--action", "retrigger-untracked", "--path", "/Volumes/Test/Drive", "--keep-staging",
    ])
      == .success(
        .fix(
          request: RepairRequest(
            action: .retriggerUntracked,
            targetPath: "/Volumes/Test/Drive",
            keepStaging: true
          ),
          dryRun: true,
          json: false
        )
      )
  )
  #expect(
    CLIRouter.parse(arguments: ["fix", "--action", "restart-provider"])
      == .failure(.missingRequiredOption("--provider"))
  )
  #expect(
    CLIRouter.parse(arguments: [
      "fix", "--action", "restart-provider", "--provider", "google-drive", "--yes",
    ])
      == .success(
        .fix(
          request: RepairRequest(action: .restartProvider, providerID: "google-drive"),
          dryRun: false,
          json: false
        )
      )
  )
  #expect(CLIRouter.parse(arguments: ["fix", "--path"]) == .failure(.missingValue("--path")))
  #expect(
    CLIRouter.parse(arguments: ["fix", "--provider"]) == .failure(.missingValue("--provider"))
  )
  #expect(CLIRouter.parse(arguments: ["fix", "--bad"]) == .failure(.unknownOption("--bad")))
  #expect(
    CLIRouter.parse(arguments: ["fix", "pos"]) == .failure(.positionalArgumentNotAllowed("pos"))
  )
}

@Test func parseErrorMessagesAndHelpTopics() {
  #expect(CLIParseError.unknownCommand("foo").message.contains("foo"))
  #expect(CLIParseError.unknownOption("--foo").message.contains("--foo"))
  #expect(CLIParseError.missingValue("--path").message.contains("--path"))
  #expect(CLIParseError.missingRequiredOption("--action").message.contains("--action"))
  #expect(
    CLIParseError.invalidValue(option: "--interval", value: "0").message.contains("--interval")
  )
  #expect(CLIParseError.positionalArgumentNotAllowed("bar").message.contains("bar"))

  let mainHelp = CLIRouter.helpText(programName: "cv-renamed")
  #expect(mainHelp.contains("cv-renamed"))
  #expect(mainHelp.contains("\(CLIRouter.defaultWatchIntervalSeconds)"))
  #expect(mainHelp.contains("Prerequisites & Safety:"))
  #expect(CLIRouter.helpText(programName: "cv-renamed", topic: "domains").contains("domains"))
  #expect(CLIRouter.helpText(programName: "cv-renamed", topic: "doctor").contains("--provider"))
  #expect(
    CLIRouter.helpText(programName: "cv-renamed", topic: "status")
      .contains("\(CLIRouter.defaultWatchIntervalSeconds)")
  )
  #expect(CLIRouter.helpText(programName: "cv-renamed", topic: "fix").contains("--dry-run"))
  #expect(CLIRouter.helpText(programName: "cv-renamed", topic: "unknown") == mainHelp)
}

@Test func formatterRendersDomainsAndJSONFallback() throws {
  #expect(CLIFormatter.encodeJSON(Double.nan) == "{}")
  #expect(CLIFormatter.renderDomains([], json: false).contains("No FileProvider domains"))

  let online = DomainInfo(
    id: "com.example.online",
    displayName: "Online Drive",
    mountPath: "/Volumes/Test/Online",
    extensionPID: 4242,
    fsEventUUID: "UUID-ABCD",
    fsEventStreamID: 77
  )
  let offline = DomainInfo(
    id: "com.example.offline",
    displayName: "Offline Drive",
    mountPath: "/Volumes/Test/Offline"
  )
  let json = CLIFormatter.renderDomains([online], json: true)
  #expect(try JSONDecoder().decode([DomainInfo].self, from: Data(json.utf8)) == [online])

  let text = CLIFormatter.renderDomains([online, offline], json: false)
  #expect(text.contains("PID 4242"))
  #expect(text.contains("UUID-ABCD"))
  #expect(text.contains("offline"))
}

@Test func formatterRendersDiagnosticReports() throws {
  let finding = DiagnosticFinding(
    id: "f1",
    code: .staleFSEvents,
    severity: .error,
    title: "Stale FSEvents",
    detail: "Restart required.",
    domainID: "com.example.online",
    recommendedAction: .bounceFileProvider,
    cliCommand: "cloudvitals fix --action bounce-fileprovider --yes"
  )
  let report = DiagnosticReport(
    overallSeverity: .error,
    domains: [],
    findings: [finding],
    transferProgress: TransferProgress(completedBytes: 1_536, totalBytes: 3_072, activeJobCount: 2),
    driveState: DriveEngineState(
      operationQueueSize: 5,
      allDownloads: 1,
      changeIDsUpToDate: false,
      largestLocalChangeID: 99,
      fetchingChanges: true,
      recentErrors: ["ZE sample error"]
    )
  )
  let json = CLIFormatter.renderDiagnosticReport(report, json: true)
  #expect(try JSONDecoder().decode(DiagnosticReport.self, from: Data(json.utf8)) == report)

  let text = CLIFormatter.renderDiagnosticReport(report, json: false)
  #expect(text.contains("ERROR"))
  #expect(text.contains("bounce-fileprovider"))
  #expect(text.contains("ZE sample error"))

  let minimal = DiagnosticReport(overallSeverity: .ok, domains: [], findings: [])
  let minimalText = CLIFormatter.renderDiagnosticReport(minimal, json: false)
  #expect(minimalText.contains("OK"))
  #expect(minimalText.contains("No findings"))
}

@Test func formatterRendersFolderStatus() throws {
  let subfolder = SubfolderSummary(
    name: "Photos",
    uploadedCount: 10,
    uploadingCount: 1,
    untrackedCount: 2,
    excludedCount: 0,
    errorCount: 1,
    totalBytes: 2_097_152,
    untrackedBytes: 512
  )
  let report = FolderSyncReport(
    rootPath: "/Volumes/Test/Drive",
    totalFiles: 14,
    uploadedCount: 10,
    uploadingCount: 1,
    untrackedCount: 2,
    excludedCount: 0,
    errorCount: 1,
    totalBytes: 2_147_483_648,
    untrackedBytes: 512,
    subfolders: [subfolder],
    sampleUntrackedPaths: ["Photos/a.jpg"],
    sampleErrorPaths: ["Photos/b.jpg"],
    transferProgress: TransferProgress(completedBytes: 1_024, totalBytes: 2_048, activeJobCount: 1)
  )
  let json = CLIFormatter.renderFolderStatus(report, json: true)
  #expect(try JSONDecoder().decode(FolderSyncReport.self, from: Data(json.utf8)) == report)

  let text = CLIFormatter.renderFolderStatus(report, json: false)
  #expect(text.contains("Photos/a.jpg"))
  #expect(text.contains("Photos/b.jpg"))
  #expect(text.contains("GB"))

  let empty = FolderSyncReport(
    rootPath: "/Volumes/Test/Empty",
    totalFiles: 0,
    uploadedCount: 0,
    uploadingCount: 0,
    untrackedCount: 0,
    excludedCount: 0,
    errorCount: 0,
    totalBytes: 0,
    untrackedBytes: 0,
    subfolders: [],
    sampleUntrackedPaths: [],
    sampleErrorPaths: []
  )
  #expect(CLIFormatter.renderFolderStatus(empty, json: false).contains("0 B"))
}

@Test func formatterRendersRepairOutcome() throws {
  let plan = RepairPlan(
    request: RepairRequest(action: .retriggerUntracked, targetPath: "/Volumes/Test/Drive"),
    steps: [
      RepairStep(id: "s1", summary: "Stage", detail: "Move files to staging."),
      RepairStep(id: "s2", summary: "Clone", detail: "Clone files back."),
    ],
    affectedPaths: ["/Volumes/Test/Drive/a.txt"],
    stagingPath: "/Volumes/Test/Staging"
  )
  let outcome = RepairOutcome(
    status: .failed,
    plan: plan,
    executedSteps: ["s1"],
    verificationMessage: "Upload did not start in time.",
    preservedStagingPath: "/Volumes/Test/Staging"
  )
  let json = CLIFormatter.renderRepairOutcome(outcome, json: true)
  #expect(try JSONDecoder().decode(RepairOutcome.self, from: Data(json.utf8)) == outcome)

  let text = CLIFormatter.renderRepairOutcome(outcome, json: false)
  #expect(text.contains("FAILED"))
  #expect(text.contains("[ran]"))
  #expect(text.contains("[planned]"))
  #expect(text.contains("/Volumes/Test/Staging"))

  let preview = RepairOutcome(
    status: .previewed,
    plan: RepairPlan(request: RepairRequest(action: .bounceFileProvider), steps: []),
    verificationMessage: "Dry-run preview only."
  )
  #expect(CLIFormatter.renderRepairOutcome(preview, json: false).contains("PREVIEWED"))
}

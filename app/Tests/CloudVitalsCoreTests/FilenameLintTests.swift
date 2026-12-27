import CloudVitalsCore
import Foundation
import Testing

private func lintEntry(_ path: String, isDir: Bool = false) -> FileSyncMetadata {
  FileSyncMetadata(
    relativePath: path,
    isDirectory: isDir,
    fileSize: isDir ? 0 : 64,
    isUploaded: false,
    isUploading: false,
    isExcludedFromSync: false
  )
}

@Test func filenameLintDetectsAllBlockerKinds() {
  let longComponent = String(repeating: "a", count: 256)
  let longPath =
    "deep/"
    + Array(repeating: String(repeating: "x", count: 80), count: 6).joined(separator: "/")
    + ".txt"
  let entries = [
    lintEntry("clean/document.pdf"),
    lintEntry("bad/report:2026?.txt"),
    lintEntry("trailing /file.txt"),
    lintEntry("folder/dotname.", isDir: true),
    lintEntry(longPath),
    lintEntry("bytes/\(longComponent)"),
    lintEntry("photos/._IMG_0001.JPG"),
  ]

  let blockers = FilenameLint.scan(entries: entries)
  #expect(blockers.count == 6)

  let illegal = blockers.first { $0.relativePath == "bad/report:2026?.txt" }
  #expect(illegal?.kind == .illegalCharacter)
  #expect(illegal?.id == "illegalCharacter:bad/report:2026?.txt")

  let trailingSpace = blockers.first { $0.relativePath == "trailing " }
  #expect(trailingSpace?.kind == .trailingWhitespaceOrDot)

  let trailingDot = blockers.first { $0.relativePath == "folder/dotname." }
  #expect(trailingDot?.kind == .trailingWhitespaceOrDot)

  let tooLongPath = blockers.first { $0.relativePath == longPath }
  #expect(tooLongPath?.kind == .pathTooLong)

  let tooLongComp = blockers.first { $0.relativePath == "bytes/\(longComponent)" }
  #expect(tooLongComp?.kind == .pathTooLong)

  let appleDouble = blockers.first { $0.relativePath == "photos/._IMG_0001.JPG" }
  #expect(appleDouble?.kind == .appleDoubleMetadata)
}

@Test func filenameLintSupportsCustomMaxPathLengthAndIgnoresCleanEntries() {
  let entries = [
    lintEntry("./ok/notes.txt"),
    lintEntry("../parent/ok.txt"),
  ]
  #expect(FilenameLint.scan(entries: entries).isEmpty)
  let strict = FilenameLint.scan(entries: [lintEntry("./ok/notes.txt")], maxPathLength: 5)
  #expect(strict.count == 1)
  #expect(strict[0].kind == .pathTooLong)
}

@Test func folderStatusAggregatorPopulatesSyncBlockers() {
  let entries = [
    lintEntry("Docs/good.txt"),
    lintEntry("Docs/._good.txt"),
  ]
  let report = FolderStatusAggregator.aggregate(
    rootPath: "/Volumes/Test/Drive",
    entries: entries
  )
  #expect(report.syncBlockers.count == 1)
  #expect(report.syncBlockers[0].kind == .appleDoubleMetadata)

  let rendered = CLIFormatter.renderFolderStatus(report, json: false)
  #expect(rendered.contains("Sync Blockers (1):"))
  #expect(rendered.contains("Docs/._good.txt"))
}

@Test func cliRouterParsesLintAndEvictUploadedOptions() {
  #expect(CLIRouter.parse(arguments: ["lint", "--help"]) == .success(.help(topic: "lint")))
  #expect(CLIRouter.parse(arguments: ["lint"]) == .failure(.missingRequiredOption("--path")))
  #expect(CLIRouter.parse(arguments: ["lint", "--path"]) == .failure(.missingValue("--path")))
  #expect(
    CLIRouter.parse(arguments: ["lint", "--path", "/Volumes/Test/Drive"])
      == .success(.lint(path: "/Volumes/Test/Drive", json: false))
  )
  #expect(
    CLIRouter.parse(arguments: ["lint", "--path", "/Volumes/Test/Drive", "--json"])
      == .success(.lint(path: "/Volumes/Test/Drive", json: true))
  )
  #expect(CLIRouter.parse(arguments: ["lint", "--bad"]) == .failure(.unknownOption("--bad")))
  #expect(
    CLIRouter.parse(arguments: ["lint", "pos"]) == .failure(.positionalArgumentNotAllowed("pos"))
  )

  #expect(
    CLIRouter.parse(arguments: ["fix", "--action", "evict-uploaded"])
      == .failure(.missingRequiredOption("--path"))
  )
  #expect(
    CLIRouter.parse(arguments: [
      "fix", "--action", "evict-uploaded", "--path", "/Volumes/Test/Drive",
    ])
      == .success(
        .fix(
          request: RepairRequest(action: .evictUploaded, targetPath: "/Volumes/Test/Drive"),
          dryRun: true,
          json: false
        )
      )
  )
  #expect(
    CLIRouter.parse(arguments: [
      "fix", "--action", "evict-uploaded", "--path", "/Volumes/Test/Drive", "--yes", "--json",
    ])
      == .success(
        .fix(
          request: RepairRequest(action: .evictUploaded, targetPath: "/Volumes/Test/Drive"),
          dryRun: false,
          json: true
        )
      )
  )
}

@Test func cliFormatterRendersSyncBlockersAndUpdatedHelp() {
  let clean = CLIFormatter.renderSyncBlockers([], rootPath: "/Volumes/Test/Drive", json: false)
  #expect(clean.contains("No sync-blocking filenames found"))

  let blocker = SyncBlocker(
    relativePath: "bad/name?.txt",
    kind: .illegalCharacter,
    detail: "Contains illegal character(s): ?"
  )
  let blockers = [blocker]
  let text = CLIFormatter.renderSyncBlockers(blockers, rootPath: "/Volumes/Test/Drive", json: false)
  #expect(text.contains("Sync Blockers in /Volumes/Test/Drive (1):"))
  #expect(text.contains("[illegalCharacter] bad/name?.txt"))

  let json = CLIFormatter.renderSyncBlockers(blockers, rootPath: "/Volumes/Test/Drive", json: true)
  #expect(json.contains("\"illegalCharacter\""))
  #expect(json.contains("\"bad\\/name?.txt\"") || json.contains("\"bad/name?.txt\""))

  let mainHelp = CLIRouter.helpText(programName: "cv")
  #expect(mainHelp.contains("lint"))
  let lintHelp = CLIRouter.helpText(programName: "cv", topic: "lint")
  #expect(lintHelp.contains("cv lint --path <dir> [--json]"))
  let fixHelp = CLIRouter.helpText(programName: "cv", topic: "fix")
  #expect(fixHelp.contains("evict-uploaded"))
}

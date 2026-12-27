import CloudVitalsCore
import Testing

@Test func parseAndGroupEmptyAndBlankLinesReturnsEmpty() {
  #expect(FileProviderLogParser.parseAndGroup([]).isEmpty)
  #expect(FileProviderLogParser.parseAndGroup(["", "   ", "\t"]).isEmpty)
}

@Test func parseAndGroupExtractsCompactLogFieldsAndDomains() {
  let lines = [
    "2026-12-27 00:53:09.886 E  fileproviderd[17187:14ecdc64] [com.apple.FileProvider:default] "
      + "[ERROR] TCC access check failed for domain com.microsoft.OneDrive.FileProvider/N{35}r "
      + "error: NSError: Cocoa 257 \"<private>\"",
    "2026-12-27 00:54:12.104 E  fileproviderd[17187:14ecdc65] [com.google.drivefs.fpext:sync] "
      + "[ERROR] Failed to enumerate changes",
    "2026-12-27 00:55:01.000 E  bird[812:a1b2] [com.apple.CloudDocs.iCloudDriveFileProvider:sync] "
      + "Container fetch timed out",
    "2026-12-27 00:55:30.250 E  CustomSyncHelper[999:c3d4] [com.example.sync:core] "
      + "Transient socket reset",
    "2026-12-27 00:56:00.001 E  fileproviderd[17187:14ecdc66] [com.apple.FileProvider:default] "
      + "Generic daemon warning",
  ]

  let grouped = FileProviderLogParser.parseAndGroup(lines)
  #expect(grouped.count == 5)

  #expect(grouped[0].latestTimestamp == "00:53:09")
  #expect(grouped[0].process == "fileproviderd")
  #expect(grouped[0].domainLabel == "OneDrive")
  #expect(
    grouped[0].message
      == "TCC access check failed for domain com.microsoft.OneDrive.FileProvider/N{35}r "
      + "error: NSError: Cocoa 257 \"<private>\""
  )
  #expect(grouped[0].count == 1)
  #expect(grouped[0].rawLine == lines[0])

  #expect(grouped[1].latestTimestamp == "00:54:12")
  #expect(grouped[1].process == "fileproviderd")
  #expect(grouped[1].domainLabel == "Google Drive")
  #expect(grouped[1].message == "Failed to enumerate changes")

  #expect(grouped[2].latestTimestamp == "00:55:01")
  #expect(grouped[2].process == "bird")
  #expect(grouped[2].domainLabel == "iCloud Drive")
  #expect(grouped[2].message == "Container fetch timed out")

  #expect(grouped[3].domainLabel == "CustomSyncHelper")
  #expect(grouped[3].process == "CustomSyncHelper")

  #expect(grouped[4].domainLabel == "FileProvider")
  #expect(grouped[4].process == "fileproviderd")
}

@Test func parseAndGroupCollapsesRepeatedIdenticalErrorsWithLatestTimestamp() {
  let first =
    "2026-12-27 00:53:09.886 E  fileproviderd[17187:14ecdc64] [com.apple.FileProvider:default] "
    + "[ERROR] TCC access check failed for domain com.microsoft.OneDrive.FileProvider/N{35}r"
  let other =
    "2026-12-27 00:54:00.100 E  fileproviderd[17187:14ecdc65] [com.google.drivefs.fpext:default] "
    + "[ERROR] Auth token expired"
  let second =
    "2026-12-27 00:56:48.999 E  fileproviderd[17187:14ecdc99] [com.apple.FileProvider:default] "
    + "[ERROR] TCC access check failed for domain com.microsoft.OneDrive.FileProvider/N{35}r"

  let grouped = FileProviderLogParser.parseAndGroup([first, other, second])
  #expect(grouped.count == 2)

  #expect(grouped[0].domainLabel == "OneDrive")
  #expect(grouped[0].count == 2)
  #expect(grouped[0].latestTimestamp == "00:56:48")
  #expect(grouped[0].rawLine == second)

  #expect(grouped[1].domainLabel == "Google Drive")
  #expect(grouped[1].count == 1)
  #expect(grouped[1].latestTimestamp == "00:54:00")
}

@Test func parseAndGroupHandlesUnparseableAndHeaderlessFallbackLines() {
  let rawLine = "Unexpected plain error line without timestamp"
  let noSubsystemLine =
    "2026-12-27 01:02:03.456 E  fileproviderd[100:200] [ERROR] Direct message without subsystem"
  let grouped = FileProviderLogParser.parseAndGroup([rawLine, rawLine, noSubsystemLine])

  #expect(grouped.count == 2)
  #expect(grouped[0].latestTimestamp == "")
  #expect(grouped[0].process == "log")
  #expect(grouped[0].domainLabel == "FileProvider")
  #expect(grouped[0].message == rawLine)
  #expect(grouped[0].count == 2)
  #expect(grouped[0].rawLine == rawLine)

  #expect(grouped[1].latestTimestamp == "01:02:03")
  #expect(grouped[1].process == "fileproviderd")
  #expect(grouped[1].domainLabel == "FileProvider")
  #expect(grouped[1].message == "Direct message without subsystem")
  #expect(grouped[1].count == 1)
}

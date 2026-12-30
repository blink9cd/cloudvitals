// Unit tests for CloudVitalsCore LauncherSettings validation and ProviderMatcher helpers.
import CloudVitalsCore
import Foundation
import Testing

private struct StubAdapter: ProviderAdapter {
  let providerID: String
  let displayName: String
  let applicationName: String
  let extensionProcessName: String

  func readEngineState() throws -> DriveEngineState? { nil }
}

private let sampleAdapters: [any ProviderAdapter] = [
  StubAdapter(
    providerID: "google-drive",
    displayName: "Google Drive",
    applicationName: "Google Drive",
    extensionProcessName: "DFSFileProviderExtension"
  ),
  StubAdapter(
    providerID: "onedrive",
    displayName: "OneDrive",
    applicationName: "OneDrive",
    extensionProcessName: "OneDriveFileProvider"
  ),
  StubAdapter(
    providerID: "dropbox",
    displayName: "Dropbox",
    applicationName: "Dropbox",
    extensionProcessName: "DropboxFileProvider"
  ),
]

@Test func launcherSettingsDecodesValidPayloadAndRejectsMalformedOrOversizedInputs() {
  let validJSON = Data(
    #"{"format": 1, "python": "/usr/bin/python3", "script": "/opt/cloudvitals/cloudvitals.py"}"#
      .utf8
  )
  let decoded = LauncherSettings.decode(from: validJSON)
  #expect(
    decoded
      == LauncherSettings(
        python: "/usr/bin/python3",
        script: "/opt/cloudvitals/cloudvitals.py"
      )
  )

  let invalidPayloads: [Data] = [
    Data(#"{"format": 2, "python": "/usr/bin/python3", "script": "/opt/a.py"}"#.utf8),
    Data(#"{"python": "/usr/bin/python3", "script": "/opt/a.py"}"#.utf8),
    Data(#"{"format": 1, "python": "python3", "script": "/opt/a.py"}"#.utf8),
    Data(#"{"format": 1, "python": "/usr/bin/python3", "script": "relative/a.py"}"#.utf8),
    Data(#"{"format": 1, "python": "/usr/bin/py\u0000thon", "script": "/opt/a.py"}"#.utf8),
    Data(#"{"format": 1, "python": "/usr/bin/python3", "script": "/opt/a\u0000.py"}"#.utf8),
    Data("not json".utf8),
    Data(repeating: 0x20, count: LauncherSettings.maxFileBytes + 1),
  ]
  for payload in invalidPayloads {
    #expect(LauncherSettings.decode(from: payload) == nil)
  }
}

@Test func providerMatcherBuildsNeedles() {
  let googleNeedles = ProviderMatcher.matchNeedles(
    forProviderID: "google-drive",
    adapters: sampleAdapters
  )
  #expect(googleNeedles.contains("google-drive"))
  #expect(googleNeedles.contains("google drive"))
  #expect(googleNeedles.contains("googledrive"))
  #expect(googleNeedles.contains("dfsfileproviderextension"))
  #expect(googleNeedles.contains("drivefs"))

  let dropboxNeedles = ProviderMatcher.matchNeedles(
    forProviderID: "dropbox",
    adapters: sampleAdapters
  )
  #expect(dropboxNeedles.contains("getdropbox"))

  #expect(
    ProviderMatcher.matchNeedles(forProviderID: "custom-cloud", adapters: sampleAdapters)
      == ["custom-cloud"]
  )
  #expect(ProviderMatcher.matchNeedles(forProviderID: "", adapters: sampleAdapters).isEmpty)
}

@Test func providerMatcherResolvesProviderIDs() {
  #expect(
    ProviderMatcher.matchProviderID(
      in: "com.google.drivefs.fpext/personal",
      adapters: sampleAdapters
    ) == "google-drive"
  )
  #expect(
    ProviderMatcher.matchProviderID(
      in: "com.getdropbox.dropbox.fileprovider",
      adapters: sampleAdapters
    ) == "dropbox"
  )
  #expect(
    ProviderMatcher.matchProviderID(
      in: "OneDriveFileProvider crashed",
      adapters: sampleAdapters
    ) == "onedrive"
  )
  #expect(ProviderMatcher.matchProviderID(in: "", adapters: sampleAdapters) == nil)
  #expect(ProviderMatcher.matchProviderID(in: "unknown-vendor", adapters: sampleAdapters) == nil)

  #expect(
    ProviderMatcher.matchProviderID(
      inCandidates: ["", "unmatched", "My Google Drive Mount"],
      adapters: sampleAdapters
    ) == "google-drive"
  )
  #expect(
    ProviderMatcher.matchProviderID(
      inCandidates: ["", "unmatched"],
      adapters: sampleAdapters
    ) == nil
  )
}

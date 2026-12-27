import CloudVitalsCore
import Foundation
import Testing

@Test func mergeMatchesObfuscatedMountPathAndPreservesLiveMetadata() {
  let driveDomain = DomainInfo(
    id: "com.google.drivefs.fpext",
    displayName: "Google Drive",
    mountPath: "<FPFS>/G{28}l.com",
    extensionPID: 43_927,
    fsEventUUID: "A1B2C3D4-E5F6-4A7B-8C9D-0123456789AB",
    fsEventStreamID: 173_173_622
  )
  let mountPaths = [
    "/Volumes/Test/Library/CloudStorage/GoogleDrive-work/",
    "/Volumes/Test/Library/CloudStorage/Box-Offline",
  ]

  let merged = DomainMerger.merge(dumpDomains: [driveDomain], mountPaths: mountPaths)
  #expect(
    merged == [
      DomainInfo(
        id: "com.google.drivefs.fpext",
        displayName: "Google Drive",
        mountPath: "/Volumes/Test/Library/CloudStorage/GoogleDrive-work",
        extensionPID: 43_927,
        fsEventUUID: "A1B2C3D4-E5F6-4A7B-8C9D-0123456789AB",
        fsEventStreamID: 173_173_622
      ),
      DomainInfo(
        id: "Box-Offline",
        displayName: "Box-Offline",
        mountPath: "/Volumes/Test/Library/CloudStorage/Box-Offline"
      ),
    ]
  )
}

@Test func mergeMatchesEmptyAndCompactDisplayNamePrefixes() {
  let dumpDomains = [
    DomainInfo(
      id: "com.microsoft.OneDrive.FileProvider",
      displayName: "OneDrive",
      mountPath: "",
      extensionPID: 12_345
    ),
    DomainInfo(
      id: "com.dropbox.fileprovider",
      displayName: "Dropbox",
      mountPath: "<FPFS>/D{6}",
      extensionPID: 23_456
    ),
  ]
  let mountPaths = [
    "/Volumes/Test/Library/CloudStorage/OneDrive-Personal",
    "/Volumes/Test/Library/CloudStorage/Dropbox",
  ]

  let merged = DomainMerger.merge(dumpDomains: dumpDomains, mountPaths: mountPaths)
  #expect(
    merged == [
      DomainInfo(
        id: "com.microsoft.OneDrive.FileProvider",
        displayName: "OneDrive",
        mountPath: "/Volumes/Test/Library/CloudStorage/OneDrive-Personal",
        extensionPID: 12_345
      ),
      DomainInfo(
        id: "com.dropbox.fileprovider",
        displayName: "Dropbox",
        mountPath: "/Volumes/Test/Library/CloudStorage/Dropbox",
        extensionPID: 23_456
      ),
    ]
  )
}

@Test func mergeExactMountPriorityAndUnmatchedEdgeCases() {
  let dumpDomains = [
    DomainInfo(
      id: "com.google.drivefs.fpext.first",
      displayName: "Google Drive",
      mountPath: "<FPFS>/first",
      extensionPID: 100
    ),
    DomainInfo(
      id: "com.google.drivefs.fpext.second",
      displayName: "Google Drive",
      mountPath: "/Volumes/Test/Library/CloudStorage/GoogleDrive-second/",
      extensionPID: 200
    ),
    DomainInfo(
      id: "com.example.unmatched",
      displayName: "NoMountProvider",
      mountPath: "<FPFS>/none",
      extensionPID: 300
    ),
    DomainInfo(
      id: "com.example.blankname",
      displayName: "---",
      mountPath: "",
      extensionPID: 400
    ),
  ]
  let mountPaths = [
    "",
    "/Volumes/Test/Library/CloudStorage/GoogleDrive-second",
    "/Volumes/Test/Library/CloudStorage/GoogleDrive-first",
    "/Volumes/Test/Library/CloudStorage/GoogleDrive-first",
  ]

  let merged = DomainMerger.merge(dumpDomains: dumpDomains, mountPaths: mountPaths)
  #expect(merged.count == 4)
  #expect(merged[0].mountPath == "/Volumes/Test/Library/CloudStorage/GoogleDrive-first")
  #expect(merged[0].extensionPID == 100)
  #expect(merged[1].mountPath == "/Volumes/Test/Library/CloudStorage/GoogleDrive-second/")
  #expect(merged[1].extensionPID == 200)
  #expect(merged[2].mountPath == "<FPFS>/none")
  #expect(merged[3].mountPath == "")
}

// Unit tests for LiveFileSystemScanner progress callbacks and cooperative scan cancellation.
import CloudVitalsCore
import CloudVitalsLive
import Foundation
import Testing

private final class ScanProgressBox: @unchecked Sendable {
  var updates: [FolderScanProgress] = []
  func append(_ value: FolderScanProgress) { updates.append(value) }
}

@Test func liveScannerReportsProgressAndRespectsCooperativeStop() throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("cloudvitals-scan-progress-\(UUID().uuidString)")
  let sub = root.appendingPathComponent("Subfolder")
  try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  for idx in 0..<102 {
    try Data("a".utf8).write(to: sub.appendingPathComponent("file-\(idx).txt"))
  }

  let scanner = LiveFileSystemScanner(homeDirectory: root.path)
  let box = ScanProgressBox()
  let entries = try scanner.scanFolder(
    at: root.path,
    onProgress: { box.append($0) },
    shouldStop: { false }
  )
  #expect(entries.count == 103)
  #expect(box.updates.count >= 3)
  #expect(box.updates.last?.filesScanned == 102)
  #expect(box.updates.last?.foldersScanned == 1)
  #expect(LiveFileSystemError.scanStopped.localizedDescription.contains("stopped"))

  #expect(throws: LiveFileSystemError.scanStopped) {
    _ = try scanner.scanFolder(
      at: root.path,
      onProgress: nil,
      shouldStop: { true }
    )
  }
}

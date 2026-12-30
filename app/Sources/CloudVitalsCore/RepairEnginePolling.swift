// Polling, domain wake-up, and rollback helpers for RepairEngine execution.
import Foundation

extension RepairEngine {
  /// Lightly reads mounted CloudStorage root metadata so macOS demand-launches FileProvider extensions.
  func wakeCloudStorageDomains() {
    guard let mounts = try? fileSystem.listDomainMounts() else { return }
    for mount in mounts {
      _ = try? fileSystem.itemMetadata(at: mount)
    }
  }

  func rollbackMovedItems(_ pairs: [(source: String, staged: String)]) -> [String] {
    var stranded: [String] = []
    for pair in pairs.reversed() {
      do {
        try fileSystem.moveItem(from: pair.staged, to: pair.source)
      } catch {
        stranded.append(pair.staged)
      }
    }
    return stranded
  }

  func quitProvider(adapter: any ProviderAdapter, oldPIDs: Set<Int32>) throws {
    let quitResult = try runner.run(
      executable: "/usr/bin/osascript",
      arguments: [
        "-e", "on run argv",
        "-e", "tell application (item 1 of argv) to quit",
        "-e", "end run",
        "--",
        adapter.applicationName,
      ],
      timeoutSeconds: Self.commandTimeoutSeconds
    )
    let pidsToSignal: Set<Int32>
    if quitResult.exitCode == 0 && !quitResult.timedOut {
      pidsToSignal = try pollProviderExit(adapter: adapter, oldPIDs: oldPIDs)
    } else {
      pidsToSignal = oldPIDs
    }
    let positivePIDs = pidsToSignal.filter { $0 > 0 }
    guard !positivePIDs.isEmpty else { return }
    for pid in positivePIDs.sorted() {
      try processes.sendSignal(Self.sigterm, to: pid)
    }
    _ = try pollProviderExit(adapter: adapter, oldPIDs: positivePIDs)
  }

  func pollProviderExit(
    adapter: any ProviderAdapter,
    oldPIDs: Set<Int32>
  ) throws -> Set<Int32> {
    guard !oldPIDs.isEmpty else { return [] }
    var remaining = oldPIDs
    for _ in 0..<pollAttempts {
      clock.sleep(seconds: pollIntervalSeconds)
      let alive = Set(try matchingProviderProcesses(for: adapter).map(\.pid))
      remaining = oldPIDs.intersection(alive)
      if remaining.isEmpty {
        return []
      }
    }
    return remaining
  }

  func pollDaemonRespawn(excluding oldPID: Int32) throws -> Int32? {
    for _ in 0..<pollAttempts {
      clock.sleep(seconds: pollIntervalSeconds)
      if let daemon = findDaemon(in: try processes.listProcesses()), daemon.pid != oldPID {
        return daemon.pid
      }
    }
    return nil
  }

  func pollProviderRestart(
    adapter: any ProviderAdapter,
    excluding oldPIDs: Set<Int32>
  ) throws -> Int32? {
    for _ in 0..<pollAttempts {
      clock.sleep(seconds: pollIntervalSeconds)
      if let fresh = try matchingProviderProcesses(for: adapter)
        .first(where: { !oldPIDs.contains($0.pid) })
      {
        return fresh.pid
      }
    }
    return nil
  }

  func pollUploadStarted(samplePaths: [String]) throws -> Bool {
    for _ in 0..<pollAttempts {
      clock.sleep(seconds: pollIntervalSeconds)
      let allActive = try samplePaths.allSatisfy { path in
        let meta = try fileSystem.itemMetadata(at: path)
        return meta.isUploading || meta.isUploaded
      }
      if allActive { return true }
    }
    return false
  }
}

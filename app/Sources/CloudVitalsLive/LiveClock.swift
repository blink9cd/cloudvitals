import CloudVitalsCore
import Foundation

/// Live wall-clock and sleep implementation backed by `Foundation.Date` and `Thread.sleep`.
public struct LiveClock: ClockProviding {
  /// Creates a live clock provider.
  public init() {}

  /// Returns the current wall-clock timestamp.
  public func now() -> Date {
    Date()
  }

  /// Sleeps the current thread for `seconds` (no-op when `seconds <= 0`).
  public func sleep(seconds: Double) {
    guard seconds > 0 else { return }
    Thread.sleep(forTimeInterval: seconds)
  }
}

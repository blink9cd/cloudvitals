import Foundation

/// Validated `settings.json` payload written by `cloudvitals.py --mode install`.
public struct LauncherSettings: Sendable, Equatable {
  /// Expected schema format version for `settings.json`.
  public static let expectedFormat = 1
  /// Maximum accepted file size in bytes when loading `settings.json` (64 KiB).
  public static let maxFileBytes = 64 * 1024

  private struct RawPayload: Decodable {
    let format: Int
    let python: String
    let script: String
  }

  /// Absolute path to the Python interpreter recorded during installation.
  public let python: String
  /// Absolute path to `cloudvitals.py` recorded during installation.
  public let script: String

  /// Creates validated launcher settings.
  public init(python: String, script: String) {
    self.python = python
    self.script = script
  }

  /// Decodes and validates a `settings.json` payload, returning `nil` if invalid or oversized.
  public static func decode(from data: Data) -> LauncherSettings? {
    guard data.count <= maxFileBytes,
      let raw = try? JSONDecoder().decode(RawPayload.self, from: data),
      raw.format == expectedFormat,
      isValidAbsolutePath(raw.python),
      isValidAbsolutePath(raw.script)
    else {
      return nil
    }
    return LauncherSettings(python: raw.python, script: raw.script)
  }

  private static func isValidAbsolutePath(_ value: String) -> Bool {
    value.hasPrefix("/") && !value.contains("\0")
  }
}

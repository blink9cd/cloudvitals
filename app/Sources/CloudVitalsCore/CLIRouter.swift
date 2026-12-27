import Foundation

/// Parsed CLI command ready for execution by the `cloudvitals` binary.
public enum CLICommand: Sendable, Equatable {
  /// Prints usage text, optionally scoped to a subcommand topic.
  case help(topic: String?)
  /// Lists discovered FileProvider domains under `~/Library/CloudStorage`.
  case domains(json: Bool)
  /// Runs read-only diagnostic probes.
  case doctor(path: String?, providerID: String?, json: Bool)
  /// Inspects per-folder cloud synchronization status.
  case status(path: String, watch: Bool, intervalSeconds: Int, json: Bool)
  /// Scans a folder for filenames and paths that block cloud synchronization.
  case lint(path: String, json: Bool)
  /// Plans or executes a safe repair action (`dryRun == true` unless `--yes` is passed).
  case fix(request: RepairRequest, dryRun: Bool, json: Bool)
}

/// Structured error returned when CLI arguments fail named-option validation.
public enum CLIParseError: Error, Sendable, Equatable {
  /// Unrecognized subcommand name.
  case unknownCommand(String)
  /// Unrecognized flag or option name.
  case unknownOption(String)
  /// Option expects a value that was omitted or followed by another option.
  case missingValue(String)
  /// Subcommand requires an option that was not provided.
  case missingRequiredOption(String)
  /// Option received a value that failed validation.
  case invalidValue(option: String, value: String)
  /// Positional argument was supplied where only named options are accepted.
  case positionalArgumentNotAllowed(String)
  /// Option is not valid for the selected subcommand action.
  case unsupportedOption(option: String, forAction: String)

  /// Actionable human-readable error message.
  public var message: String {
    switch self {
    case .unknownCommand(let command):
      return "Unknown command '\(command)'. Run with --help to see available commands."
    case .unknownOption(let option):
      return "Unknown option '\(option)'. Run with --help to see supported options."
    case .missingValue(let option):
      return "Option '\(option)' requires a value."
    case .missingRequiredOption(let option):
      return "Missing required option '\(option)'."
    case .invalidValue(let option, let value):
      return "Invalid value '\(value)' for option '\(option)'."
    case .positionalArgumentNotAllowed(let argument):
      return "Positional argument '\(argument)' is not allowed; use named options instead."
    case .unsupportedOption(let option, let action):
      return "Option '\(option)' is not supported for action '\(action)'."
    }
  }
}

/// Named-option parser and self-documenting help generator for the `cloudvitals` CLI.
public enum CLIRouter {
  /// Default polling interval in seconds for `status --watch`.
  public static let defaultWatchIntervalSeconds: Int = 5

  /// Parses CLI arguments (excluding `argv[0]`) into a typed `CLICommand`.
  public static func parse(arguments: [String]) -> Result<CLICommand, CLIParseError> {
    guard let command = arguments.first else {
      return .success(.help(topic: nil))
    }
    let rest = Array(arguments.dropFirst())
    if command == "--help" || command == "-h" {
      return .success(.help(topic: nil))
    }
    if command == "help" {
      if let extra = rest.first {
        return .failure(.positionalArgumentNotAllowed(extra))
      }
      return .success(.help(topic: nil))
    }

    switch command {
    case "domains":
      return parseIfHelp(topic: command, rest: rest) ?? parseDomains(rest)
    case "doctor":
      return parseIfHelp(topic: command, rest: rest) ?? parseDoctor(rest)
    case "status":
      return parseIfHelp(topic: command, rest: rest) ?? parseStatus(rest)
    case "lint":
      return parseIfHelp(topic: command, rest: rest) ?? parseLint(rest)
    case "fix":
      return parseIfHelp(topic: command, rest: rest) ?? parseFix(rest)
    default:
      return .failure(.unknownCommand(command))
    }
  }

  private static func parseIfHelp(
    topic: String,
    rest: [String]
  ) -> Result<CLICommand, CLIParseError>? {
    if rest.contains("--help") || rest.contains("-h") {
      return .success(.help(topic: topic))
    }
    return nil
  }

  private static func parseDomains(_ args: [String]) -> Result<CLICommand, CLIParseError> {
    var json = false
    for arg in args {
      if arg == "--json" {
        json = true
      } else {
        return .failure(unexpectedArgumentError(arg))
      }
    }
    return .success(.domains(json: json))
  }

  private static func parseDoctor(_ args: [String]) -> Result<CLICommand, CLIParseError> {
    var path: String?
    var providerID: String?
    var json = false
    var index = 0
    while index < args.count {
      let arg = args[index]
      switch arg {
      case "--path":
        if let error = readInto(arg, args: args, index: &index, assign: { path = $0 }) {
          return .failure(error)
        }
      case "--provider":
        if let error = readInto(arg, args: args, index: &index, assign: { providerID = $0 }) {
          return .failure(error)
        }
      case "--json":
        json = true
      default:
        return .failure(unexpectedArgumentError(arg))
      }
      index += 1
    }
    return .success(.doctor(path: path, providerID: providerID, json: json))
  }

  private static func parseStatus(_ args: [String]) -> Result<CLICommand, CLIParseError> {
    var options = StatusOptions()
    var index = 0
    while index < args.count {
      if let error = applyStatusOption(args[index], args: args, index: &index, options: &options) {
        return .failure(error)
      }
      index += 1
    }
    guard let requiredPath = options.path else {
      return .failure(.missingRequiredOption("--path"))
    }
    return .success(
      .status(
        path: requiredPath,
        watch: options.watch,
        intervalSeconds: options.intervalSeconds,
        json: options.json
      )
    )
  }

  private static func parseLint(_ args: [String]) -> Result<CLICommand, CLIParseError> {
    var path: String?
    var json = false
    var index = 0
    while index < args.count {
      let arg = args[index]
      switch arg {
      case "--path":
        if let error = readInto(arg, args: args, index: &index, assign: { path = $0 }) {
          return .failure(error)
        }
      case "--json":
        json = true
      default:
        return .failure(unexpectedArgumentError(arg))
      }
      index += 1
    }
    guard let requiredPath = path else {
      return .failure(.missingRequiredOption("--path"))
    }
    return .success(.lint(path: requiredPath, json: json))
  }
}

extension CLIRouter {
  private static func applyStatusOption(
    _ arg: String,
    args: [String],
    index: inout Int,
    options: inout StatusOptions
  ) -> CLIParseError? {
    switch arg {
    case "--path":
      return readInto(arg, args: args, index: &index) { options.path = $0 }
    case "--watch":
      options.watch = true
    case "--interval":
      return parseInterval(args: args, index: &index, options: &options)
    case "--json":
      options.json = true
    default:
      return unexpectedArgumentError(arg)
    }
    return nil
  }

  private static func parseInterval(
    args: [String],
    index: inout Int,
    options: inout StatusOptions
  ) -> CLIParseError? {
    switch readOptionValue("--interval", from: args, index: &index, allowNegativeNumber: true) {
    case .success(let raw):
      guard let parsed = Int(raw), parsed > 0 else {
        return .invalidValue(option: "--interval", value: raw)
      }
      options.intervalSeconds = parsed
      return nil
    case .failure(let error):
      return error
    }
  }

  private static func parseFix(_ args: [String]) -> Result<CLICommand, CLIParseError> {
    var options = FixOptions()
    var index = 0
    while index < args.count {
      if let error = applyFixOption(args[index], args: args, index: &index, options: &options) {
        return .failure(error)
      }
      index += 1
    }
    return buildFixCommand(options)
  }

  private static func applyFixOption(
    _ arg: String,
    args: [String],
    index: inout Int,
    options: inout FixOptions
  ) -> CLIParseError? {
    switch arg {
    case "--action":
      return parseFixAction(args: args, index: &index, options: &options)
    case "--path":
      return readInto(arg, args: args, index: &index) { options.targetPath = $0 }
    case "--provider":
      return readInto(arg, args: args, index: &index) { options.providerID = $0 }
    case "--dry-run":
      options.explicitDryRun = true
    case "--yes":
      options.confirmedYes = true
    case "--keep-staging":
      options.keepStaging = true
    case "--json":
      options.json = true
    default:
      return unexpectedArgumentError(arg)
    }
    return nil
  }

  private static func parseFixAction(
    args: [String],
    index: inout Int,
    options: inout FixOptions
  ) -> CLIParseError? {
    switch readOptionValue("--action", from: args, index: &index) {
    case .success(let raw):
      guard let parsed = RepairAction(rawValue: raw) else {
        return .invalidValue(option: "--action", value: raw)
      }
      options.action = parsed
      return nil
    case .failure(let error):
      return error
    }
  }

  private static func readInto(
    _ option: String,
    args: [String],
    index: inout Int,
    assign: (String) -> Void
  ) -> CLIParseError? {
    switch readOptionValue(option, from: args, index: &index) {
    case .success(let value):
      assign(value)
      return nil
    case .failure(let error):
      return error
    }
  }

  private static func buildFixCommand(_ options: FixOptions) -> Result<CLICommand, CLIParseError> {
    guard let requiredAction = options.action else {
      return .failure(.missingRequiredOption("--action"))
    }
    let acceptsPath = requiredAction == .retriggerUntracked || requiredAction == .evictUploaded
    if acceptsPath, options.targetPath == nil {
      return .failure(.missingRequiredOption("--path"))
    }
    if !acceptsPath, options.targetPath != nil {
      return .failure(.unsupportedOption(option: "--path", forAction: requiredAction.rawValue))
    }
    if requiredAction == .restartProvider, options.providerID == nil {
      return .failure(.missingRequiredOption("--provider"))
    }
    if requiredAction != .restartProvider, options.providerID != nil {
      return .failure(.unsupportedOption(option: "--provider", forAction: requiredAction.rawValue))
    }
    if requiredAction != .retriggerUntracked, options.keepStaging {
      return .failure(
        .unsupportedOption(option: "--keep-staging", forAction: requiredAction.rawValue)
      )
    }
    let request = RepairRequest(
      action: requiredAction,
      targetPath: options.targetPath,
      providerID: options.providerID,
      keepStaging: options.keepStaging
    )
    let dryRun = options.explicitDryRun || !options.confirmedYes
    return .success(.fix(request: request, dryRun: dryRun, json: options.json))
  }

  private static func readOptionValue(
    _ option: String,
    from args: [String],
    index: inout Int,
    allowNegativeNumber: Bool = false
  ) -> Result<String, CLIParseError> {
    let nextIndex = index + 1
    guard nextIndex < args.count else {
      return .failure(.missingValue(option))
    }
    let value = args[nextIndex]
    let isValidToken = !value.hasPrefix("-") || (allowNegativeNumber && Int(value) != nil)
    guard !value.isEmpty, isValidToken else {
      return .failure(.missingValue(option))
    }
    guard !value.contains("\0") else {
      return .failure(.invalidValue(option: option, value: value))
    }
    index = nextIndex
    return .success(value)
  }

  private static func unexpectedArgumentError(_ argument: String) -> CLIParseError {
    argument.hasPrefix("-")
      ? .unknownOption(argument)
      : .positionalArgumentNotAllowed(argument)
  }
}

private struct StatusOptions {
  var path: String?
  var watch = false
  var intervalSeconds = CLIRouter.defaultWatchIntervalSeconds
  var json = false
}

private struct FixOptions {
  var action: RepairAction?
  var targetPath: String?
  var providerID: String?
  var explicitDryRun = false
  var confirmedYes = false
  var keepStaging = false
  var json = false
}

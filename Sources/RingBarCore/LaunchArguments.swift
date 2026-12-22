import Foundation

/// The app's command line, parsed strictly: an option that needs a value must get one, unknown `--` options and
/// conflicting modes are errors, and AppKit's own single-dash arguments (`-NSDocumentRevisionsDebugMode YES`) pass through.
public struct LaunchArguments: Equatable, Sendable {
    public var demo = false
    public var dump = false
    public var exerciseMenu = false
    public var bankedCheck = false
    public var historyStats = false
    public var scanHistoryOnce = false
    public var exerciseCelebration: String?
    /// The config path as typed (`--config`, else `RINGBAR_CONFIG`), or nil for the default location.
    public var configPath: String?

    public init() {}

    public static let usage = """
    usage: RingBar [--config <file>] [--demo] [--dump | --banked-check | --history-stats | --scan-history-once] [--exercise-menu] [--exercise-celebration <effect | kind:lab[,kind:lab…], such as out:copilot>]
    """

    public static func parse(_ arguments: [String], environment: [String: String] = [:]) -> Result<LaunchArguments, LaunchArgumentError> {
        var parsed = LaunchArguments()
        var config: String?
        var i = 1
        func value(for option: String) -> Result<String, LaunchArgumentError> {
            guard i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-"), !arguments[i + 1].isEmpty else {
                return .failure(.missingValue(option))
            }
            i += 1
            return .success(arguments[i])
        }
        while i < arguments.count {
            let argument = arguments[i]
            switch argument {
            case "--demo": parsed.demo = true
            case "--dump": parsed.dump = true
            case "--exercise-menu": parsed.exerciseMenu = true
            case "--banked-check": parsed.bankedCheck = true
            case "--history-stats": parsed.historyStats = true
            case "--scan-history-once": parsed.scanHistoryOnce = true
            case "--config", "--exercise-celebration":
                if case .failure(let error) = value(for: argument) { return .failure(error) }
                if argument == "--config" { config = arguments[i] } else { parsed.exerciseCelebration = arguments[i] }
            default:
                if argument.hasPrefix("--") { return .failure(.unknown(argument)) }
            }
            i += 1
        }
        let modes = [(parsed.dump, "--dump"), (parsed.bankedCheck, "--banked-check"),
                     (parsed.historyStats, "--history-stats"), (parsed.scanHistoryOnce, "--scan-history-once")]
            .filter { $0.0 }.map { $0.1 }
        if modes.count > 1 { return .failure(.conflict(modes.joined(separator: " and "))) }
        if parsed.demo && (parsed.historyStats || parsed.scanHistoryOnce), let mode = modes.first {
            return .failure(.conflict("--demo and \(mode) (the demo reads nothing)"))
        }
        if parsed.demo && parsed.bankedCheck { return .failure(.conflict("--demo and --banked-check (the demo reads nothing)")) }
        if let env = environment["RINGBAR_CONFIG"], !env.isEmpty, config == nil { config = env }
        parsed.configPath = config
        return .success(parsed)
    }
}

public enum LaunchArgumentError: Error, Equatable, Sendable, CustomStringConvertible {
    case missingValue(String)
    case unknown(String)
    case conflict(String)

    public var description: String {
        switch self {
        case .missingValue(let option): "\(option) needs a value"
        case .unknown(let option): "unknown option \(option)"
        case .conflict(let what): "\(what) can't be combined"
        }
    }
}

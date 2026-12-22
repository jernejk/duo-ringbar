import Foundation

public struct UsageSyncArguments: Equatable, Sendable {
    public var exportFile: String?
    public var importFile: String?
    public var forgetMachine: String?
    public var days: Int?
    public var force = false
    public var once = false
    public var status = false
    public var hub = false
    public init() {}

    public var modes: [String] {
        [(exportFile != nil, "--export-usage"), (importFile != nil, "--import-usage"),
         (forgetMachine != nil, "--forget-machine"), (once, "--sync-once"), (status, "--sync-status"), (hub, "--hub")]
            .filter(\.0).map(\.1)
    }
    public var isCommand: Bool { !modes.isEmpty }

    func problem() -> LaunchArgumentError? {
        if days != nil && exportFile == nil { return .conflict("--days without --export-usage") }
        if force && exportFile == nil { return .conflict("--force without --export-usage") }
        if let forgetMachine, !UsageBundle.identifier(forgetMachine) { return .unknown("invalid machine id") }
        return nil
    }
}

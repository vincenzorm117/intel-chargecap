import Foundation

/// Where the daemon listens and keeps its settings. Overridable through the
/// environment so a development copy can run without touching the installed one.
public enum Paths {
    public static var socket: String {
        ProcessInfo.processInfo.environment["CHARGECAP_SOCKET"] ?? "/var/run/chargecap.sock"
    }

    public static var config: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["CHARGECAP_CONFIG"]
            ?? "/Library/Application Support/chargecap/config.json")
    }
}

/// A request to chargecapd: one JSON line per connection.
public struct Request: Codable, Equatable {
    public enum Command: String, Codable {
        case status
        case setLimit     // value: percent
        case topUp        // value: 1 = start, 0 = cancel
        case setHeat      // value: °C, or nil to turn off
    }

    public var command: Command
    public var value: Double?

    public init(_ command: Command, _ value: Double? = nil) {
        self.command = command
        self.value = value
    }
}

/// Everything the CLI and menu bar app show.
public struct Status: Codable, Equatable {
    public var battery: BatterySnapshot
    public var config: Config
    public var mode: Mode
    /// What the SMC's BCLM key actually holds right now.
    public var bclm: Int?
    public var version: String

    public init(battery: BatterySnapshot, config: Config, mode: Mode, bclm: Int?, version: String) {
        self.battery = battery
        self.config = config
        self.mode = mode
        self.bclm = bclm
        self.version = version
    }
}

/// The daemon's reply: a status, or an error message.
public struct Response: Codable {
    public var status: Status?
    public var error: String?

    public init(status: Status? = nil, error: String? = nil) {
        self.status = status
        self.error = error
    }
}

public enum ChargeCap {
    public static let version = "0.1.0"
}

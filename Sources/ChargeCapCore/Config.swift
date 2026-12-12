import Foundation

/// Settings chargecapd keeps on disk.
public struct Config: Codable, Equatable {
    /// Charge limit in percent.
    public var limit: Int
    /// Pause charging when the battery is at or above this temperature (°C); nil turns it off.
    public var heatThresholdC: Double?
    /// Charge to 100% once, then go back to `limit`.
    public var topUp: Bool

    public static let limitRange = 20...100
    public static let heatRange = 25.0...60.0
    /// Charging resumes once the battery has cooled this far below the threshold.
    public static let heatHysteresisC = 3.0

    public static let `default` = Config(limit: 80, heatThresholdC: 40, topUp: false)

    public init(limit: Int, heatThresholdC: Double?, topUp: Bool) {
        self.limit = limit
        self.heatThresholdC = heatThresholdC
        self.topUp = topUp
    }

    /// A requested limit as a whole percent, or nil when it isn't a whole number in `limitRange`.
    /// Checks the range while the value is still a Double: `Int(1e300)` would crash.
    public static func limit(from value: Double) -> Int? {
        let range = Double(limitRange.lowerBound)...Double(limitRange.upperBound)
        guard value == value.rounded(), range.contains(value) else { return nil }
        return Int(value)
    }

    /// Clamps values into their allowed ranges, so a hand-edited file can't set something unsafe.
    public func sanitized() -> Config {
        var c = self
        c.limit = min(max(limit, Config.limitRange.lowerBound), Config.limitRange.upperBound)
        if let h = heatThresholdC {
            c.heatThresholdC = min(max(h, Config.heatRange.lowerBound), Config.heatRange.upperBound)
        }
        return c
    }

    public static func load(from url: URL) -> Config {
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(Config.self, from: data)
        else { return .default }
        return config.sanitized()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

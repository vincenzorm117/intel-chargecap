import Foundation
import IOKit
import IOKit.ps

/// One reading of the battery and power adapter.
public struct BatterySnapshot: Codable, Equatable {
    /// Charge as macOS shows it in the menu bar and `pmset -g batt`, 0–100.
    public var percent: Int
    public var isCharging: Bool
    public var externalConnected: Bool
    public var fullyCharged: Bool
    /// Battery temperature in °C.
    public var temperatureC: Double
    /// Current into (+) or out of (−) the battery, in mA.
    public var amperageMA: Int
    /// Rated watts of the connected adapter; nil when none or unknown.
    public var adapterWatts: Int?
    public var cycleCount: Int
    /// Full-charge capacity as a percentage of the design capacity.
    public var healthPercent: Int?

    public init(percent: Int, isCharging: Bool, externalConnected: Bool, fullyCharged: Bool,
                temperatureC: Double, amperageMA: Int = 0, adapterWatts: Int? = nil,
                cycleCount: Int = 0, healthPercent: Int? = nil) {
        self.percent = percent
        self.isCharging = isCharging
        self.externalConnected = externalConnected
        self.fullyCharged = fullyCharged
        self.temperatureC = temperatureC
        self.amperageMA = amperageMA
        self.adapterWatts = adapterWatts
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
    }

    /// Plugged in, yet the battery is losing charge: the adapter is too weak for the load.
    public var drainingOnAdapter: Bool {
        externalConnected && amperageMA < -100
    }
}

public enum BatteryError: Error, CustomStringConvertible {
    case noBattery

    public var description: String { "no internal battery found (AppleSmartBattery)" }
}

public enum Battery {
    /// Reads the current battery state from IOKit.
    public static func read() throws -> BatterySnapshot {
        // [Step] Read the AppleSmartBattery registry entry, which has temperature, current and adapter details
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        // [Case] No battery: a desktop Mac, or the driver isn't loaded
        guard service != 0 else { throw BatteryError.noBattery }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let reg = props?.takeRetainedValue() as? [String: Any]
        else { throw BatteryError.noBattery }

        // [Step] Take percent and charging state from the power-source API, so they match what macOS shows
        let ps = powerSource()
        let percent: Int
        // [Case] Power-source API available: use its percent
        if let cur = ps?[kIOPSCurrentCapacityKey] as? Int, let max = ps?[kIOPSMaxCapacityKey] as? Int, max > 0 {
            percent = Int((Double(cur) / Double(max) * 100).rounded())
        // [Case] Fall back to the registry's capacities
        } else {
            let cur = reg["CurrentCapacity"] as? Int ?? 0
            let max = reg["MaxCapacity"] as? Int ?? 1
            percent = max <= 100 ? cur : Int((Double(cur) / Double(max) * 100).rounded())
        }

        // [Step] Work out health from raw full-charge capacity vs design capacity
        let design = reg["DesignCapacity"] as? Int
        let rawMax = reg["AppleRawMaxCapacity"] as? Int ?? reg["MaxCapacity"] as? Int
        var health: Int?
        // [Case] Both capacities known in mAh
        if let design, design > 0, let rawMax, rawMax > 100 {
            health = Int((Double(rawMax) / Double(design) * 100).rounded())
        }

        let adapter = reg["AdapterDetails"] as? [String: Any]
        return BatterySnapshot(
            percent: percent,
            isCharging: ps?[kIOPSIsChargingKey] as? Bool ?? reg["IsCharging"] as? Bool ?? false,
            externalConnected: reg["ExternalConnected"] as? Bool ?? false,
            fullyCharged: reg["FullyCharged"] as? Bool ?? false,
            temperatureC: Double(reg["Temperature"] as? Int ?? 0) / 100,
            amperageMA: reg["Amperage"] as? Int ?? 0,
            adapterWatts: adapter?["Watts"] as? Int,
            cycleCount: reg["CycleCount"] as? Int ?? 0,
            healthPercent: health
        )
    }

    /// The internal battery's entry from IOPSCopyPowerSourcesInfo, if any.
    private static func powerSource() -> [String: Any]? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            else { continue }
            if desc[kIOPSTypeKey] as? String == kIOPSInternalBatteryType { return desc }
        }
        return nil
    }
}

import Foundation
import IOKit
import IOKit.ps

/// One reading of the battery and power adapter.
public struct BatterySnapshot: Codable, Equatable {
    /// Charge as macOS shows it in the menu bar and `pmset -g batt`, 0–100.
    public var percent: Int
    /// The battery's own charge reading (its gauge's state of charge), 0–100; nil when not reported.
    /// The SMC compares BCLM with this, not with `percent`. macOS shows a few points more, so with
    /// an 80% limit charging stops when this reaches 80 and the menu bar shows about 83%.
    public var gaugePercent: Int?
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
                cycleCount: Int = 0, healthPercent: Int? = nil, gaugePercent: Int? = nil) {
        self.percent = percent
        self.gaugePercent = gaugePercent
        self.isCharging = isCharging
        self.externalConnected = externalConnected
        self.fullyCharged = fullyCharged
        self.temperatureC = temperatureC
        self.amperageMA = amperageMA
        self.adapterWatts = adapterWatts
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
    }

    /// The charge level the SMC acts on: the battery's own reading, or macOS's percent without one.
    public var controlPercent: Int { gaugePercent ?? percent }

    /// The charge for people to read: the battery's own reading, which the limit acts on, plus
    /// macOS's figure when it differs, so the two can be matched up.
    public var chargeDescription: String {
        guard let gaugePercent, gaugePercent != percent else { return "\(percent)%" }
        return "\(gaugePercent)% (macOS shows \(percent)%)"
    }

    /// Taking current from the adapter. Judged from the current, because macOS's charging flag
    /// stays on for a while after the SMC stops charging at the limit.
    public var takingCharge: Bool { amperageMA >= Battery.chargingCurrentMA }

    /// Plugged in, yet the battery is losing charge: the adapter is too weak for the load.
    public var drainingOnAdapter: Bool {
        externalConnected && amperageMA < -100
    }
}

public enum BatteryError: Error, CustomStringConvertible {
    case noBattery
    case notReady

    public var description: String {
        switch self {
        case .noBattery: return "no internal battery found (AppleSmartBattery)"
        case .notReady: return "the battery hasn't reported its readings yet (normal for a few seconds after boot)"
        }
    }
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

        return try snapshot(registry: reg, powerSource: powerSource())
    }

    /// Current at or above this, in mA, counts as charging. Holding at the limit reads close to
    /// 0 mA (−16 mA on the tested MacBookPro15,1); charging reads hundreds.
    public static let chargingCurrentMA = 50

    /// Builds a snapshot from the AppleSmartBattery registry entry and the power-source description.
    /// Kept apart from `read()` so it can be tested with recorded values.
    public static func snapshot(registry reg: [String: Any], powerSource ps: [String: Any]?) throws -> BatterySnapshot {
        // [Step] Refuse readings taken before the battery has reported
        // [Case] Just after boot, temperature and capacity read 0 for a few seconds, and so does everything else
        let rawTemperature = reg["Temperature"] as? Int ?? 0
        let reportedMax = reg["AppleRawMaxCapacity"] as? Int ?? reg["MaxCapacity"] as? Int ?? 0
        guard rawTemperature != 0, reportedMax != 0 else { throw BatteryError.notReady }

        // [Step] Take percent and charging state from the power-source API, so they match what macOS shows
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

        // [Step] Take the battery's own charge reading, which is what the SMC compares with BCLM
        let gauge: Int?
        // [Case] The battery reports it directly
        if let soc = (reg["BatteryData"] as? [String: Any])?["StateOfCharge"] as? Int {
            gauge = soc
        // [Case] Not reported: work it out from the raw capacities in mAh
        } else if let cur = reg["AppleRawCurrentCapacity"] as? Int,
                  let max = reg["AppleRawMaxCapacity"] as? Int, max > 100 {
            gauge = Int((Double(cur) / Double(max) * 100).rounded())
        // [Case] Neither: callers fall back to macOS's percent
        } else {
            gauge = nil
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
            temperatureC: Double(rawTemperature) / 100,
            amperageMA: reg["Amperage"] as? Int ?? 0,
            adapterWatts: adapter?["Watts"] as? Int,
            cycleCount: reg["CycleCount"] as? Int ?? 0,
            healthPercent: health,
            gaugePercent: gauge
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

/// What the daemon is doing with the battery right now.
public enum Mode: String, Codable, Equatable {
    case charging        // current is flowing into the battery
    case holding         // no current: the SMC has stopped charging at the target
    case toppingUp       // charging to 100% once
    case heatPaused      // charging paused until the battery cools
    case onBattery       // unplugged; nothing to control
    case draining        // plugged in but the battery is losing charge (adapter too weak)
}

/// Memory the policy carries between runs.
public struct PolicyState: Equatable {
    public var heatPaused = false
    public init(heatPaused: Bool = false) { self.heatPaused = heatPaused }
}

/// The policy's output for one run.
public struct Decision: Equatable {
    /// Value to write to the SMC key BCLM (charge level maximum).
    public var bclm: Int
    public var mode: Mode
    public var state: PolicyState
    /// The top-up reached 100%; the daemon should clear `Config.topUp`.
    public var topUpFinished: Bool
}

/// All charge-control decisions, as a pure function so they can be tested without hardware.
public enum Policy {
    /// The lowest BCLM ever written, so a heat pause can't ask the SMC for a near-empty battery.
    public static let minimumBCLM = 20

    public static func decide(_ b: BatterySnapshot, _ config: Config, _ state: PolicyState) -> Decision {
        var state = state

        // [Step] Track the heat pause with hysteresis, so charging doesn't flap around the threshold
        // [Case] Heat protection off: never paused
        if let threshold = config.heatThresholdC {
            // [Case] Too hot: pause
            if b.temperatureC >= threshold {
                state.heatPaused = true
            // [Case] Paused and cooled well below the threshold: resume
            } else if state.heatPaused, b.temperatureC < threshold - Config.heatHysteresisC {
                state.heatPaused = false
            }
        } else {
            state.heatPaused = false
        }

        // [Step] End a top-up once the battery is full
        let topUpFinished = config.topUp && (b.fullyCharged || b.controlPercent >= 100)
        let toppingUp = config.topUp && !topUpFinished

        // [Step] Pick the charge target: 100 during a top-up, otherwise the limit
        var target = toppingUp ? 100 : config.limit

        // [Step] While paused for heat, cap the target at the current charge so the SMC stops charging.
        // Uses the battery's own reading, which the SMC compares with BCLM: macOS's percent is a few
        // points higher, so capping at it would let the battery keep charging.
        // [Case] Heat pause wins over top-up: a hot battery shouldn't be pushed to 100%
        if state.heatPaused {
            target = min(target, b.controlPercent)
        }
        let bclm = max(min(target, 100), minimumBCLM)

        // [Step] Describe the result for status displays
        let mode: Mode
        // [Case] Unplugged: the limit doesn't matter until power returns
        if !b.externalConnected { mode = .onBattery }
        // [Case] Plugged in but losing charge: the adapter can't keep up
        else if b.drainingOnAdapter { mode = .draining }
        // [Case] Paused for heat
        else if state.heatPaused { mode = .heatPaused }
        // [Case] Charging to 100% once
        else if toppingUp { mode = .toppingUp }
        // [Case] Current is flowing into the battery. Judged from the current, not the percent: the
        // SMC keeps charging past macOS's 80% until the battery's own reading reaches the limit
        else if b.takingCharge { mode = .charging }
        // [Case] No current: the SMC has stopped at the limit
        else { mode = .holding }

        return Decision(bclm: bclm, mode: mode, state: state, topUpFinished: topUpFinished)
    }
}

import Foundation
import Testing
@testable import ChargeCapCore

/// A plugged-in battery at `percent` and `temp` °C, charging unless told otherwise.
private func battery(_ percent: Int, temp: Double = 30, charging: Bool = true,
                     plugged: Bool = true, full: Bool = false, amperage: Int = 1000) -> BatterySnapshot {
    BatterySnapshot(percent: percent, isCharging: charging, externalConnected: plugged,
                    fullyCharged: full, temperatureC: temp, amperageMA: amperage)
}

private let base = Config.default  // limit 80, heat 40 °C, no top-up

@Test func holdsAtTheLimit() {
    let d = Policy.decide(battery(80, charging: false, amperage: 0), base, PolicyState())
    #expect(d.bclm == 80)
    #expect(d.mode == .holding)
}

@Test func chargesBelowTheLimit() {
    let d = Policy.decide(battery(55), base, PolicyState())
    #expect(d.bclm == 80)
    #expect(d.mode == .charging)
}

@Test func followsAChangedLimit() {
    var c = base
    c.limit = 60
    #expect(Policy.decide(battery(55), c, PolicyState()).bclm == 60)
}

@Test func topUpChargesTo100ThenFinishes() {
    var c = base
    c.topUp = true
    let charging = Policy.decide(battery(90), c, PolicyState())
    #expect(charging.bclm == 100)
    #expect(charging.mode == .toppingUp)
    #expect(!charging.topUpFinished)

    let done = Policy.decide(battery(100, charging: false, full: true, amperage: 0), c, PolicyState())
    #expect(done.topUpFinished)
    #expect(done.bclm == 80)
}

@Test func heatPausesChargingAtTheCurrentLevel() {
    let d = Policy.decide(battery(62, temp: 41), base, PolicyState())
    #expect(d.state.heatPaused)
    #expect(d.bclm == 62)
    #expect(d.mode == .heatPaused)
}

@Test func heatPauseHasHysteresis() {
    let paused = PolicyState(heatPaused: true)
    // 38.5 °C is below the 40 °C threshold but not 3 °C below it: still paused.
    #expect(Policy.decide(battery(62, temp: 38.5), base, paused).state.heatPaused)
    // 36.9 °C is more than 3 °C below: resume.
    let resumed = Policy.decide(battery(62, temp: 36.9), base, paused)
    #expect(!resumed.state.heatPaused)
    #expect(resumed.bclm == 80)
}

@Test func heatPauseBeatsTopUp() {
    var c = base
    c.topUp = true
    let d = Policy.decide(battery(90, temp: 45), c, PolicyState())
    #expect(d.bclm == 90)
    #expect(d.mode == .heatPaused)
}

@Test func heatProtectionOffNeverPauses() {
    var c = base
    c.heatThresholdC = nil
    let d = Policy.decide(battery(62, temp: 55), c, PolicyState(heatPaused: true))
    #expect(!d.state.heatPaused)
    #expect(d.bclm == 80)
}

@Test func heatPauseNeverGoesBelowTheMinimum() {
    let d = Policy.decide(battery(5, temp: 50), base, PolicyState())
    #expect(d.bclm == Policy.minimumBCLM)
}

@Test func reportsDrainingOnAWeakAdapter() {
    let d = Policy.decide(battery(46, charging: false, amperage: -2356), base, PolicyState())
    #expect(d.mode == .draining)
    #expect(d.bclm == 80)
}

@Test func reportsOnBatteryWhenUnplugged() {
    let d = Policy.decide(battery(70, charging: false, plugged: false, amperage: -900), base, PolicyState())
    #expect(d.mode == .onBattery)
    #expect(d.bclm == 80)
}

@Test func sanitizeClampsOutOfRangeValues() {
    let c = Config(limit: 5, heatThresholdC: 99, topUp: false).sanitized()
    #expect(c.limit == 20)
    #expect(c.heatThresholdC == 60)
    #expect(Config(limit: 150, heatThresholdC: nil, topUp: false).sanitized().limit == 100)
}

@Test func requestedLimitMustBeAWholeNumberInRange() {
    #expect(Config.limit(from: 80) == 80)
    #expect(Config.limit(from: 20) == 20)
    #expect(Config.limit(from: 100) == 100)
    #expect(Config.limit(from: 80.5) == nil)
    #expect(Config.limit(from: 19) == nil)
    #expect(Config.limit(from: 101) == nil)
    // Values too large for Int used to crash the daemon in Int(v).
    #expect(Config.limit(from: 1e300) == nil)
    #expect(Config.limit(from: -1e300) == nil)
    #expect(Config.limit(from: .infinity) == nil)
    #expect(Config.limit(from: .nan) == nil)
}

@Test func configRoundTripsThroughDisk() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chargecap-test-\(UUID().uuidString)/config.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let c = Config(limit: 70, heatThresholdC: nil, topUp: true)
    try c.save(to: url)
    #expect(Config.load(from: url) == c)
}

@Test func missingConfigFallsBackToDefault() {
    #expect(Config.load(from: URL(fileURLWithPath: "/nonexistent/config.json")) == .default)
}

@Test func fourCCRoundTrips() {
    #expect(FourCC.code("BCLM") == 0x4243_4C4D)
    #expect(FourCC.string(0x4243_4C4D) == "BCLM")
    #expect(FourCC.code("ui8") == FourCC.code("ui8 "))
}

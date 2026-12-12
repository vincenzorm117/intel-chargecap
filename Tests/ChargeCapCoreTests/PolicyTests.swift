import Foundation
import Testing
@testable import ChargeCapCore

/// A plugged-in battery at `percent` and `temp` °C, charging unless told otherwise.
/// `gauge` is the battery's own reading; nil means it isn't reported.
private func battery(_ percent: Int, temp: Double = 30, charging: Bool = true,
                     plugged: Bool = true, full: Bool = false, amperage: Int = 1000,
                     gauge: Int? = nil) -> BatterySnapshot {
    BatterySnapshot(percent: percent, isCharging: charging, externalConnected: plugged,
                    fullyCharged: full, temperatureC: temp, amperageMA: amperage, gaugePercent: gauge)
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

// Seen on a MacBookPro15,1 with an 80% limit: macOS showed 82% while 865 mA still flowed in,
// because the battery's own reading was 79%. That is charging, not holding.
@Test func chargingContinuesPastMacOSPercentUntilCurrentStops() {
    let d = Policy.decide(battery(82, amperage: 865, gauge: 79), base, PolicyState())
    #expect(d.mode == .charging)
    #expect(d.bclm == 80)
}

// Once the SMC stops, macOS keeps saying "charging" for a while; the current tells the truth.
@Test func holdsWhenCurrentStopsEvenIfMacOSStillSaysCharging() {
    let d = Policy.decide(battery(83, charging: true, amperage: 0, gauge: 80), base, PolicyState())
    #expect(d.mode == .holding)
    #expect(d.bclm == 80)
}

@Test func smallCurrentAtTheLimitCountsAsHolding() {
    let d = Policy.decide(battery(83, charging: false, amperage: -16, gauge: 80), base, PolicyState())
    #expect(d.mode == .holding)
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

// The SMC compares BCLM with the battery's own reading. Capping at macOS's 83% would let a hot
// battery keep charging from 80% to 83% of its own reading.
@Test func heatPauseCapsAtTheBatterysOwnReading() {
    let d = Policy.decide(battery(83, temp: 41, gauge: 80), base, PolicyState())
    #expect(d.bclm == 80)
    #expect(d.mode == .heatPaused)
}

@Test func topUpFinishesWhenTheBatterysOwnReadingIsFull() {
    var c = base
    c.topUp = true
    // macOS already shows 100% while the battery reads 97%: keep charging.
    #expect(!Policy.decide(battery(100, gauge: 97), c, PolicyState()).topUpFinished)
    #expect(Policy.decide(battery(100, amperage: 0, gauge: 100), c, PolicyState()).topUpFinished)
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

// MARK: - Reading the battery

/// AppleSmartBattery registry values recorded on a MacBookPro15,1 holding at an 80% limit.
private let heldRegistry: [String: Any] = [
    "Temperature": 3080,
    "AppleRawCurrentCapacity": 5385,
    "AppleRawMaxCapacity": 6816,
    "CurrentCapacity": 5385,
    "MaxCapacity": 6816,
    "DesignCapacity": 7336,
    "Amperage": -16,
    "IsCharging": false,
    "ExternalConnected": true,
    "FullyCharged": false,
    "CycleCount": 72,
    "BatteryData": ["StateOfCharge": 80, "UISoc": 83] as [String: Any],
]

@Test func readsTheBatterysOwnChargeReading() throws {
    let b = try Battery.snapshot(registry: heldRegistry, powerSource: nil)
    #expect(b.gaugePercent == 80)
    #expect(b.controlPercent == 80)
    #expect(b.temperatureC == 30.8)
    #expect(!b.takingCharge)
}

@Test func worksOutTheBatterysOwnReadingFromRawCapacities() throws {
    var reg = heldRegistry
    reg["BatteryData"] = nil
    // 5385 / 6816 mAh = 79%
    #expect(try Battery.snapshot(registry: reg, powerSource: nil).gaugePercent == 79)
}

@Test func fallsBackToMacOSPercentWithoutTheBatterysReading() throws {
    var reg = heldRegistry
    reg["BatteryData"] = nil
    reg["AppleRawCurrentCapacity"] = nil
    let b = try Battery.snapshot(registry: reg, powerSource: nil)
    #expect(b.gaugePercent == nil)
    #expect(b.controlPercent == b.percent)
}


@Test func describesBothReadingsOnlyWhenTheyDiffer() {
    #expect(battery(83, gauge: 80).chargeDescription == "83% (battery's own reading: 80%)")
    #expect(battery(80, gauge: 80).chargeDescription == "80%")
    #expect(battery(80).chargeDescription == "80%")
}

// MARK: - Sockets

// chargecapd was killed by SIGPIPE when a client gave up waiting and closed before the reply.
// Without the fix this test doesn't fail: the whole test process dies.
@Test func writingToAClosedSocketFailsInsteadOfKillingTheProcess() {
    var fds: [Int32] = [0, 0]
    #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    Client.disableSigpipe(fds[0])
    close(fds[1])
    var byte: UInt8 = 1
    let written = write(fds[0], &byte, 1)
    let error = errno
    close(fds[0])
    #expect(written == -1)
    #expect(error == EPIPE)
}

// MARK: - Boot

// Just after boot the battery reports zeros for a few seconds; acting on them logged
// "onBattery at 0%, 0.0 °C".
@Test func refusesReadingsTakenBeforeTheBatteryReports() {
    var reg = heldRegistry
    reg["Temperature"] = 0
    #expect(throws: BatteryError.self) { try Battery.snapshot(registry: reg, powerSource: nil) }
    #expect(throws: BatteryError.self) { try Battery.snapshot(registry: [:], powerSource: nil) }
}

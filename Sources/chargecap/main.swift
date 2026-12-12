// chargecap: control chargecapd from the terminal (works over SSH).

import ChargeCapCore
import Foundation

let usage = """
usage: chargecap <command>

  status [--json]     battery, limit and what chargecapd is doing
  set <percent>       charge limit, \(Config.limitRange.lowerBound)–\(Config.limitRange.upperBound) (default 80)
  full                charge to 100% once, then go back to the limit
  full cancel         stop a top-up
  heat <°C>           pause charging when the battery is this hot (default 40)
  heat off            turn heat protection off
  smc read <KEY>...   read SMC keys directly (no daemon needed)
  smc keys [PREFIX]   list SMC keys, optionally only those starting with PREFIX
  version             print the version
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("chargecap: \(message)\n".utf8))
    exit(1)
}

/// What each mode means, in plain words.
func describe(_ mode: Mode, _ s: Status) -> String {
    switch mode {
    case .charging: return "charging to \(s.config.limit)%"
    case .holding: return "holding: charging stopped at the limit"
    case .toppingUp: return "topping up to 100% once"
    case .heatPaused: return "charging paused: battery above \(fmt(s.config.heatThresholdC ?? 0)) °C"
    case .onBattery: return "on battery (unplugged)"
    case .draining: return "plugged in but draining: the adapter can't keep up"
    }
}

func fmt(_ v: Double) -> String {
    v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
}

func printStatus(_ s: Status) {
    let b = s.battery
    var lines: [(String, String)] = [
        ("Battery", b.chargeDescription),
        ("State", describe(s.mode, s)),
        ("Limit", "\(s.config.limit)%  (SMC BCLM = \(s.bclm.map(String.init) ?? "?"))"),
        ("Top-up", s.config.topUp ? "on: charging to 100% once" : "off"),
        ("Heat", s.config.heatThresholdC.map { "pause at \(fmt($0)) °C" } ?? "off"),
        ("Temp", String(format: "%.1f °C", b.temperatureC)),
        ("Adapter", b.externalConnected ? (b.adapterWatts.map { "\($0) W" } ?? "connected") : "none"),
        ("Current", "\(b.amperageMA) mA \(b.amperageMA >= 0 ? "into" : "out of") the battery"),
        ("Health", (b.healthPercent.map { "\($0)% of design capacity, " } ?? "") + "\(b.cycleCount) cycles"),
    ]
    // [Case] Draining on a weak adapter: say what to do about it
    if s.mode == .draining {
        lines.append(("Warning", "use a stronger charger (this Mac came with 87 W)"))
    }
    for (label, value) in lines {
        print(label.padding(toLength: 9, withPad: " ", startingAt: 0) + value)
    }
}

func send(_ request: Request) -> Status {
    do { return try Client.send(request) } catch { fail("\(error)") }
}

// MARK: - Commands

var args = Array(CommandLine.arguments.dropFirst())
let command = args.isEmpty ? "status" : args.removeFirst()

switch command {
// [Case] Status, readable or JSON
case "status":
    let status = send(Request(.status))
    if args.contains("--json") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(status), as: UTF8.self))
    } else {
        printStatus(status)
    }

// [Case] New charge limit
case "set":
    guard let arg = args.first, let limit = Int(arg.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) else {
        fail("usage: chargecap set <percent>")
    }
    let s = send(Request(.setLimit, Double(limit)))
    print("Limit set to \(s.config.limit)%. Battery is at \(s.battery.chargeDescription).")

// [Case] Top-up to 100% once, or cancel it
case "full":
    let cancel = args.first == "cancel"
    let s = send(Request(.topUp, cancel ? 0 : 1))
    print(cancel ? "Top-up cancelled; limit is \(s.config.limit)%."
                 : "Charging to 100% once (now \(s.battery.chargeDescription)), then back to \(s.config.limit)%.")

// [Case] Heat threshold, or off
case "heat":
    guard let arg = args.first else { fail("usage: chargecap heat <°C>|off") }
    if arg == "off" {
        _ = send(Request(.setHeat, nil))
        print("Heat protection off.")
    } else {
        guard let celsius = Double(arg) else { fail("usage: chargecap heat <°C>|off") }
        let s = send(Request(.setHeat, celsius))
        print("Charging pauses at \(fmt(celsius)) °C (battery is \(String(format: "%.1f", s.battery.temperatureC)) °C).")
    }

// [Case] Direct SMC access, for diagnosing; reading needs no root
case "smc":
    do {
        let smc = try SMC()
        switch args.first {
        // [Case] Read named keys
        case "read" where args.count > 1:
            for key in args.dropFirst() {
                do { print(try smc.read(key).description) } catch { print("\(key): \(error)") }
            }
        // [Case] List keys, optionally filtered
        case "keys":
            let prefix = args.count > 1 ? args[1] : ""
            for key in try smc.allKeys() where key.hasPrefix(prefix) {
                print((try? smc.read(key).description) ?? "\(key): unreadable")
            }
        // [Case] Anything else
        default:
            fail("usage: chargecap smc read <KEY>... | smc keys [PREFIX]")
        }
    } catch {
        fail("\(error)")
    }

// [Case] Version
case "version", "--version", "-v":
    print("chargecap \(ChargeCap.version)")

// [Case] Help
case "help", "--help", "-h":
    print(usage)

// [Case] Unknown command
default:
    FileHandle.standardError.write(Data("chargecap: unknown command '\(command)'\n\n\(usage)\n".utf8))
    exit(2)
}

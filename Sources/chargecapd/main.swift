// chargecapd: keeps the battery's charge limit applied. Runs as a root LaunchDaemon,
// because writing the SMC needs root, and so it works before anyone logs in.
//
//   chargecapd            run the daemon
//   chargecapd --dry-run  run without root, never writing the SMC (for development)
//   chargecapd --reset    write BCLM=100 (macOS default: charge fully) and exit; used by uninstall

import ChargeCapCore
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

// [Step] Timestamped log lines; launchd sends stderr to /var/log/chargecapd.log
func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("\(stamp) \(message)\n".utf8))
}

/// Holds the settings and applies the policy. Everything runs on the main queue.
final class Controller {
    let dryRun: Bool
    let smc: SMC
    var config: Config
    var state = PolicyState()
    var lastMode: Mode?
    /// The BCLM value we last wrote, to notice when something else changes it.
    var lastWritten: Int?
    /// The last BCLM write error logged, so a failure that repeats every run is logged once.
    var lastWriteError: String?
    /// Already logged that the battery hasn't reported yet, so it's said once per wait.
    var loggedNotReady = false

    init(dryRun: Bool) throws {
        self.dryRun = dryRun
        smc = try SMC()
        config = Config.load(from: Paths.config)
    }

    /// Reads the battery, decides, and writes BCLM if it differs. Returns the fresh status.
    @discardableResult
    func apply(reason: String) -> Status? {
        // [Step] Read the battery
        let battery: BatterySnapshot
        do {
            battery = try Battery.read()
        // [Case] Just after boot the battery reports zeros for a few seconds: change nothing and wait.
        // The power-source notification or the timer runs again once it reports
        } catch BatteryError.notReady {
            if !loggedNotReady {
                log("waiting for the battery to report; BCLM stays at \((try? Int(smc.readUInt8("BCLM"))).map(String.init) ?? "?")")
                loggedNotReady = true
            }
            return nil
        } catch {
            log("cannot read battery: \(error)")
            return nil
        }
        loggedNotReady = false

        // [Step] Decide what BCLM should be
        let decision = Policy.decide(battery, config, state)
        state = decision.state

        // [Step] Finish a top-up: clear the flag and save, so it doesn't restart after a reboot
        if decision.topUpFinished {
            config.topUp = false
            save()
            log("top-up finished at \(battery.chargeDescription); back to the \(config.limit)% limit")
        }

        // [Step] Write BCLM only when it differs, and say so when something else changed it
        let current = try? Int(smc.readUInt8("BCLM"))
        // [Case] Another tool (AlDente, macOS battery health management) changed the value we set
        if let current, let lastWritten, current != lastWritten {
            log("BCLM was changed to \(current) by something else; is AlDente or 'Manage battery longevity' on?")
        }
        // What BCLM holds after this run: the new value if the write succeeds, otherwise the old one
        var written = current
        // [Case] Value differs: write it (or only log it in dry-run mode)
        if current != decision.bclm {
            if dryRun {
                log("[dry-run] would write BCLM \(current.map(String.init) ?? "?") -> \(decision.bclm) (\(reason))")
            } else {
                do {
                    try smc.writeUInt8("BCLM", UInt8(decision.bclm))
                    written = decision.bclm
                    lastWriteError = nil
                    log("BCLM \(current.map(String.init) ?? "?") -> \(decision.bclm) (\(reason), battery \(battery.chargeDescription))")
                } catch {
                    // [Case] Same failure as last time (e.g. no BCLM key on this Mac): don't repeat it every 30 seconds
                    let message = "\(error)"
                    if message != lastWriteError {
                        log("writing BCLM failed: \(message) (logged once until it changes)")
                        lastWriteError = message
                    }
                }
            }
        }
        lastWritten = written

        // [Step] Log mode changes, e.g. the start and end of a heat pause
        if decision.mode != lastMode {
            log("mode: \(lastMode?.rawValue ?? "start") -> \(decision.mode.rawValue) at \(battery.chargeDescription), \(String(format: "%.1f", battery.temperatureC)) °C")
            lastMode = decision.mode
        }

        return Status(battery: battery, config: config, mode: decision.mode,
                      bclm: (try? Int(smc.readUInt8("BCLM"))) ?? current,
                      version: ChargeCap.version)
    }

    /// Handles one request from the CLI or menu bar app.
    func handle(_ request: Request) -> Response {
        switch request.command {
        // [Case] Status: re-apply first so the reply is current
        case .status:
            break
        // [Case] New limit: must be a whole number in range
        case .setLimit:
            guard let v = request.value, let limit = Config.limit(from: v) else {
                return Response(error: "limit must be a whole number from \(Config.limitRange.lowerBound) to \(Config.limitRange.upperBound)")
            }
            config.limit = limit
            save()
            log("limit set to \(config.limit)%")
        // [Case] Start (1) or cancel (0) a one-time charge to 100%
        case .topUp:
            config.topUp = (request.value ?? 1) != 0
            save()
            log(config.topUp ? "top-up to 100% started" : "top-up cancelled")
        // [Case] Heat threshold: nil turns protection off
        case .setHeat:
            if let v = request.value {
                guard Config.heatRange.contains(v) else {
                    return Response(error: "heat threshold must be from \(Int(Config.heatRange.lowerBound)) to \(Int(Config.heatRange.upperBound)) °C")
                }
                config.heatThresholdC = v
                log("heat protection at \(v) °C")
            } else {
                config.heatThresholdC = nil
                state.heatPaused = false
                log("heat protection off")
            }
            save()
        }
        guard let status = apply(reason: request.command.rawValue) else {
            return Response(error: "could not read the battery")
        }
        return Response(status: status)
    }

    func save() {
        do { try config.save(to: Paths.config) } catch { log("saving config failed: \(error)") }
    }
}

/// Listens on a Unix socket; each connection carries one JSON request line and gets one reply.
final class SocketServer {
    let path: String
    let fd: Int32
    let source: DispatchSourceRead

    init(path: String, dryRun: Bool, handler: @escaping (Request) -> Response) throws {
        self.path = path

        // [Step] Replace a stale socket left by a crash
        unlink(path)
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { throw ClientError.io("socket: \(String(cString: strerror(errno)))") }
        var addr = try Client.unixAddress(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(sock)
            throw ClientError.io("bind \(path): \(String(cString: strerror(errno)))")
        }
        fd = sock

        // [Step] Let only root and the admin group connect
        // [Case] Dry-run runs as a normal user, who can't chown to root
        if !dryRun, let admin = getgrnam("admin") {
            chown(path, 0, admin.pointee.gr_gid)
            chmod(path, 0o660)
        } else {
            chmod(path, 0o600)
        }
        listen(fd, 8)

        // [Step] Accept connections on the main queue
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        let listener = fd
        source.setEventHandler {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            SocketServer.serve(client, handler)
        }
        source.resume()
    }

    private static func serve(_ client: Int32, _ handler: (Request) -> Response) {
        defer { close(client) }
        // [Step] Survive a client that closes before the reply (the CLI and menu bar give up after
        // 5 seconds): the write fails instead of SIGPIPE killing the daemon
        Client.disableSigpipe(client)

        // [Step] Give a slow or stuck client 2 seconds, so it can't hold up the daemon
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        // [Step] Read up to the first newline (requests are tiny; cap at 64 KiB)
        var data = Data()
        var byte: UInt8 = 0
        while data.count < 65_536, read(client, &byte, 1) == 1, byte != 0x0a { data.append(byte) }

        // [Step] Decode, handle, reply
        let response: Response
        // [Case] Not a valid request
        if let request = try? JSONDecoder().decode(Request.self, from: data) {
            response = handler(request)
        } else {
            response = Response(error: "bad request")
        }
        guard let reply = try? JSONEncoder().encode(response) else { return }
        reply.withUnsafeBytes { _ = write(client, $0.baseAddress, $0.count) }
    }

    func stop() {
        source.cancel()
        close(fd)
        unlink(path)
    }
}

// MARK: - Power notifications
// IOKit callbacks are C function pointers and can't capture context, so they reach the
// controller through this global. Everything touching it runs on the main thread.

var controller: Controller!

/// IOKit message codes from IOMessage.h; the macros that define them aren't visible to Swift.
let kMessageCanSystemSleep: UInt32 = 0xE000_0270
let kMessageSystemWillSleep: UInt32 = 0xE000_0280
let kMessageSystemHasPoweredOn: UInt32 = 0xE000_0300
var rootPowerPort: io_connect_t = 0

/// Re-applies when the power source changes (plugged in, unplugged, charge level steps).
func watchPowerSource() {
    let source = IOPSNotificationCreateRunLoopSource({ _ in
        controller.apply(reason: "power source changed")
    }, nil).takeRetainedValue()
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
}

/// Re-applies after waking from sleep, and lets sleep proceed promptly.
func watchSleepWake() {
    var notifyPort: IONotificationPortRef?
    var notifier: io_object_t = 0
    rootPowerPort = IORegisterForSystemPower(nil, &notifyPort, { _, _, message, argument in
        switch message {
        // [Case] Sleep is coming: never hold it up
        case kMessageCanSystemSleep, kMessageSystemWillSleep:
            IOAllowPowerChange(rootPowerPort, Int(bitPattern: argument))
        // [Case] Woke up: settings may have been reset, so re-apply
        case kMessageSystemHasPoweredOn:
            controller.apply(reason: "woke from sleep")
        // [Case] Other power messages need no action
        default:
            break
        }
    }, &notifier)
    // [Case] Registration failed: the 30-second timer still re-applies after wake
    guard rootPowerPort != 0, let notifyPort else {
        log("could not register for sleep/wake notifications; relying on the timer")
        return
    }
    CFRunLoopAddSource(CFRunLoopGetMain(),
                       IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(),
                       .defaultMode)
}

// MARK: - Main

let args = Set(CommandLine.arguments.dropFirst())
let dryRun = args.contains("--dry-run")

// [Step] Never die from SIGPIPE: a failed write is handled where it happens. Sockets also set
// SO_NOSIGPIPE; this covers anything else, such as a log pipe when run by hand
signal(SIGPIPE, SIG_IGN)

// [Step] Refuse to run as a normal user unless in dry-run mode, since SMC writes would fail
// [Case] Not root and not dry-run
if getuid() != 0 && !dryRun {
    log("chargecapd must run as root (it is installed as a LaunchDaemon); use --dry-run to test without root")
    exit(1)
}

// [Step] --reset: put macOS's default (charge to 100%) back and exit; used when uninstalling
// [Case] Reset requested
if args.contains("--reset") {
    do {
        try SMC().writeUInt8("BCLM", 100)
        log("BCLM reset to 100")
        exit(0)
    } catch {
        log("reset failed: \(error)")
        exit(1)
    }
}

// [Step] Start the controller and apply the settings right away
do {
    controller = try Controller(dryRun: dryRun)
} catch {
    log("cannot start: \(error)")
    exit(1)
}
log("chargecapd \(ChargeCap.version) starting\(dryRun ? " in dry-run mode" : ""): limit \(controller.config.limit)%, config \(Paths.config.path)")
// [Case] No BCLM key (Apple Silicon, or an unsupported Intel model): say so plainly once
if !controller.smc.exists("BCLM") {
    log("this Mac has no SMC key BCLM, so chargecapd can't set a charge limit here; only Intel Macs are supported")
}
controller.apply(reason: "startup")

// [Step] Listen for the CLI and menu bar app
let server: SocketServer
do {
    server = try SocketServer(path: Paths.socket, dryRun: dryRun) { controller.handle($0) }
} catch {
    log("cannot listen: \(error)")
    exit(1)
}

// [Step] Re-apply every 30 seconds, on power changes, and on wake
let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(5))
timer.setEventHandler { controller.apply(reason: "timer") }
timer.resume()
watchPowerSource()
watchSleepWake()

// [Step] Exit cleanly on SIGTERM (launchctl bootout) and SIGINT (Ctrl-C); BCLM stays set
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler {
        log("stopping (signal \(sig)); BCLM stays at its current value")
        server.stop()
        exit(0)
    }
    s.resume()
    signalSources.append(s)
}

RunLoop.main.run()

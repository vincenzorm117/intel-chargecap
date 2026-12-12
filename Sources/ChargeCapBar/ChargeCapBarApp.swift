// ChargeCap: menu bar view of chargecapd. It only talks to the daemon; the daemon
// keeps the limit applied whether or not this app is running.

import ChargeCapCore
import SwiftUI

@main
struct ChargeCapBarApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            Image(systemName: model.symbol)
            Text(model.status.map { "\($0.battery.controlPercent)%" } ?? "–")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Polls chargecapd and sends changes. Socket calls run off the main thread.
@MainActor
final class Model: ObservableObject {
    @Published var status: Status?
    @Published var error: String?
    /// The slider's value while dragging; nil follows the daemon.
    @Published var draftLimit: Double?

    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var symbol: String {
        guard let s = status else { return "battery.0percent" }
        switch s.mode {
        case .charging, .toppingUp: return "battery.100percent.bolt"
        case .heatPaused: return "thermometer.high"
        case .draining: return "exclamationmark.triangle"
        default:
            let p = s.battery.controlPercent
            return p >= 88 ? "battery.100percent" : p >= 63 ? "battery.75percent"
                : p >= 38 ? "battery.50percent" : p >= 13 ? "battery.25percent" : "battery.0percent"
        }
    }

    func refresh() { send(Request(.status)) }

    func send(_ request: Request) {
        Task.detached {
            let result = Result { try Client.send(request) }
            await MainActor.run {
                switch result {
                // [Case] Daemon replied: show it
                case .success(let s):
                    self.status = s
                    self.error = nil
                // [Case] Daemon missing or refused: show why
                case .failure(let e):
                    self.error = "\(e)"
                }
            }
        }
    }
}

struct PanelView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // [Case] Daemon not reachable
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // [Case] Have a status to show
            if let s = model.status {
                header(s)
                Divider()
                limitSlider(s)
                Toggle("Charge to 100% once", isOn: Binding(
                    get: { s.config.topUp },
                    set: { model.send(Request(.topUp, $0 ? 1 : 0)) }))
                heat(s)
                Divider()
                details(s)
            }
            Divider()
            HStack {
                Button("Refresh") { model.refresh() }
                Spacer()
                Button("Quit ChargeCap") { NSApplication.shared.terminate(nil) }
            }
            Text("Quitting only hides this icon; chargecapd keeps the limit.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 300)
    }

    private func header(_ s: Status) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // [Step] Lead with the battery's own reading, which the limit acts on
            Text("\(s.battery.controlPercent)%").font(.title.bold())
            // [Case] macOS's figure differs: show it too, so it can be matched to macOS's battery icon
            if s.battery.controlPercent != s.battery.percent {
                Text("macOS shows \(s.battery.percent)%").font(.caption).foregroundStyle(.secondary)
            }
            Text(stateText(s)).foregroundStyle(s.mode == .draining ? .red : .secondary)
        }
    }

    private func limitSlider(_ s: Status) -> some View {
        let value = model.draftLimit ?? Double(s.config.limit)
        return VStack(alignment: .leading) {
            Text("Charge limit: \(Int(value))%")
            Slider(value: Binding(get: { value }, set: { model.draftLimit = $0 }),
                   in: Double(Config.limitRange.lowerBound)...Double(Config.limitRange.upperBound),
                   step: 5) { editing in
                // [Case] Drag finished: send the new limit once
                if !editing, let draft = model.draftLimit {
                    model.send(Request(.setLimit, draft))
                    model.draftLimit = nil
                }
            }
        }
    }

    private func heat(_ s: Status) -> some View {
        HStack {
            Toggle("Pause charging when hot", isOn: Binding(
                get: { s.config.heatThresholdC != nil },
                set: { model.send(Request(.setHeat, $0 ? 40 : nil)) }))
            // [Case] Protection on: let the threshold be adjusted
            if let t = s.config.heatThresholdC {
                Stepper("\(Int(t)) °C", value: Binding(
                    get: { t },
                    set: { model.send(Request(.setHeat, $0)) }),
                    in: Config.heatRange, step: 1)
                    .fixedSize()
            }
        }
    }

    private func details(_ s: Status) -> some View {
        let b = s.battery
        return Grid(alignment: .leading, verticalSpacing: 2) {
            row("Temperature", String(format: "%.1f °C", b.temperatureC))
            row("Adapter", b.externalConnected ? (b.adapterWatts.map { "\($0) W" } ?? "connected") : "none")
            row("Current", "\(b.amperageMA) mA")
            row("Health", (b.healthPercent.map { "\($0)%, " } ?? "") + "\(b.cycleCount) cycles")
            row("SMC limit", s.bclm.map { "\($0)%" } ?? "?")
        }
        .font(.caption)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
        }
    }

    private func stateText(_ s: Status) -> String {
        switch s.mode {
        case .charging: return "Charging to \(s.config.limit)%"
        case .holding: return "Holding at the limit"
        case .toppingUp: return "Charging to 100% once"
        case .heatPaused: return "Paused: battery too warm"
        case .onBattery: return "On battery"
        case .draining: return "Draining while plugged in: adapter too weak"
        }
    }
}

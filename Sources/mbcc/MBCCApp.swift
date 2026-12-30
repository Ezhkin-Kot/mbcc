import AppKit
import IOKit.ps
import SwiftUI

@MainActor
final class BatteryMonitor: ObservableObject {
    // The main-run-loop registration lives for the lifetime of the menu bar app.
    static let shared = BatteryMonitor()
    @Published private(set) var status = BatteryStatus.read()
    @Published private(set) var expectedCharging: Bool?
    private var verification: Task<Void, Never>?
    private var topUpWatch: Task<Void, Never>?
    @Published private(set) var topUpRestoreError: String?

    func watchTopUp() {
        topUpWatch?.cancel()
        topUpWatch = Task {
            let control = ChargeControl.shared
            while !Task.isCancelled {
                let pending = await control.hasPendingTopUp()
                guard !Task.isCancelled else { return }
                guard pending else {
                    topUpRestoreError = nil
                    return
                }
                do {
                    try await control.finishTopUpIfNeeded()
                    guard !Task.isCancelled else { return }
                    topUpRestoreError = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    topUpRestoreError = "Could not check or restore the Top Up limit: \(error.localizedDescription)"
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    func predictCharging(_ expected: Bool?) {
        verification?.cancel()
        expectedCharging = expected
    }

    func verifyCharging(_ onTimeout: @escaping @MainActor () -> Void) {
        guard let expected = expectedCharging else { return }
        verification = Task {
            // The native controller can take over a minute to apply a restored limit.
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(120)
            while !Task.isCancelled {
                refresh()
                if status?.onExternalPower == false || status?.isCharging == expected ||
                    (expected && status?.percentage == 100) {
                    expectedCharging = nil
                    return
                }
                if clock.now >= deadline {
                    expectedCharging = nil
                    onTimeout()
                    return
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private init() {
        if let source = IOPSNotificationCreateRunLoopSource({ _ in
            MainActor.assumeIsolated { BatteryMonitor.shared.refresh() }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    func refresh() {
        status = BatteryStatus.read()
    }
}

@main
struct MBCCEntry {
    @MainActor static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--snapshot" {
            let status = BatteryStatus.read()
            let output = Snapshot(status: status, power: .read(onExternalPower: status?.onExternalPower))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(output), as: UTF8.self))
        } else {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let menuBar = MenuBarController()
            BatteryMonitor.shared.watchTopUp()
            withExtendedLifetime(menuBar) { app.run() }
        }
    }

    private struct Snapshot: Encodable {
        let status: BatteryStatus?
        let power: PowerReadings
    }
}

struct BatteryMenuSurface: View {
    @ObservedObject var visibility: MenuPanelVisibility
    let onSizeChange: (CGSize) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 29, style: .continuous)
        let contents = BatteryPanel(battery: .shared, visibility: visibility)
            .fixedSize(horizontal: false, vertical: true)
        Group {
            if #available(macOS 26, *) {
                contents.glassEffect(.regular, in: shape)
            } else {
                contents.background(.regularMaterial, in: shape)
            }
        }
        .clipShape(shape)
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: onSizeChange)
    }
}

private struct BatteryPanel: View {
    @ObservedObject var battery: BatteryMonitor
    @ObservedObject var visibility: MenuPanelVisibility
    // StateObject does not require the SwiftUI State macro omitted from Command Line Tools.
    @StateObject private var panel = PanelState()
    private var power: PowerReadings? {
        panel.sampledExternalPower == battery.status?.onExternalPower ? panel.power : nil
    }

    @MainActor private final class PanelState: ObservableObject {
        @Published var power: PowerReadings?
        var sampledExternalPower: Bool?
        @Published var settingsUnavailable = false
        @Published var charge: ChargeConfiguration?
        @Published var chargeError: String?
        @Published var updatingCharge = false

        func refreshCharge() async {
            guard !updatingCharge else { return }
            do {
                let value = try await ChargeControl.shared.read()
                if !updatingCharge {
                    charge = value
                    if chargeError == ChargeControl.Failure.unavailable.localizedDescription { chargeError = nil }
                }
            } catch {
                if !updatingCharge {
                    charge = nil
                    chargeError = error.localizedDescription
                }
            }
        }

        enum ChargeAction {
            case setLimit(Int), topUp, cancelTopUp
        }

        func updateCharge(_ action: ChargeAction) {
            guard !updatingCharge else { return }
            updatingCharge = true
            chargeError = nil
            let battery = BatteryMonitor.shared
            switch action {
            case .setLimit: battery.predictCharging(nil)
            case .topUp: battery.predictCharging(true)
            case .cancelTopUp: battery.predictCharging(false)
            }
            Task { [self] in
                defer {
                    updatingCharge = false
                    battery.watchTopUp()
                }
                do {
                    switch action {
                    case .setLimit(let limit):
                        charge = try await ChargeControl.shared.setLimit(limit)
                    case .topUp:
                        charge = try await ChargeControl.shared.chargeToFull()
                    case .cancelTopUp:
                        let confirmed = try await ChargeControl.shared.cancelFullCharge()
                        charge = confirmed
                        // Below the restored limit, continued charging can be correct.
                        if let limit = confirmed.limit, let percent = battery.status?.percentage,
                           percent < limit {
                            battery.predictCharging(nil)
                        }
                    }
                    battery.verifyCharging { [weak self] in
                        self?.chargeError = "macOS did not reach the requested charging state."
                    }
                } catch {
                    battery.predictCharging(nil)
                    battery.refresh()
                    chargeError = error.localizedDescription
                    charge = try? await ChargeControl.shared.read()
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: appearance.symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(statusTint)
                    .frame(width: 42, height: 42)
                    .background(statusTint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(battery.status?.percentage.map { "\($0)%" } ?? "—")
                        .font(.system(size: 27, weight: .semibold, design: .rounded).monospacedDigit())
                    Text(statusText).foregroundStyle(.secondary)
                    if let minutes = battery.status?.minutesRemaining, battery.expectedCharging == nil {
                        let duration = Duration.seconds(Double(minutes) * 60)
                            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
                        Text(battery.status?.isCharging == true ? "\(duration) until charged" : "\(duration) remaining")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 2)
                topUpButton
            }
            .padding(.vertical, 3)

            card("Charging", symbol: "bolt.circle") { chargeControls }
            card("Power", symbol: "waveform.path") {
                if battery.status?.onExternalPower == true {
                    reading("Adapter input", watts: power?.adapterInput)
                    if let rating = power?.adapterRating {
                        reading("Adapter rating", watts: rating).foregroundStyle(.secondary)
                    }
                }
                reading("System load", watts: power?.systemLoad)
                reading(batteryFlowLabel, watts: power?.batteryFlow.map(abs))
            }

            HStack {
                Button { openBatterySettings() } label: {
                    Label("Battery Settings…", systemImage: "gearshape")
                }
                Spacer()
                Button("Quit mbcc", systemImage: "power") { NSApp.terminate(nil) }
                    .labelStyle(.iconOnly)
                    .help("Quit mbcc")
                    .keyboardShortcut("q")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            if panel.settingsUnavailable {
                Text("Open System Settings → Battery to manage the charge limit.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 310)
        .task(id: visibility.isVisible) {
            guard visibility.isVisible else { return }
            while !Task.isCancelled {
                await panel.refreshCharge()
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        .task(id: visibility.isVisible) {
            guard visibility.isVisible else { return }
            battery.refresh()
            while !Task.isCancelled {
                let source = battery.status?.onExternalPower
                panel.sampledExternalPower = source
                panel.power = .read(onExternalPower: source)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private var appearance: BatteryAppearance { BatteryAppearance(battery.status, expectedCharging: battery.expectedCharging) }
    private var statusTint: Color { appearance.tint.map { Color(nsColor: $0) } ?? .primary }

    private func card<Content: View>(_ title: LocalizedStringKey, symbol: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.06))
                .allowsHitTesting(false)
        }
    }

    private var topUpButton: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let active = panel.charge?.overrideActive == true
        let canStart = panel.charge?.canChargeToFull == true &&
            battery.status?.onExternalPower == true && (battery.status?.percentage ?? 100) < 100
        let button = Button {
            panel.updateCharge(active ? .cancelTopUp : .topUp)
        } label: {
            Label(active ? "Cancel" : "Top Up", systemImage: active ? "xmark.circle" : "plus.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 88, height: 52)
                .contentShape(shape)
        }
        .disabled(panel.updatingCharge || (!active && !canStart))
        .accessibilityLabel(active ? "Cancel Full Charge" : "Top Up")
        .help(active ? "Cancel the one-time full charge" : "Charge to 100% once")

        return Group {
            if #available(macOS 26, *) {
                button.buttonStyle(.plain)
                    .glassEffect(.regular.tint(.gray.opacity(0.18)).interactive(), in: shape)
            } else {
                button.buttonStyle(.plain)
                    .background(.regularMaterial, in: shape)
            }
        }
    }

    private var chargeControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let charge = panel.charge {
                if let currentLimit = charge.limit {
                    Picker("Charge limit", selection: Binding(
                        get: { currentLimit },
                        set: { panel.updateCharge(.setLimit($0)) }
                    )) {
                        ForEach(charge.availableLimits, id: \.self) { limit in
                            Text("\(limit)%").tag(limit)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(panel.updatingCharge || charge.overrideActive)
                }

                if charge.overrideActive {
                    Label(topUpStatus, systemImage: "clock.arrow.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                } else if charge.canChargeToFull && battery.status?.onExternalPower == false {
                    Text("Connect power to charge to 100%.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if panel.chargeError == nil {
                Text("Reading charge limit…").foregroundStyle(.secondary)
            }
            if let error = panel.chargeError ?? battery.topUpRestoreError {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var topUpStatus: LocalizedStringKey {
        if battery.status?.onExternalPower == false { return "Top-up paused · Connect power" }
        if appearance == .charging || battery.status?.percentage == 100 {
            return "Temporary target: 100%"
        }
        return "Top-up requested · Waiting for macOS"
    }

    private var statusText: LocalizedStringKey {
        guard let status = battery.status else { return "Battery unavailable" }
        switch appearance {
        case .charging: return "Charging"
        case .pluggedIn: return status.percentage == 100 ? "Fully charged" : "Plugged in"
        case .battery: return "On battery"
        case .unknown: return "Power source unavailable"
        }
    }

    private var batteryFlowLabel: LocalizedStringKey {
        guard let flow = power?.batteryFlow else { return "Battery flow" }
        if flow >= 0.05 { return "Battery charging" }
        if flow <= -0.05 { return "Battery discharging" }
        return "Battery idle"
    }

    private func reading(_ title: LocalizedStringKey, watts: Double?) -> some View {
        LabeledContent {
            if let watts {
                Text(Measurement(value: watts, unit: UnitPower.watts), format: .measurement(width: .abbreviated, usage: .asProvided,
                    numberFormatStyle: .number.precision(.fractionLength(1))).locale(.current))
                    .monospacedDigit()
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        } label: {
            Text(title)
        }
    }

    private func openBatterySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!
        if !NSWorkspace.shared.open(url) {
            panel.settingsUnavailable = true
            if let settings = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                _ = NSWorkspace.shared.open(settings)
            }
        }
    }
}

import Foundation
import IOKit.ps

@main
struct BatteryChecks {
    static func main() {
        let unplugged = BatteryStatus(values: [
            kIOPSCurrentCapacityKey: 8,
            kIOPSMaxCapacityKey: 10,
            kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
            kIOPSIsChargingKey: true,
            kIOPSTimeToEmptyKey: 120
        ])
        check(unplugged.percentage == 80, "capacity ratio")
        check(unplugged.isCharging == false, "ignore stale charging flag on battery")
        check(unplugged.minutesRemaining == 120, "discharge time estimate")
        check(BatteryStatus(values: [kIOPSCurrentCapacityKey: 0, kIOPSMaxCapacityKey: 0]).percentage == nil,
              "invalid maximum capacity")
        check(BatteryStatus(values: [kIOPSCurrentCapacityKey: 11, kIOPSMaxCapacityKey: 10]).percentage == 100,
              "clamp reported capacity to 100%")

        func sample(current: NSNumber, externalPower: Bool) -> PowerReadings {
            PowerReadings(properties: [
                "Voltage": 12_000,
                "InstantAmperage": current,
                "PowerTelemetryData": ["SystemLoad": 6_400, "SystemPowerIn": 12_400]
            ], adapter: [kIOPSPowerAdapterWattsKey: 65], onExternalPower: externalPower)
        }

        let discharging = sample(current: NSNumber(value: UInt64(bitPattern: -500)), externalPower: false)
        check(discharging.batteryFlow == -6, "decode signed discharge current")
        check(discharging.systemLoad == 6, "estimate system load from battery discharge")
        check(discharging.adapterInput == nil && discharging.adapterRating == nil, "hide adapter when disconnected")
        let stale = sample(current: 500, externalPower: false)
        check(stale.batteryFlow == nil && stale.systemLoad == nil, "ignore stale positive current on battery")
        let charging = sample(current: 500, externalPower: true)
        check(charging.batteryFlow == 6 && charging.adapterInput == 12.4 && charging.systemLoad == 6.4,
              "distinguish adapter input, battery charging and system load")
        check(charging.adapterRating == 65, "adapter rating is separate from input")
        let missing = PowerReadings(properties: [:], adapter: nil, onExternalPower: true)
        check(missing.systemLoad == nil && missing.batteryFlow == nil, "missing sensors are not zero")
        func atCharge(_ percent: Int, charging: Bool) -> BatteryStatus {
            BatteryStatus(values: [kIOPSCurrentCapacityKey: percent, kIOPSMaxCapacityKey: 100,
                                   kIOPSPowerSourceStateKey: kIOPSACPowerValue, kIOPSIsChargingKey: charging])
        }
        var topUp = TopUpCycle(limit: 85)
        topUp.observe(nil)
        topUp.observe(unplugged)
        topUp.observe(atCharge(99, charging: false))
        topUp.observe(atCharge(100, charging: true))
        check(!topUp.shouldRestore, "top-up waits until 100% and no longer charging")
        topUp.observe(atCharge(100, charging: false))
        topUp.observe(atCharge(99, charging: true))
        check(topUp.shouldRestore, "completion remains latched while restoring the saved limit")
        let saved = try! JSONEncoder().encode(topUp)
        let resumed = try! JSONDecoder().decode(TopUpCycle.self, from: saved)
        check(resumed.limit == 85 && resumed.shouldRestore, "restart preserves the original limit and latched completion")
        print("Battery checks passed.")
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ description: String) {
        guard condition() else {
            FileHandle.standardError.write(Data("Battery check failed: \(description)\n".utf8))
            exit(1)
        }
    }
}

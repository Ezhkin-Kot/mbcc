import Foundation
import IOKit.ps

struct BatteryStatus: Equatable, Codable {
    let percentage: Int?
    let onExternalPower: Bool?
    let isCharging: Bool?
    let minutesRemaining: Int?

    static func read() -> Self? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        for source in sources {
            guard let values = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue()
                      as? [String: Any],
                  values[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  values[kIOPSIsPresentKey] as? Bool != false
            else { continue }
            return Self(values: values)
        }
        return nil
    }

    init(values: [String: Any]) {
        let current = values[kIOPSCurrentCapacityKey] as? Int
        let maximum = values[kIOPSMaxCapacityKey] as? Int
        if let current, let maximum, current >= 0, maximum > 0 {
            percentage = Int((100 * Double(min(current, maximum)) / Double(maximum)).rounded())
        } else {
            percentage = nil
        }

        switch values[kIOPSPowerSourceStateKey] as? String {
        case kIOPSACPowerValue: onExternalPower = true
        case kIOPSBatteryPowerValue: onExternalPower = false
        default: onExternalPower = nil
        }
        // IOKit can briefly retain the charging flag after unplugging.
        isCharging = onExternalPower == false ? false : values[kIOPSIsChargingKey] as? Bool
        let minutes: Int?
        if isCharging == true {
            minutes = values[kIOPSTimeToFullChargeKey] as? Int
        } else if onExternalPower == false {
            minutes = values[kIOPSTimeToEmptyKey] as? Int
        } else {
            minutes = nil
        }
        minutesRemaining = minutes.flatMap { $0 > 0 ? $0 : nil }
    }
}

struct TopUpCycle: Codable {
    let limit: Int
    private(set) var shouldRestore = false

    mutating func observe(_ status: BatteryStatus?) {
        if status?.percentage == 100 && status?.isCharging == false {
            shouldRestore = true
        }
    }
}

struct PowerReadings: Equatable, Codable {
    let adapterInput: Double?
    let systemLoad: Double?
    let batteryFlow: Double?
    let adapterRating: Double?

    static func read(onExternalPower: Bool?) -> Self {
        let adapter = onExternalPower == true
            ? IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] : nil
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        var properties: [String: Any] = [:]
        if service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            var result: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &result, kCFAllocatorDefault, 0) == KERN_SUCCESS {
                properties = result?.takeRetainedValue() as? [String: Any] ?? [:]
            }
        }
        return Self(properties: properties, adapter: adapter, onExternalPower: onExternalPower)
    }

    init(properties: [String: Any], adapter: [String: Any]?, onExternalPower: Bool?) {
        let telemetry = properties["PowerTelemetryData"] as? [String: Any] ?? [:]
        adapterInput = onExternalPower == true ? Self.watts(from: telemetry["SystemPowerIn"]) : nil
        let rating = (adapter?[kIOPSPowerAdapterWattsKey] as? NSNumber)?.doubleValue
        adapterRating = onExternalPower == true ? rating.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } : nil

        // Unsigned registry values can carry a signed two's-complement reading.
        let current = (properties["InstantAmperage"] as? NSNumber)?.int64Value
        let voltage = (properties["Voltage"] as? NSNumber)?.int64Value
        let signedFlow: Double?
        if let voltage, let current, (1...100_000).contains(voltage), (-100_000...100_000).contains(current) {
            signedFlow = Double(voltage) * Double(current) / 1_000_000
        } else {
            signedFlow = nil
        }
        if onExternalPower == false {
            // Positive current can linger in the registry after disconnecting.
            // Do not report it as charging or turn it into a load estimate.
            batteryFlow = signedFlow.flatMap { $0 <= 0 ? $0 : nil }
            systemLoad = batteryFlow.map { abs($0) }
        } else {
            batteryFlow = signedFlow
            systemLoad = Self.watts(from: telemetry["SystemLoad"])
        }
    }

    private static func watts(from value: Any?) -> Double? {
        guard let milliwatts = (value as? NSNumber)?.int64Value, milliwatts >= 0 else { return nil }
        return Double(milliwatts) / 1_000
    }
}

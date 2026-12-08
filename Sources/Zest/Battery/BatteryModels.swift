import Foundation

// Snapshot of everything Zest knows about the internal Mac battery at one instant.
struct BatterySnapshot: Equatable {
    var percent: Int = 0
    var isCharging: Bool = false
    var isACPower: Bool = false
    var fullyCharged: Bool = false
    var timeRemainingMinutes: Int? = nil     // to empty (on battery) or to full (charging)
    var timeIsToFull: Bool = false

    // Detail (ioreg AppleSmartBattery)
    var temperatureC: Double? = nil
    var temperatureUnavailable = false       // no source on this macOS (registry and SMC both silent)
    var voltageV: Double? = nil
    var amperageMA: Int? = nil               // signed, negative = discharging
    var designCapacityMAh: Int? = nil
    var rawMaxCapacityMAh: Int? = nil

    // Adapter
    var adapterWatts: Int? = nil
    var adapterName: String? = nil
    var adapterVoltage: Double? = nil        // volts
    var adapterCurrentMA: Int? = nil

    // Health (cycles and capacity from the IORegistry; condition from system_profiler, hourly)
    var cycleCount: Int? = nil
    var maxCapacityPercent: Int? = nil
    var condition: String? = nil

    // System thermal pressure (ProcessInfo.thermalState), free to read, pushed on change.
    var thermalState: ProcessInfo.ThermalState = .nominal
    var thermalLabel: String { Self.thermalLabel(thermalState) }
    var thermalIsElevated: Bool { thermalState != .nominal }
    static func thermalLabel(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    // Derived power (watts)
    var batteryWatts: Double {
        guard let v = voltageV, let a = amperageMA else { return 0 }
        return v * (Double(a) / 1000.0)
    }
    var batteryPowerState: String {
        let w = batteryWatts
        if w > 1 { return "charging" }
        if w < -0.5 { return "discharging" }
        return "idle"
    }
    // What the adapter is delivering right now (PowerTelemetryData.SystemPowerIn, watts).
    // The registry refreshes it about once a minute. nil when the key is missing.
    var systemPowerInWatts: Double? = nil

    // Wattage the system itself is consuming. nil when it cannot be known: on the adapter
    // without SystemPowerIn. AdapterDetails.Watts is the adapter's rating, not a draw, so it
    // is never used here (v3.1.2 showed the rating, 140.0 W, as the system draw).
    var systemWatts: Double? {
        if isACPower {
            // system = power coming in from the adapter minus what is going into the battery.
            // A running Mac always draws something, so zero or less means the once-a-minute
            // value is stale (it reads 0 on battery and lags a fresh plug-in): unknown.
            guard let pin = systemPowerInWatts else { return nil }
            let w = pin - max(0, batteryWatts)
            return w > 0 ? w : nil
        } else {
            // on battery: system draw equals battery discharge
            return abs(min(0, batteryWatts))
        }
    }
    // On the adapter: the battery is draining anyway, or the draw is within 5 percent of the
    // adapter's rating.
    var adapterUnderpowered: Bool {
        guard isACPower, let aw = adapterWatts, aw > 0 else { return false }
        if batteryWatts < -0.5 { return true }
        guard let sw = systemWatts else { return false }
        return sw >= Double(aw) * 0.95
    }
    var serviceRecommended: Bool {
        if let c = condition, c.lowercased().contains("service") { return true }
        if let m = maxCapacityPercent, m < 80 { return true }
        return false
    }
}

// One connected auxiliary device (AirPods, mouse, keyboard, iPhone, etc.)
struct AuxDevice: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var battery: Int?        // single-cell
    var left: Int?           // stereo
    var right: Int?
    var caseLevel: Int?
    var source: String       // bt / hid / ble
    var isStereo: Bool { left != nil || right != nil || caseLevel != nil }
    var sortLevel: Int { battery ?? [left, right, caseLevel].compactMap { $0 }.min() ?? 100 }
}

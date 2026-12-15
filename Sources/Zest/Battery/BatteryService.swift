import Foundation
import Combine
import IOKit
import IOKit.ps

// Reads the internal battery via IOKit power sources (fast, push-notified) and the
// IORegistry AppleSmartBattery entry (detail keys, and since 2026-09-05 also cycle count
// and maximum capacity, which the registry carries directly). Only the Condition string
// still comes from system_profiler, refreshed at most hourly and always off the main
// thread; the old code ran that 2 to 12 s command synchronously inside refresh() on the
// main thread (audit Z-B2). Event-driven so idle CPU stays negligible.
final class BatteryService: ObservableObject {
    @Published private(set) var snapshot = BatterySnapshot()
    // The snapshot after every poll, also when it did not change (`snapshot` is published
    // only on a change). For the event log, which counts polls.
    let polled = PassthroughSubject<BatterySnapshot, Never>()

    private var runLoopSource: CFRunLoopSource?
    private var pollTimer: Timer?
    private var conditionTime: Date = .distantPast
    private var conditionInFlight = false
    private var lastRegistry: [String: Any] = [:]

    private var thermalObserver: NSObjectProtocol?

    init() {
        refresh()
        startNotifications()
        // Light backstop poll so detail values (temp, watts) stay live even between events.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.refresh()
            self.polled.send(self.snapshot)
        }
        // Thermal pressure is pushed by the system; fold it into the next snapshot at once.
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        if let s = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), s, .defaultMode) }
        pollTimer?.invalidate()
        if let o = thermalObserver { NotificationCenter.default.removeObserver(o) }
    }

    private func startNotifications() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let cb: IOPowerSourceCallbackType = { context in
            guard let context = context else { return }
            let me = Unmanaged<BatteryService>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { me.refresh() }
        }
        if let src = IOPSNotificationCreateRunLoopSource(cb, ctx)?.takeRetainedValue() {
            runLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .defaultMode)
        }
    }

    func refresh() {
        var snap = BatterySnapshot()
        readPowerSources(into: &snap)
        readIORegistry(into: &snap)
        readHealth(into: &snap)
        snap.thermalState = ProcessInfo.processInfo.thermalState
        if snap != snapshot { snapshot = snap }
    }

    // MARK: IOKit power sources
    private func readPowerSources(into snap: inout BatterySnapshot) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            if let cap = desc[kIOPSCurrentCapacityKey as String] as? Int { snap.percent = cap }
            if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                snap.isACPower = (state == kIOPSACPowerValue)
            }
            if let charging = desc[kIOPSIsChargingKey as String] as? Bool { snap.isCharging = charging }
            if let charged = desc[kIOPSIsChargedKey as String] as? Bool { snap.fullyCharged = charged }
            if snap.isCharging {
                if let toFull = desc[kIOPSTimeToFullChargeKey as String] as? Int, toFull > 0 {
                    snap.timeRemainingMinutes = toFull; snap.timeIsToFull = true
                }
            } else if !snap.isACPower {
                if let toEmpty = desc[kIOPSTimeToEmptyKey as String] as? Int, toEmpty > 0 {
                    snap.timeRemainingMinutes = toEmpty; snap.timeIsToFull = false
                }
            }
        }
    }

    // MARK: IORegistry AppleSmartBattery
    private func readIORegistry(into snap: inout BatterySnapshot) {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard entry != 0 else { return }
        defer { IOObjectRelease(entry) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return }
        lastRegistry = dict
        Self.apply(registry: dict, to: &snap)
        if snap.temperatureC == nil {
            let t = smcTemperature()
            snap.temperatureC = t.value
            snap.temperatureUnavailable = t.unavailable
        }
    }

    // SMC battery temperature. Only real attempts (an open or a read) count. After three
    // misses in a row the reader is dropped and reopened at most once a minute, which also
    // recovers a connection that died (sleep, an AppleSMC restart).
    private var smc: SMCReader?
    private var smcRetryAt: Date = .distantPast
    private var smcHealth = TemperatureSourceHealth()

    private func smcTemperature() -> (value: Double?, unavailable: Bool) {
        var attempted = false
        var value: Double? = nil
        if smc == nil, Date() >= smcRetryAt {
            attempted = true
            smc = SMCReader()
            if smc == nil { smcRetryAt = Date().addingTimeInterval(60) }
        }
        if let reader = smc { attempted = true; value = reader.batteryTemperature() }
        if attempted, smcHealth.record(value), smc != nil {
            smc = nil
            // A Mac with no battery sensor is asked again every 10 minutes, not every minute.
            smcRetryAt = Date().addingTimeInterval(smcHealth.unavailable ? 600 : 60)
        }
        return (value, smcHealth.unavailable)
    }

    // Registry dictionary to snapshot fields. Pure, so both layouts are testable.
    //
    // macOS 27 moved DesignCapacity into the BatteryData sub-dictionary and dropped
    // AppleRawMaxCapacity (its value is BatteryData.FullChargeCapacity) and Temperature
    // (no live temperature key is left; BatteryService falls back to the SMC sensors).
    // The top-level keys are still read first for older macOS.
    static func apply(registry dict: [String: Any], to snap: inout BatterySnapshot) {
        let data = dict["BatteryData"] as? [String: Any] ?? [:]
        if let t = dict["Temperature"] as? Int { snap.temperatureC = Double(t) / 100.0 }
        if let v = dict["Voltage"] as? Int { snap.voltageV = Double(v) / 1000.0 }
        if let a = dict["InstantAmperage"] as? Int { snap.amperageMA = signedAmperage(a) }
        else if let a = dict["Amperage"] as? Int { snap.amperageMA = signedAmperage(a) }
        if let d = (dict["DesignCapacity"] as? Int) ?? (data["DesignCapacity"] as? Int) { snap.designCapacityMAh = d }
        if let m = (dict["AppleRawMaxCapacity"] as? Int) ?? (data["FullChargeCapacity"] as? Int) { snap.rawMaxCapacityMAh = m }
        if let ext = dict["ExternalConnected"] as? Bool { snap.isACPower = ext }
        if let ch = dict["IsCharging"] as? Bool { snap.isCharging = ch }
        if let full = dict["FullyCharged"] as? Bool { snap.fullyCharged = full }

        // What the adapter delivers now, in mW. Present on macOS 27 (refreshed about once a
        // minute, UpdateTime) and 0 on battery. Set every time so a vanished key reads as
        // unknown, never as a stale value.
        let telemetry = dict["PowerTelemetryData"] as? [String: Any] ?? [:]
        snap.systemPowerInWatts = (telemetry["SystemPowerIn"] as? Int).map { Double($0) / 1000.0 }

        if let ad = dict["AdapterDetails"] as? [String: Any] {
            snap.adapterWatts = ad["Watts"] as? Int
            snap.adapterName = ad["Name"] as? String
            if let mv = ad["AdapterVoltage"] as? Int { snap.adapterVoltage = Double(mv) / 1000.0 }
            snap.adapterCurrentMA = ad["Current"] as? Int
        }
    }

    // The tile says "not available" only when three attempts in a row found no sensor and
    // none has answered since launch; a miss after a good reading is unknown ("--"), never a
    // stale value or "not available".
    struct TemperatureSourceHealth {
        private(set) var everRead = false
        private(set) var misses = 0
        var unavailable: Bool { !everRead && misses >= 3 }

        // Returns true when the reader should be dropped and reopened.
        mutating func record(_ value: Double?) -> Bool {
            if value != nil { everRead = true; misses = 0; return false }
            misses += 1
            return misses % 3 == 0
        }
    }

    // IOKit stores InstantAmperage as an unsigned 64-bit value; large values are negative.
    private static func signedAmperage(_ raw: Int) -> Int {
        if raw > Int(Int32.max) { return raw - Int(UInt32.max) - 1 }
        return raw
    }

    // MARK: Health
    // Cycle count comes from the registry dictionary read above, on every refresh (it is
    // the same number system_profiler prints). Maximum Capacity and Condition still come
    // from system_profiler: the registry has no key that reproduces Apple's displayed
    // percentage (on the 2026-09-05 M4 Pro it showed 99 while AppleRawMaxCapacity/Design
    // gave 96 and NominalChargeCapacity/Design gave 98), and Condition has no registry
    // equivalent at all. What changed: that command now runs hourly OFF the main thread
    // (it took 2 to 12 s inside refresh() on the main thread before, audit Z-B2), and until
    // its first result lands the snapshot carries the registry ratio as a fallback.
    private func readHealth(into snap: inout BatterySnapshot) {
        let reg = Self.health(fromRegistry: lastRegistry)
        snap.cycleCount = reg.cycles
        snap.maxCapacityPercent = profiler?.maxCap ?? reg.maxCap
        snap.condition = profiler?.condition
        refreshProfilerIfStale()
    }

    struct Health: Equatable {
        var cycles: Int?
        var maxCap: Int?
        var condition: String?
    }

    // Registry-only view: exact cycle count, capacity as a raw/design fallback ratio. Reads
    // both layouts (macOS 27 keeps the capacities in BatteryData). Used only until the
    // hourly system_profiler result lands, or if it fails.
    static func health(fromRegistry dict: [String: Any]) -> Health {
        let data = dict["BatteryData"] as? [String: Any] ?? [:]
        let cycles = dict["CycleCount"] as? Int
        var maxCap: Int? = nil
        if let d = (dict["DesignCapacity"] as? Int) ?? (data["DesignCapacity"] as? Int),
           let m = (dict["AppleRawMaxCapacity"] as? Int) ?? (data["FullChargeCapacity"] as? Int), d > 0 {
            maxCap = Int((Double(m) / Double(d) * 100).rounded())
        }
        return Health(cycles: cycles, maxCap: maxCap, condition: nil)
    }

    // system_profiler SPPowerDataType text view.
    static func health(fromProfilerText text: String) -> Health {
        Health(cycles: firstMatch(text, #"Cycle Count:\s*(\d+)"#).flatMap { Int($0) },
               maxCap: firstMatch(text, #"Maximum Capacity:\s*(\d+)%"#).flatMap { Int($0) },
               condition: firstMatch(text, #"Condition:\s*([A-Za-z ]+?)\s*$"#, options: .anchorsMatchLines))
    }

    private var profiler: Health?
    private func refreshProfilerIfStale() {
        guard !conditionInFlight, Date().timeIntervalSince(conditionTime) > 3600 else { return }
        conditionInFlight = true
        DispatchQueue.global(qos: .utility).async {
            let out = Shell.run("/usr/sbin/system_profiler SPPowerDataType", timeout: 12)
            let h = Self.health(fromProfilerText: out)
            DispatchQueue.main.async {
                self.conditionInFlight = false
                self.conditionTime = Date()
                // A failed run (empty output) keeps the previous values rather than blanking them.
                guard h.maxCap != nil || h.condition != nil else { return }
                if h != self.profiler { self.profiler = h; self.refresh() }
            }
        }
    }

    private static func firstMatch(_ text: String, _ pattern: String, options: NSRegularExpression.Options = []) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = re.firstMatch(in: text, range: range), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

}

import Foundation
import AppKit

// Local event feed for other tools on this Mac (the owner's health system reads it).
// Appends one JSON object per line to <eventLogDir>/zest-events.jsonl: charger plugged in
// or unplugged, the adapter's settled reading after a plug-in, the adapter changing while
// on power, fully charged, a charge cycle completing, battery temperature crossing the warm
// and hot bands (35 and 40 C unless config `eventLog` says otherwise, 2 C of hysteresis)
// and a reading every 10 minutes while it is warm or hot, Low Power Mode on or off, the
// system thermal pressure state changing, and Zest starting or stopping. Timestamps are
// ISO-8601 UTC. No network, no daemon: a file, written only when the user names a folder in
// Settings (config `eventLogDir`). Off by default. Other tools read this file: add keys and
// event types, never rename a key.
final class EventLog {
    struct Event: Equatable {
        var event: String
        var fields: [String: Any] = [:]
        static func == (a: Event, b: Event) -> Bool {
            a.event == b.event && NSDictionary(dictionary: a.fields).isEqual(to: b.fields)
        }
    }

    enum TempLevel: String { case normal, warm, hot }

    static let fileName = "zest-events.jsonl"
    static let rotateAt = 1_000_000          // bytes; one previous generation is kept

    private(set) var directory: URL?
    private let host = Host.current().localizedName ?? "mac"
    private let queue = DispatchQueue(label: "com.shanky.zest.event-log", qos: .utility)
    private var limiter = RateLimiter()       // queue only
    private var previous: BatterySnapshot?
    private var temperature: TemperatureTracker
    private var settling = SettleTracker()
    private var adapter = AdapterTracker()
    private var observers: [NSObjectProtocol] = []
    private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var thermal = ProcessInfo.processInfo.thermalState

    init(directory: String?, thresholds: EventLogConfig = EventLogConfig()) {
        temperature = TemperatureTracker(thresholds: thresholds)
        reconfigure(directory: directory)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            let on = ProcessInfo.processInfo.isLowPowerModeEnabled
            if on != self.lowPower { self.lowPower = on; self.append(Event(event: "low_power_mode", fields: ["on": on])) }
        })
        observers.append(nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            let s = ProcessInfo.processInfo.thermalState
            if s != self.thermal { self.thermal = s; self.append(Event(event: "thermal_state", fields: ["state": Self.name(s)])) }
        })
    }
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    var isEnabled: Bool { directory != nil }

    func reconfigure(directory dir: String?) {
        guard let dir, !dir.isEmpty else { directory = nil; return }
        let url = URL(fileURLWithPath: NSString(string: dir).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directory = url
    }

    var fileURL: URL? { directory?.appendingPathComponent(Self.fileName) }

    // MARK: Battery transitions (pure, so they can be tested)

    static func events(from old: BatterySnapshot?, to new: BatterySnapshot) -> [Event] {
        guard let old else { return [] }
        var out: [Event] = []
        if old.isACPower != new.isACPower {
            var fields: [String: Any] = ["percent": new.percent, "adapterWatts": new.adapterWatts as Any]
            if new.isACPower {
                let a = Adapter(new)
                if let n = a.name { fields["adapterName"] = n }
                if let v = a.voltageV { fields["adapterVoltageV"] = v }
            }
            out.append(Event(event: new.isACPower ? "plugged_in" : "unplugged", fields: fields))
        }
        if !old.fullyCharged && new.fullyCharged {
            out.append(Event(event: "fully_charged", fields: ["percent": new.percent]))
        }
        if let a = old.cycleCount, let b = new.cycleCount, b > a {
            out.append(Event(event: "charge_cycle", fields: ["cycles": b, "maxCapacityPercent": new.maxCapacityPercent as Any]))
        }
        return out
    }

    // Bands with 2 C hysteresis. With the default thresholds warm enters at >= 35 and leaves
    // below 33; hot enters at >= 40 and leaves below 38. Returns the new level (same as
    // `current` if no band was crossed).
    static let tempHysteresisC = 2.0
    static func tempLevel(after tempC: Double, current: TempLevel,
                          thresholds t: EventLogConfig = EventLogConfig()) -> TempLevel {
        let warmExit = t.tempWarmC - tempHysteresisC, hotExit = t.tempHotC - tempHysteresisC
        switch current {
        case .normal: return tempC >= t.tempHotC ? .hot : (tempC >= t.tempWarmC ? .warm : .normal)
        case .warm:   return tempC >= t.tempHotC ? .hot : (tempC < warmExit ? .normal : .warm)
        case .hot:    return tempC < hotExit ? (tempC < warmExit ? .normal : .warm) : .hot
        }
    }

    // Band changes, with what happened in the band that just ended: peakC and peakAt (its
    // highest reading and when), minutesInBand (clock minutes since it was entered, or since
    // Zest started). The reading that crosses a threshold belongs to the new band. A first
    // reading that is already warm or hot ended no band, so it has none of the three. While warm
    // or hot, also one battery_temp_sample every `sampleInterval`, counted from the last
    // written reading; the caller's readings drive it, there is no timer.
    struct TemperatureTracker {
        static let sampleInterval: TimeInterval = 600
        let thresholds: EventLogConfig
        private(set) var level: TempLevel = .normal
        private var band: (since: Date, peakC: Double, peakAt: Date)?
        private var lastReadingAt: Date = .distantPast

        init(thresholds: EventLogConfig) { self.thresholds = thresholds }

        mutating func observe(_ tempC: Double, at now: Date) -> [Event] {
            let next = EventLog.tempLevel(after: tempC, current: level, thresholds: thresholds)
            if next != level {
                var fields: [String: Any] = ["level": next.rawValue, "tempC": tempC]
                if let ended = band {
                    fields["peakC"] = ended.peakC
                    fields["peakAt"] = TimeKeys.iso8601(ended.peakAt)
                    fields["minutesInBand"] = Int((now.timeIntervalSince(ended.since) / 60).rounded())
                }
                level = next
                band = (since: now, peakC: tempC, peakAt: now)
                lastReadingAt = now
                return [Event(event: "battery_temp", fields: fields)]
            }
            if band == nil { band = (since: now, peakC: tempC, peakAt: now) }
            if let b = band, tempC > b.peakC { band?.peakC = tempC; band?.peakAt = now }
            guard level != .normal, now.timeIntervalSince(lastReadingAt) >= Self.sampleInterval else { return [] }
            lastReadingAt = now
            return [Event(event: "battery_temp_sample", fields: ["level": level.rawValue, "tempC": tempC])]
        }
    }

    // What macOS says about the adapter. Volts are kept as logged, to one decimal.
    struct Adapter: Equatable {
        static let voltTolerance = 0.5      // real steps are volts apart (5, 9, 15, 20, 28)
        var watts: Int?
        var voltageV: Double?
        var name: String?
        var hasRating: Bool { watts != nil || voltageV != nil }

        // Watts, volts or a name that macOS leaves out prove nothing, so only values known on
        // both sides are compared.
        func differs(from o: Adapter) -> Bool {
            if let a = name, let b = o.name, a != b { return true }
            return ratingDiffers(from: o)
        }
        func ratingDiffers(from o: Adapter) -> Bool {
            if let a = watts, let b = o.watts, a != b { return true }
            if let a = voltageV, let b = o.voltageV, abs(a - b) >= Self.voltTolerance { return true }
            return false
        }
        // The same adapter at the same rating: nothing differs, and watts or volts were read twice.
        func agrees(with o: Adapter) -> Bool {
            !differs(from: o) && ((watts != nil && o.watts != nil) || (voltageV != nil && o.voltageV != nil))
        }
        func filled(from o: Adapter) -> Adapter {
            Adapter(watts: watts ?? o.watts, voltageV: voltageV ?? o.voltageV, name: name ?? o.name)
        }
    }

    // The reading once the adapter has settled, written once per plug-in. plugged_in carries
    // the reading of the instant power returned, which can come before the adapter and the Mac
    // have agreed on a voltage. The first poll `settleAfter` seconds or more after the plug-in
    // is the candidate, and it settles when the next poll agrees. With nothing settled by
    // `giveUpAfter`, the latest reading is written with settled false. A poll that reads
    // neither watts nor volts is skipped, and a line is never written without one of them,
    // because it is the starting point for later changes. A gap between polls means the Mac slept (or the clock was set back), so the wait starts again after it, but
    // only once: a Mac that keeps waking for a few seconds gets its line at the second gap.
    // The polls drive all of this, there is no timer. Already on power when Zest starts is
    // not a plug-in.
    struct SettleTracker {
        static let settleAfter: TimeInterval = 10
        static let giveUpAfter: TimeInterval = 30
        static let sleepGap: TimeInterval = 20       // polls come every 8 s
        private var onPower: Bool?
        private var lastPollAt: Date?
        private var plug: (at: Date, adapter: Adapter)?
        private var waitingSince: Date = .distantPast
        private var gaps = 0
        private var candidate: Adapter?
        var isPending: Bool { plug != nil }

        mutating func observe(_ snap: BatterySnapshot, isPoll: Bool, at now: Date) -> (adapter: Adapter, event: Event)? {
            let pluggedIn = onPower == false && snap.isACPower
            let sinceLast = lastPollAt.map { now.timeIntervalSince($0) } ?? 0
            let gap = isPoll && (sinceLast < 0 || sinceLast > Self.sleepGap)
            onPower = snap.isACPower
            if isPoll || pluggedIn { lastPollAt = now }
            guard snap.isACPower else { plug = nil; return nil }
            let seen = Adapter(snap)
            if gap { gaps += 1 }
            if pluggedIn { plug = (now, seen); gaps = 0 }
            if pluggedIn || gap { waitingSince = now; candidate = nil }
            guard isPoll, let plug else { return nil }
            let waited = now.timeIntervalSince(waitingSince)
            let lastChance = waited >= Self.giveUpAfter || gaps > 1
            guard waited >= Self.settleAfter || lastChance else { return nil }

            var reading = seen, agreed = false
            if let c = candidate {
                agreed = seen.agrees(with: c)
                if !seen.hasRating { reading = c } else if !seen.differs(from: c) { reading = seen.filled(from: c) }
            }
            let settled = agreed && waited <= Self.giveUpAfter
            guard reading.hasRating, settled || lastChance else {
                candidate = reading.hasRating ? reading : nil
                return nil
            }
            self.plug = nil
            var fields: [String: Any] = ["secondsAfterPlug": max(0, Int(now.timeIntervalSince(plug.at).rounded())), "settled": settled,
                                         "changedSincePlug": reading.ratingDiffers(from: plug.adapter)]
            if let w = reading.watts { fields["watts"] = w }
            if let v = reading.voltageV { fields["voltageV"] = v }
            if let n = reading.name { fields["name"] = n }
            // On this line too, because a replug inside a minute has no plugged_in line.
            if let w = plug.adapter.watts { fields["plugWatts"] = w }
            if let v = plug.adapter.voltageV { fields["plugVoltageV"] = v }
            return (reading, Event(event: "adapter_settled", fields: fields))
        }
    }

    // The adapter changing while the Mac stays on power: a dock swapped for a charger, or the
    // same adapter moving to another voltage. After a plug-in the starting point is the
    // adapter_settled reading (`start`). When Zest starts on power it is the first value held
    // for two battery polls in a row. Each later change must hold for two polls as well, so a
    // one-poll flicker writes nothing. Leaving power ends the comparison: a replug is
    // plugged_in, not a change.
    struct AdapterTracker {
        static let pollsToConfirm = 2
        private var confirmed: Adapter?
        private var candidate: (adapter: Adapter, polls: Int)?
        private var lastChangeAt: Date = .distantPast

        mutating func start(from adapter: Adapter) { confirmed = adapter; candidate = nil }

        mutating func observe(_ snap: BatterySnapshot, isPoll: Bool, at now: Date) -> Event? {
            guard snap.isACPower else { confirmed = nil; candidate = nil; return nil }
            guard isPoll else { return nil }
            let seen = Adapter(snap)
            guard seen != Adapter() else { candidate = nil; return nil }
            if let old = confirmed, !seen.differs(from: old) {
                confirmed = old.filled(from: seen); candidate = nil     // keeps what was logged
                return nil
            }
            var next = seen, polls = 1
            if let c = candidate, !seen.differs(from: c.adapter) { next = seen.filled(from: c.adapter); polls = c.polls + 1 }
            candidate = (next, polls)
            guard polls >= Self.pollsToConfirm else { return nil }
            guard let old = confirmed else { confirmed = next; candidate = nil; return nil }
            // A second change inside the rate limit waits for it instead of being dropped, so
            // the log never ends on an adapter that has already gone.
            guard now.timeIntervalSince(lastChangeAt) >= RateLimiter.minInterval else { return nil }
            confirmed = next; candidate = nil; lastChangeAt = now
            var fields: [String: Any] = ["percent": snap.percent]
            if let w = old.watts { fields["fromWatts"] = w }
            if let w = next.watts { fields["toWatts"] = w }
            if let v = old.voltageV { fields["fromVoltageV"] = v }
            if let v = next.voltageV { fields["toVoltageV"] = v }
            if let n = old.name { fields["fromName"] = n }
            if let n = next.name { fields["toName"] = n }
            return Event(event: "power_source_changed", fields: fields)
        }
    }

    // One line per event type per minute. Exempt: start and stop, battery_temp, whose
    // hysteresis already debounces it (a warm to hot jump inside a minute lost its "hot" line
    // up to v3.2.0), and adapter_settled, which is once per plug-in by design and would lose
    // the line of a replug inside a minute.
    struct RateLimiter {
        static let minInterval: TimeInterval = 60
        static let exempt: Set<String> = ["zest_start", "zest_stop", "battery_temp", "adapter_settled"]
        private var lastWritten: [String: Date] = [:]

        mutating func allows(_ event: String, at now: Date) -> Bool {
            if Self.exempt.contains(event) { return true }
            if let last = lastWritten[event], now.timeIntervalSince(last) < Self.minInterval { return false }
            lastWritten[event] = now
            return true
        }
    }

    // MARK: Sinks

    // Called for every changed snapshot, and with isPoll on every battery poll even when
    // nothing changed: holding a value for two polls, or a steady temperature for ten
    // minutes, changes nothing.
    func observe(_ snap: BatterySnapshot, isPoll: Bool = false, at now: Date = Date()) {
        batteryEvents(snap, isPoll: isPoll, at: now).forEach { append($0, at: now) }
    }

    // Everything one reading gives, in the order it is written. No disk, so it can be tested.
    func batteryEvents(_ snap: BatterySnapshot, isPoll: Bool, at now: Date) -> [Event] {
        var out = Self.events(from: previous, to: snap)
        previous = snap
        if let s = settling.observe(snap, isPoll: isPoll, at: now) {
            adapter.start(from: s.adapter)
            out.append(s.event)
        } else if !settling.isPending, let e = adapter.observe(snap, isPoll: isPoll, at: now) {
            out.append(e)
        }
        if let t = snap.temperatureC { out += temperature.observe(t, at: now) }
        return out
    }

    func lifecycle(_ what: String) { append(Event(event: what, fields: ["version": Self.version])) }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    // MARK: Writing

    // `now` is when it happened; the trackers and the rate limit share that one clock.
    func append(_ e: Event, at now: Date = Date()) {
        guard let url = fileURL else { return }
        queue.async {
            guard self.limiter.allows(e.event, at: now) else { return }
            var obj: [String: Any] = ["ts": TimeKeys.iso8601(now), "source": "zest", "host": self.host, "event": e.event]
            for (k, v) in e.fields where !(v is NSNull) { obj[k] = v }
            guard JSONSerialization.isValidJSONObject(obj), var data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
            data.append(0x0A)
            Self.rotateIfNeeded(url)
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: data)
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    // Blocks until every queued line is on disk; used by shutdown and tests.
    func flush() { queue.sync {} }

    private static func rotateIfNeeded(_ url: URL) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size >= rotateAt else { return }
        let old = url.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.moveItem(at: url, to: old)
    }

    static func name(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

extension EventLog.Adapter {
    init(_ snap: BatterySnapshot) {
        self.init(watts: snap.adapterWatts, voltageV: snap.adapterVoltage.map { ($0 * 10).rounded() / 10 },
                  name: snap.adapterName)
    }
}

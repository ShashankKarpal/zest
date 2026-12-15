import Foundation
import Combine

// Per-app energy insights.
//
// Unit: CPU time per second, milliseconds per second (ms/s). From powermetrics
// (--samplers tasks) when the sudoers grant allows it, otherwise a ps %CPU proxy. Live
// shows the latest sample; the 24h/7d/30d views show the AVERAGE ms/s over whatever history
// has actually been collected. History starts only when the app is first run, so the views
// honestly report the real data span (for example, "collected over the last 3h") rather than
// implying a full week or month. Nothing is fabricated. powermetrics summary rows
// (ALL_TASKS, DEAD_TASKS) are filtered out; Zest's own row is measured (see ownCPUSeconds).
final class EnergySampler: ObservableObject {
    struct AppEnergy: Identifiable, Equatable {
        var id: String { name }
        var name: String
        var value: Double         // ms/s (live: instantaneous; windows: average)
        var isMisbehaving: Bool
    }
    struct Window: Equatable {
        var live: [AppEnergy] = []
        var last24h: [AppEnergy] = []
        var last7d: [AppEnergy] = []
        var last30d: [AppEnergy] = []
        var significant: [AppEnergy] = []  // apps above the "significant energy" threshold now
        var totalLive: Double = 0          // sum of all live app ms/s (for the system grade)
        var spark24h: [Double] = []
        var spanHours: Double = 0          // how much real history exists
        var startedAt: Date? = nil         // first sample time
    }

    // Apps at or above this current draw are treated as "using significant energy", mirroring
    // the idea behind the macOS battery menu (a rolling threshold on energy impact).
    private let significantThreshold: Double = 20

    @Published private(set) var window = Window()
    @Published private(set) var usingPowermetrics = false

    private var timer: Timer?
    private let historyURL = AppConfig.dir.appendingPathComponent("energy/history.json")
    private let metaURL = AppConfig.dir.appendingPathComponent("energy/meta.json")
    private var hourly: [String: [String: Double]] = [:]   // hourKey -> app -> summed ms/s (last 7 days)
    private var hourlyCount: [String: Int] = [:]           // hourKey -> sample count
    // Buckets older than 7 days are rolled up per UTC day (2026-09-05). Sums and sample
    // counts are additive, so every average over a window is unchanged; only the hourly
    // resolution beyond the 24 h sparkline's reach is dropped. Cuts the history file from
    // 30 days x 24 hourly buckets to 7 days hourly plus 23 daily.
    private var daily: [String: [String: Double]] = [:]    // dayKey -> app -> summed ms/s
    private var dailyCount: [String: Int] = [:]            // dayKey -> sample count
    static let hourlyRetention: TimeInterval = 7 * 86400
    private var firstTS: Double = 0


    // All sampling and every touch of `hourly` / `hourlyCount` happen on this one serial
    // queue. The old code dispatched each tick to the global pool, so a powermetrics run
    // that outlived the 12 s interval overlapped the next tick and both mutated the history
    // dictionaries at once (audit Z-B4).
    private let sampleQueue = DispatchQueue(label: "com.shanky.zest.energy-sampler", qos: .utility)
    private var inFlight = false   // main-thread only

    init() {
        loadHistory()
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in self?.sample() }
    }
    deinit { timer?.invalidate() }

    private func sample() {
        // Skip a tick rather than queue up behind a slow one; the next tick catches up.
        guard !inFlight else { return }
        inFlight = true
        sampleQueue.async {
            let (live, pm) = self.readLiveEnergy()
            self.recordHistory(live)
            let win = self.buildWindows(live, estimate: !pm)
            DispatchQueue.main.async { self.window = win; self.usingPowermetrics = pm; self.inFlight = false }
        }
    }

    // powermetrics summary rows are totals, not processes, so they are always excluded.
    static let summaryRows: Set<String> = ["ALL_TASKS", "DEAD_TASKS"]

    // Zest's own row is measured, not sampled: Zest's CPU time plus that of every child it
    // has started and reaped (sudo, powermetrics, ps, ioreg, system_profiler, bash), from
    // getrusage, as ms/s over the time since the previous sample. Up to v3.1.2 any process
    // on the Mac named bash, grep, sudo, curl and so on was added to "Zest" by name, so a
    // busy Terminal showed up as Zest; and powermetrics counted itself during its own 400 ms
    // window, which then stood for the whole 12 s interval. The processes Zest started are
    // left out of the sampled list instead (by pid, and powermetrics and zest-smc by name,
    // since sudo starts them), so no other app's work lands on Zest. Known overlap: a
    // grandchild (system_profiler under a `Shell.run` bash, node under a panel script)
    // still shows under its own name while it runs, and once reaped its time is in Zest's
    // row as well, so that work is counted twice.
    private var msScaleSince: Double = 0   // see misbehaving(); 0 means no old-scale hours
    private var lastOwnCPU: Double?
    private var lastOwnAt: Date?
    static let ownHelperNames: Set<String> = ["powermetrics", "zest-smc"]

    static func ownCPUSeconds() -> Double {
        var me = rusage(), kids = rusage()
        getrusage(RUSAGE_SELF, &me)
        getrusage(RUSAGE_CHILDREN, &kids)
        func sec(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return sec(me.ru_utime) + sec(me.ru_stime) + sec(kids.ru_utime) + sec(kids.ru_stime)
    }

    // ms/s since the previous call; nil on the first call. sampleQueue only.
    private func ownMsPerSecond(now: Date = Date()) -> Double? {
        let cpu = Self.ownCPUSeconds()
        defer { lastOwnCPU = cpu; lastOwnAt = now }
        guard let c0 = lastOwnCPU, let t0 = lastOwnAt else { return nil }
        return Self.msPerSecond(cpuSeconds: cpu - c0, over: now.timeIntervalSince(t0))
    }
    static func msPerSecond(cpuSeconds: Double, over seconds: TimeInterval) -> Double? {
        guard seconds > 1 else { return nil }
        return max(0, cpuSeconds / seconds * 1000)
    }

    // Returns the display name to accumulate under, or nil to skip. Pure, for tests.
    static func mapped(_ name: String, pid: Int32?, ownPIDs: Set<Int32>, selfPID: Int32 = getpid()) -> String? {
        if name.isEmpty || summaryRows.contains(name) { return nil }
        if let pid, pid == selfPID || ownPIDs.contains(pid) { return nil }
        if ownHelperNames.contains(name) { return nil }
        return name
    }

    private func readLiveEnergy() -> ([String: Double], Bool) {
        var totals: [String: Double]
        var pm = false
        if let t = readPowermetricsEnergy(), !t.isEmpty { totals = t; pm = true } else { totals = readCPUProxy() }
        // After the sampler's own children have been reaped, so their time is included.
        if let own = ownMsPerSecond(), own > 0.5 { totals["Zest", default: 0] += own }
        return (totals, pm)
    }

    private func readPowermetricsEnergy() -> [String: Double]? {
        // Same argument vector as the sudoers grant; zest-smc/test-helper.sh reads this string.
        let out = Shell.run("sudo -n /usr/bin/powermetrics --samplers tasks -n 1 -i 400 2>/dev/null", timeout: 6)
        guard out.lowercased().contains("ms/s") else { return nil }
        let own = Shell.recentPIDs(within: 30)
        return Self.parsePowermetrics(out, mapped: { name, pid in Self.mapped(name, pid: pid, ownPIDs: own) })
    }

    // Pure, so the table parse is testable.
    static func parsePowermetrics(_ out: String, mapped: (String, Int32?) -> String?) -> [String: Double]? {
        var totals: [String: Double] = [:]
        var inTable = false
        for line in out.components(separatedBy: "\n") {
            if line.contains("ID") && line.lowercased().contains("cpu ms/s") { inTable = true; continue }
            guard inTable else { continue }
            let toks = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            // The pid is the whole number right before the CPU ms/s value (always printed with
            // decimals), so a number inside a name ("Foo 2") is not taken for the pid.
            guard toks.count >= 3,
                  let pidIdx = toks.indices.dropFirst().first(where: { i in
                      i + 1 < toks.count && Int(toks[i]) != nil && toks[i + 1].contains(".") && Double(toks[i + 1]) != nil
                  }) else { continue }
            let raw = toks[0..<pidIdx].joined(separator: " ")
            guard let name = mapped(appName(from: raw), Int32(toks[pidIdx])), let cpuMs = Double(toks[pidIdx + 1]), cpuMs > 0.5 else { continue }
            totals[name, default: 0] += cpuMs
        }
        return totals.isEmpty ? nil : totals
    }

    // Without the powermetrics grant: ps reports percent of one core (100 = one busy core),
    // and the ms/s scale has one busy core at 1000, so each value is multiplied by 10. ps
    // %CPU is a decaying average, so this is an estimate (the footnote says so).
    private func readCPUProxy() -> [String: Double] {
        let out = Shell.exec("/bin/ps", ["-Aceo", "pid,pcpu,comm"], timeout: 6)
        let own = Shell.recentPIDs(within: 30)
        return Self.parsePS(out, mapped: { name, pid in Self.mapped(name, pid: pid, ownPIDs: own) })
    }

    static func parsePS(_ out: String, mapped: (String, Int32?) -> String?) -> [String: Double] {
        var totals: [String: Double] = [:]
        for line in out.components(separatedBy: "\n").dropFirst() {
            let toks = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard toks.count == 3, let pid = Int32(toks[0]), let cpu = Double(toks[1]), cpu > 0.1 else { continue }
            let comm = toks[2].trimmingCharacters(in: .whitespaces)
            guard let name = mapped(appName(from: comm), pid) else { continue }
            totals[name, default: 0] += cpu * 10
        }
        return totals
    }

    // Native Swift strings only: a name from NSString.lastPathComponent stays bridged, and
    // every dictionary lookup on it in the window averages went through the slow
    // Unicode-normalizing compare (sample of v3.1.2 at rest, 2026-12-08).
    static func appName(from comm: String) -> String {
        if let r = comm.range(of: ".app/") {
            let before = comm[..<r.lowerBound]
            if let slash = before.range(of: "/", options: .backwards) { return String(before[slash.upperBound...]) }
            return String(before)
        }
        return comm.split(separator: "/").last.map(String.init) ?? comm
    }

    // A dictionary decoded by JSONSerialization keeps bridged NSString keys; copy them into
    // native Swift strings once at load.
    static func nativeKeys<V>(_ d: [String: V]) -> [String: V] {
        var out: [String: V] = [:]
        out.reserveCapacity(d.count)
        for (k, v) in d { out[String(decoding: Array(k.utf8), as: UTF8.self)] = v }
        return out
    }
    static func nativeKeys(_ d: [String: [String: Double]]) -> [String: [String: Double]] {
        var out: [String: [String: Double]] = [:]
        out.reserveCapacity(d.count)
        for (k, v) in d { out[String(decoding: Array(k.utf8), as: UTF8.self)] = nativeKeys(v) as [String: Double] }
        return out
    }

    // Keys are UTC (TimeKeys) since 2026-09-05; the parsed-key cache is confined to
    // sampleQueue. The old code built a fresh DateFormatter in the local zone for every
    // bucket on every pass (three window averages, a seven-day average per live app, and
    // the prune: roughly 8,600 formatter allocations per 12 s tick over a 30-day history),
    // which with the 4.6 MB history rewrite below was most of Zest's idle CPU.
    private var hourKeyDates: [String: Date] = [:]
    private var lastSave: Date = .distantPast
    private var lastPrune: Date = .distantPast
    private let saveInterval: TimeInterval = 300
    static let keyZoneTag = "UTC"

    private func hourKey(_ date: Date = Date()) -> String { TimeKeys.hourKey(date) }
    private func dateFromHourKey(_ key: String) -> Date? {
        if let d = hourKeyDates[key] { return d }
        guard let d = TimeKeys.date(fromHourKey: key) else { return nil }
        hourKeyDates[key] = d
        return d
    }

    // Re-keys a history written with local-zone keys into UTC, merging buckets that land
    // on the same UTC hour. Pure so the migration is testable; `zone` is the zone the old
    // keys were written in (the Mac's zone at migration time).
    static func rekeyToUTC(hourly: [String: [String: Double]], counts: [String: Int], from zone: TimeZone)
        -> (hourly: [String: [String: Double]], counts: [String: Int]) {
        var h: [String: [String: Double]] = [:]
        var c: [String: Int] = [:]
        for (oldKey, bucket) in hourly {
            guard let newKey = TimeKeys.hourKey(rekeying: oldKey, from: zone) else { continue }
            var merged = h[newKey] ?? [:]
            for (app, v) in bucket { merged[app, default: 0] += v }
            h[newKey] = merged
            c[newKey, default: 0] += counts[oldKey] ?? 0
        }
        return (h, c)
    }

    private func recordHistory(_ live: [String: Double]) {
        if firstTS == 0 { firstTS = Date().timeIntervalSince1970; saveMeta() }
        let key = hourKey()
        var bucket = hourly[key] ?? [:]
        for (app, v) in live { bucket[app, default: 0] += v }
        hourly[key] = bucket
        hourlyCount[key, default: 0] += 1
        // Prune hourly and persist every five minutes instead of rewriting the multi-MB
        // history file on every 12 s tick; shutdown() flushes the tail.
        if Date().timeIntervalSince(lastPrune) > 3600 { prune(); lastPrune = Date() }
        if Date().timeIntervalSince(lastSave) > saveInterval { saveHistory(); lastSave = Date() }
    }

    // Called from AppState.shutdown() so the last few minutes survive a quit.
    func flush() { sampleQueue.sync { saveHistory() } }

    private func buildWindows(_ live: [String: Double], estimate: Bool) -> Window {
        var w = Window()
        w.startedAt = firstTS > 0 ? Date(timeIntervalSince1970: firstTS) : nil
        w.spanHours = firstTS > 0 ? (Date().timeIntervalSince1970 - firstTS) / 3600 : 0
        w.live = live.sorted { $0.value > $1.value }.prefix(8).map {
            AppEnergy(name: $0.key, value: $0.value, isMisbehaving: isMisbehaving($0.key, current: $0.value, estimate: estimate))
        }
        w.significant = significantApps(live)
        w.totalLive = live.values.reduce(0, +)
        w.last24h = average(hoursBack: 24)
        w.last7d = average(hoursBack: 24 * 7)
        w.last30d = average(hoursBack: 24 * 30)
        w.spark24h = sparkline(hoursBack: 24)
        return w
    }

    // Every bucket (hourly, then daily) whose span ends after `cutoff`.
    private func buckets(since cutoff: Date) -> [(bucket: [String: Double], count: Int)] {
        var out: [(bucket: [String: Double], count: Int)] = []
        for (key, bucket) in hourly {
            guard let d = dateFromHourKey(key), d >= cutoff else { continue }
            out.append((bucket, hourlyCount[key] ?? 0))
        }
        for (key, bucket) in daily {
            guard let d = TimeKeys.date(fromDayKey: key), d.addingTimeInterval(86400) > cutoff else { continue }
            out.append((bucket, dailyCount[key] ?? 0))
        }
        return out
    }

    // Average ms/s per app across the collected buckets in the window.
    private func average(hoursBack: Int) -> [AppEnergy] {
        let cutoff = Calendar.current.date(byAdding: .hour, value: -hoursBack, to: Date())!
        var sums: [String: Double] = [:]
        var samples = 0
        for (bucket, count) in buckets(since: cutoff) {
            samples += count
            for (app, v) in bucket { sums[app, default: 0] += v }
        }
        guard samples > 0 else { return [] }
        return sums.mapValues { $0 / Double(samples) }
            .sorted { $0.value > $1.value }.prefix(8)
            .map { AppEnergy(name: $0.key, value: $0.value, isMisbehaving: false) }
    }

    private func sparkline(hoursBack: Int) -> [Double] {
        var out: [Double] = []
        for i in stride(from: hoursBack - 1, through: 0, by: -1) {
            let d = Calendar.current.date(byAdding: .hour, value: -i, to: Date())!
            let key = hourKey(d)
            let count = hourlyCount[key] ?? 0
            let sum = (hourly[key] ?? [:]).values.reduce(0, +)
            out.append(count > 0 ? sum / Double(count) : 0)   // average ms/s that hour
        }
        return out
    }

    // Apps currently drawing above the threshold, aggregated to the app level (helper
    // processes fold into their parent app, e.g. Chrome renderers into Google Chrome).
    private func significantApps(_ live: [String: Double]) -> [AppEnergy] {
        var agg: [String: Double] = [:]
        for (name, v) in live { agg[displayApp(name), default: 0] += v }
        return agg.filter { $0.value >= significantThreshold }
            .sorted { $0.value > $1.value }.prefix(6)
            .map { AppEnergy(name: $0.key, value: $0.value, isMisbehaving: false) }
    }
    private func displayApp(_ name: String) -> String {
        if let r = name.range(of: " Helper") { return String(name[..<r.lowerBound]) }
        return name
    }

    private func isMisbehaving(_ app: String, current: Double, estimate: Bool) -> Bool {
        Self.misbehaving(current: current, sevenDayAverage: sevenDayAverage(app), estimate: estimate,
                         scaleSince: msScaleSince, now: Date().timeIntervalSince1970)
    }
    // An app is flagged when it runs at more than twice its 7-day average and above the
    // yellow line, so a flagged app is never graded green (the floor was 50 up to v3.2.0). The
    // ps estimate was 10 times smaller up to v3.1.2, so for 7 days after the upgrade the
    // stored averages are on the old scale and every busy app would be flagged; in estimate
    // mode the flag waits until those hours have left the window. powermetrics values never
    // changed scale.
    static func misbehaving(current: Double, sevenDayAverage avg: Double, estimate: Bool,
                            scaleSince: Double, now: Double) -> Bool {
        if estimate, scaleSince > 0, now - scaleSince < 7 * 86400 { return false }
        return current > max(EnergyGrade.appYellow, avg * 2)
    }
    private func sevenDayAverage(_ app: String) -> Double {
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
        var sum = 0.0, samples = 0
        for (bucket, count) in buckets(since: cutoff) {
            if let v = bucket[app] { sum += v; samples += count }
        }
        return samples > 0 ? sum / Double(samples) : 0
    }

    // Roll hourly buckets older than `hourlyRetention` into their UTC day, then drop
    // daily buckets older than 30 days. Pure, so the rollup is testable.
    static func compact(hourly: [String: [String: Double]], counts: [String: Int],
                        daily: [String: [String: Double]], dailyCounts: [String: Int], now: Date)
        -> (hourly: [String: [String: Double]], counts: [String: Int], daily: [String: [String: Double]], dailyCounts: [String: Int]) {
        var h = hourly, c = counts, d = daily, dc = dailyCounts
        let hourlyCutoff = now.addingTimeInterval(-hourlyRetention)
        for (key, bucket) in hourly {
            guard let start = TimeKeys.date(fromHourKey: key) else { h[key] = nil; c[key] = nil; continue }
            guard start < hourlyCutoff else { continue }
            let dayKey = TimeKeys.dayKey(start)
            var merged = d[dayKey] ?? [:]
            for (app, v) in bucket { merged[app, default: 0] += v }
            d[dayKey] = merged
            dc[dayKey, default: 0] += c[key] ?? 0
            h[key] = nil; c[key] = nil
        }
        let dailyCutoff = now.addingTimeInterval(-30 * 86400)
        for key in d.keys {
            guard let start = TimeKeys.date(fromDayKey: key), start.addingTimeInterval(86400) > dailyCutoff else {
                d[key] = nil; dc[key] = nil; continue
            }
        }
        return (h, c, d, dc)
    }

    private func prune() {
        let r = Self.compact(hourly: hourly, counts: hourlyCount, daily: daily, dailyCounts: dailyCount, now: Date())
        hourly = r.hourly; hourlyCount = r.counts; daily = r.daily; dailyCount = r.dailyCounts
        hourKeyDates = hourKeyDates.filter { hourly[$0.key] != nil }
    }
    private func saveHistory() {
        try? FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload: [String: Any] = ["hourly": hourly, "counts": hourlyCount, "daily": daily, "dailyCounts": dailyCount]
        if let data = try? JSONSerialization.data(withJSONObject: payload) { try? data.write(to: historyURL, options: .atomic) }
    }
    private func saveMeta() {
        let meta: [String: Any] = ["firstTS": firstTS, "keyZone": Self.keyZoneTag, "msScaleSince": msScaleSince]
        if let data = try? JSONSerialization.data(withJSONObject: meta) { try? data.write(to: metaURL, options: .atomic) }
    }
    private func loadHistory() {
        if let data = try? Data(contentsOf: historyURL), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            hourly = Self.nativeKeys((obj["hourly"] as? [String: [String: Double]]) ?? [:])
            hourlyCount = Self.nativeKeys((obj["counts"] as? [String: Int]) ?? [:])
            daily = Self.nativeKeys((obj["daily"] as? [String: [String: Double]]) ?? [:])
            dailyCount = Self.nativeKeys((obj["dailyCounts"] as? [String: Int]) ?? [:])
        }
        var keyZone: String? = nil
        var scaleTag: Double? = nil
        if let data = try? Data(contentsOf: metaURL), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            firstTS = (obj["firstTS"] as? Double) ?? 0
            keyZone = obj["keyZone"] as? String
            scaleTag = obj["msScaleSince"] as? Double
        }
        // A history from before v3.2.0 has no msScaleSince: its ps-estimate hours are on the
        // old scale, so start the 7-day wait now. An empty history has nothing old (0).
        if let t = scaleTag { msScaleSince = t } else {
            msScaleSince = hourly.isEmpty ? 0 : Date().timeIntervalSince1970
            if keyZone == Self.keyZoneTag { saveMeta() }   // the branches below save it otherwise
        }
        // One-time migration: histories written before 2026-09-05 carry local-zone keys
        // and no keyZone tag. Re-key them in the zone this Mac is in right now (the zone
        // they were written in, as long as the migration runs before the Mac moves).
        if keyZone != Self.keyZoneTag, !hourly.isEmpty {
            let migrated = Self.rekeyToUTC(hourly: hourly, counts: hourlyCount, from: TimeZone.current)
            hourly = migrated.hourly
            hourlyCount = migrated.counts
            saveHistory()
            saveMeta()
            NSLog("Zest: energy history re-keyed from \(TimeZone.current.identifier) to UTC (\(hourly.count) buckets)")
        } else if keyZone != Self.keyZoneTag {
            saveMeta()
        }
        // First compaction of a pre-rollup history happens here; later ones run hourly.
        let before = hourly.count
        prune(); lastPrune = Date()
        if hourly.count != before {
            saveHistory()
            NSLog("Zest: energy history compacted: \(before) hourly buckets to \(hourly.count) hourly plus \(daily.count) daily")
        }
    }
}

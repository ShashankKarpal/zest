import XCTest
@testable import Zest

// v3.3.0: the misbehaving floor, temperature peaks and samples, adapter changes, event log
// thresholds and the rate limit. Pure tests: no disk, no network, no config load.
final class EventLogV33Tests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_788_582_600)   // 2026-09-05T04:30:00Z
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    // MARK: Energy

    func testAFlaggedAppIsNeverGreen() {
        func flagged(_ v: Double, avg: Double) -> Bool {
            EnergySampler.misbehaving(current: v, sevenDayAverage: avg, estimate: false, scaleSince: 0, now: 0)
        }
        XCTAssertFalse(flagged(80, avg: 8), "ten times its average, but still green")
        XCTAssertFalse(flagged(100, avg: 8))
        XCTAssertTrue(flagged(101, avg: 8))
        XCTAssertFalse(flagged(150, avg: 80), "under twice its average")
        for v in stride(from: 0.0, through: 700, by: 0.5) where flagged(v, avg: 1) {
            XCTAssertNotEqual(EnergyGrade.app(v, misbehaving: true), .green, "\(v) ms/s")
        }
        XCTAssertEqual(EnergyGrade.app(299, misbehaving: true), .yellow)
        XCTAssertEqual(EnergyGrade.app(300, misbehaving: true), .red)
        XCTAssertEqual(EnergyGrade.app(300, misbehaving: false), .yellow)
    }

    func testTheLegendQuotesTheConstants() {
        for n in [EnergyGrade.appYellow, EnergyGrade.appRedMisbehaving, EnergyGrade.appRed] {
            XCTAssertTrue(EnergyGrade.appNote.contains(" \(Int(n))"), "\(n)")
        }
    }

    // MARK: Temperature

    func testPeakAndMinutesDescribeTheBandThatEnded() {
        var t = EventLog.TemperatureTracker(thresholds: EventLogConfig())
        XCTAssertTrue(t.observe(34, at: at(0)).isEmpty)
        let warm = t.observe(35, at: at(120))
        XCTAssertEqual(warm, [.init(event: "battery_temp", fields: [
            "level": "warm", "tempC": 35.0, "peakC": 34.0, "peakAt": "2026-09-05T04:30:00Z", "minutesInBand": 2])])
        _ = t.observe(38.4, at: at(420))
        _ = t.observe(38.4, at: at(430))   // the same peak again keeps its first time
        _ = t.observe(34, at: at(600))
        let normal = t.observe(32.9, at: at(120 + 92 * 60))
        XCTAssertEqual(normal, [.init(event: "battery_temp", fields: [
            "level": "normal", "tempC": 32.9, "peakC": 38.4, "peakAt": "2026-09-05T04:37:00Z", "minutesInBand": 92])])
        // The peak starts again in the next band.
        let again = t.observe(35.1, at: at(3 * 3600))
        XCTAssertEqual(again.first?.fields["peakC"] as? Double, 32.9)
    }

    func testAlreadyWarmAtLaunch() {
        var t = EventLog.TemperatureTracker(thresholds: EventLogConfig())
        let first = t.observe(36, at: at(0))
        XCTAssertEqual(first, [.init(event: "battery_temp", fields: ["level": "warm", "tempC": 36.0])], "no band ended")
        XCTAssertEqual(t.observe(32, at: at(600)).first?.fields["peakC"] as? Double, 36)
    }

    func testSamplesEveryTenMinutesWhileWarmOrHotOnly() {
        var t = EventLog.TemperatureTracker(thresholds: EventLogConfig())
        // One hour at a steady normal temperature, polled every 8 s: nothing.
        for s in stride(from: 0.0, to: 3600, by: 8) { XCTAssertTrue(t.observe(30, at: at(s)).isEmpty) }
        // 0 to 60 minutes at a steady 36: the band change, then a sample at 10, 20 ... 60.
        var events: [(Double, EventLog.Event)] = []
        for s in stride(from: 3600.0, through: 7200, by: 8) { t.observe(36, at: at(s)).forEach { events.append((s, $0)) } }
        XCTAssertEqual(events.map(\.1.event), ["battery_temp"] + Array(repeating: "battery_temp_sample", count: 6))
        for (a, b) in zip(events, events.dropFirst()) { XCTAssertGreaterThanOrEqual(b.0 - a.0, 600) }
        XCTAssertEqual(events.last?.1, .init(event: "battery_temp_sample", fields: ["level": "warm", "tempC": 36.0]))
        // A band change restarts the ten minutes.
        XCTAssertEqual(t.observe(41, at: at(7300)).map(\.event), ["battery_temp"])
        XCTAssertTrue(t.observe(41, at: at(7300 + 599)).isEmpty)
        XCTAssertEqual(t.observe(41, at: at(7300 + 600)).first?.fields["level"] as? String, "hot")
    }

    func testWarmToHotInsideAMinuteWritesBothLines() {
        var t = EventLog.TemperatureTracker(thresholds: EventLogConfig())
        var limiter = EventLog.RateLimiter()
        _ = t.observe(34, at: at(0))
        let written = [(35.5, 8.0), (40.2, 24.0)].flatMap { temp, s in
            t.observe(temp, at: at(s)).filter { limiter.allows($0.event, at: at(s)) }
        }
        XCTAssertEqual(written.map { $0.fields["level"] as? String }, ["warm", "hot"])
    }

    func testOtherTypesStayRateLimited() {
        var limiter = EventLog.RateLimiter()
        for type in ["battery_temp_sample", "power_source_changed", "thermal_state"] {
            XCTAssertTrue(limiter.allows(type, at: at(0)))
            XCTAssertFalse(limiter.allows(type, at: at(59)), type)
            XCTAssertTrue(limiter.allows(type, at: at(60)), type)
        }
        XCTAssertTrue(limiter.allows("zest_stop", at: at(0)))
        XCTAssertTrue(limiter.allows("zest_stop", at: at(1)))
    }

    // MARK: Adapter

    private func onPower(_ watts: Int?, _ name: String?) -> BatterySnapshot {
        var s = BatterySnapshot(); s.isACPower = true; s.percent = 80; s.adapterWatts = watts; s.adapterName = name
        return s
    }

    // Feeds one poll every 8 s from `start` and returns the events.
    private func polls(_ a: inout EventLog.AdapterTracker, _ snaps: [BatterySnapshot], from start: Double = 0) -> [EventLog.Event] {
        snaps.enumerated().compactMap { i, s in a.observe(s, isPoll: true, at: at(start + Double(i) * 8)) }
    }

    func testAHeldAdapterChangeFiresOnceAndAFlickerNever() {
        var a = EventLog.AdapterTracker()
        let dock = onPower(94, "Dock"), charger = onPower(140, "Charger")
        XCTAssertTrue(polls(&a, [dock, dock, charger, dock, charger]).isEmpty, "one poll is a flicker, and the count starts again")
        XCTAssertNil(a.observe(charger, isPoll: false, at: at(40)), "only polls count")
        XCTAssertEqual(polls(&a, [charger, charger, charger], from: 48), [.init(event: "power_source_changed", fields: [
            "fromWatts": 94, "toWatts": 140, "fromName": "Dock", "toName": "Charger", "percent": 80])])
    }

    func testASecondChangeInsideAMinuteWaitsInsteadOfBeingLost() {
        var a = EventLog.AdapterTracker()
        var limiter = EventLog.RateLimiter()
        let dock = onPower(94, "Dock"), charger = onPower(140, "Charger")
        var written: [(Double, Int?)] = []
        for i in 0..<30 {
            let s = Double(i) * 8
            let snap = (2..<6).contains(i) ? charger : dock      // the charger is there for 32 s
            if let e = a.observe(snap, isPoll: true, at: at(s)), limiter.allows(e.event, at: at(s)) {
                written.append((s, e.fields["toWatts"] as? Int))
            }
        }
        XCTAssertEqual(written.map(\.1), [140, 94], "the log ends on the adapter that is there")
        XCTAssertEqual(written.map(\.0), [24, 88])
        // Back on the first adapter before the minute is over: nothing more to write.
        var b = EventLog.AdapterTracker()
        let again = polls(&b, [dock, dock, charger, charger, dock, dock, charger] + Array(repeating: charger, count: 20))
        XCTAssertEqual(again.map { $0.fields["toWatts"] as? Int }, [140])
    }

    func testNegotiationAfterPluggingInIsNotAChange() {
        var a = EventLog.AdapterTracker()
        _ = a.observe(onPower(15, nil), isPoll: false, at: at(0))
        XCTAssertTrue(polls(&a, [onPower(15, nil), onPower(94, "Dock"), onPower(94, "Dock"), onPower(94, "Dock")]).isEmpty)
    }

    func testAMissingValueIsNotAChange() {
        var a = EventLog.AdapterTracker()
        let dock = onPower(94, "Dock")
        XCTAssertTrue(polls(&a, [dock, dock, onPower(94, nil), onPower(94, nil), onPower(nil, "Dock"), onPower(nil, "Dock"),
                                 onPower(nil, nil), onPower(nil, nil), dock, dock]).isEmpty)
        // The name seen earlier is still known; a missing new one is left out.
        XCTAssertEqual(polls(&a, [onPower(60, nil), onPower(60, nil)], from: 200),
                       [.init(event: "power_source_changed", fields: ["fromWatts": 94, "toWatts": 60, "fromName": "Dock", "percent": 80])])
        // Learning the name of the same adapter is not a change; a different name is.
        XCTAssertTrue(polls(&a, [onPower(60, "A"), onPower(60, "A")], from: 300).isEmpty)
        XCTAssertEqual(polls(&a, [onPower(60, "B"), onPower(60, "B")], from: 400).first?.fields["fromName"] as? String, "A")
    }

    func testAValueMissingOnOnePollDoesNotRestartTheCount() {
        var a = EventLog.AdapterTracker()
        let dock = onPower(94, "Dock")
        XCTAssertEqual(polls(&a, [dock, dock, onPower(140, "Charger"), onPower(140, nil), onPower(140, "Charger")]), [
            .init(event: "power_source_changed", fields: ["fromWatts": 94, "toWatts": 140, "fromName": "Dock", "toName": "Charger", "percent": 80])])
    }

    func testAReplugIsNotAChange() {
        var a = EventLog.AdapterTracker()
        _ = polls(&a, [onPower(94, "Dock"), onPower(94, "Dock")])
        _ = a.observe(BatterySnapshot(), isPoll: false, at: at(12))     // unplugged between two polls
        XCTAssertTrue(polls(&a, Array(repeating: onPower(140, "Charger"), count: 4), from: 16).isEmpty)
    }

    // MARK: Config

    private func bands(_ json: String) throws -> EventLogConfig {
        try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8)).eventLog
    }

    func testThresholdsFallBackWhenTheyMakeNoSense() throws {
        let standard = EventLogConfig()
        XCTAssertEqual([standard.tempWarmC, standard.tempHotC], [35, 40])
        for bad in [#"{}"#, #"{"eventLog": 7}"#, #"{"eventLog": {"tempWarmC": 24.9, "tempHotC": 40}}"#,
                    #"{"eventLog": {"tempWarmC": 35, "tempHotC": 60.1}}"#, #"{"eventLog": {"tempWarmC": 42, "tempHotC": 42}}"#,
                    #"{"eventLog": {"tempWarmC": 45}}"#, #"{"eventLog": {"tempWarmC": "x", "tempHotC": null}}"#] {
            XCTAssertEqual(try bands(bad), standard, bad)
        }
        let good = try bands(#"{"eventLog": {"tempWarmC": 25, "tempHotC": 60}}"#)
        XCTAssertEqual([good.tempWarmC, good.tempHotC], [25, 60])
        XCTAssertEqual(try bands(#"{"eventLog": {"tempWarmC": 33}}"#).tempHotC, 40)
        let cfg = AppConfig(); cfg.eventLog = good
        XCTAssertEqual(try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(cfg)).eventLog, good)
    }

    func testCustomThresholdsKeepTwoDegreesOfHysteresis() throws {
        let b = try bands(#"{"eventLog": {"tempWarmC": 30, "tempHotC": 31}}"#)
        XCTAssertEqual(EventLog.tempLevel(after: 30, current: .normal, thresholds: b), .warm)
        XCTAssertEqual(EventLog.tempLevel(after: 31, current: .warm, thresholds: b), .hot)
        XCTAssertEqual(EventLog.tempLevel(after: 29, current: .hot, thresholds: b), .hot)
        XCTAssertEqual(EventLog.tempLevel(after: 28.9, current: .hot, thresholds: b), .warm)
        XCTAssertEqual(EventLog.tempLevel(after: 28, current: .warm, thresholds: b), .warm)
        XCTAssertEqual(EventLog.tempLevel(after: 27.9, current: .warm, thresholds: b), .normal)
    }
}

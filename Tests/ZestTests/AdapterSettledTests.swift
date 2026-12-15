import XCTest
@testable import Zest

// v3.3.1: the adapter's settled reading after a plug-in, and voltage as part of the adapter.
// Drives EventLog.batteryEvents with no folder set: no disk, no network, no config load.
final class AdapterSettledTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_788_582_600)   // 2026-09-05T04:30:00Z
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func onPower(_ watts: Int?, _ volts: Double?, _ name: String? = "Charger") -> BatterySnapshot {
        var s = BatterySnapshot(); s.isACPower = true; s.percent = 80
        s.adapterWatts = watts; s.adapterVoltage = volts; s.adapterName = name
        return s
    }
    private let onBattery: BatterySnapshot = { var s = BatterySnapshot(); s.percent = 80; return s }()

    // On battery, then plugged in at 0 s with `first`, then one poll every 8 s from `pollsFrom`.
    private func plugIn(_ log: EventLog, _ first: BatterySnapshot, polls: [BatterySnapshot],
                        pollsFrom: Double = 3) -> [EventLog.Event] {
        var out = log.batteryEvents(onBattery, isPoll: true, at: at(-5))
        out += log.batteryEvents(first, isPoll: false, at: at(0))
        for (i, s) in polls.enumerated() { out += log.batteryEvents(s, isPoll: true, at: at(pollsFrom + Double(i) * 8)) }
        return out
    }
    private func settled(_ watts: Int, _ volts: Double, after seconds: Int, plug: (Int, Double), changed: Bool,
                         settled: Bool = true) -> EventLog.Event {
        .init(event: "adapter_settled", fields: ["watts": watts, "voltageV": volts, "name": "Charger",
                                                 "plugWatts": plug.0, "plugVoltageV": plug.1,
                                                 "secondsAfterPlug": seconds, "changedSincePlug": changed, "settled": settled])
    }

    func testALowFirstReadingIsCorrectedOnceAndIsNotAChange() {
        let low = onPower(94, 20), full = onPower(140, 28)
        // Polls at 3, 11, 19 ... s. The move comes after two equal low polls would have been
        // a silent starting point in v3.3.0.
        let events = plugIn(EventLog(directory: nil), low, polls: [low] + Array(repeating: full, count: 20))
        XCTAssertEqual(events, [
            .init(event: "plugged_in", fields: ["percent": 80, "adapterWatts": 94, "adapterVoltageV": 20.0, "adapterName": "Charger"]),
            settled(140, 28, after: 19, plug: (94, 20), changed: true)])
        // The same when the move comes between the candidate and the poll that should confirm it.
        let late = plugIn(EventLog(directory: nil), low, polls: [low, low] + Array(repeating: full, count: 20))
        XCTAssertEqual(late.map(\.event), ["plugged_in", "adapter_settled"])
        XCTAssertEqual(late.last, settled(140, 28, after: 27, plug: (94, 20), changed: true))
    }

    func testASteadyAdapterSettlesUnchanged() {
        let full = onPower(140, 28)
        let events = plugIn(EventLog(directory: nil), full, polls: Array(repeating: full, count: 20))
        XCTAssertEqual(events.map(\.event), ["plugged_in", "adapter_settled"])
        XCTAssertEqual(events.last, settled(140, 28, after: 19, plug: (140, 28), changed: false))
    }

    func testAReadingThatNeverHoldsIsWrittenAsNotSettled() {
        let a = onPower(94, 20), b = onPower(140, 28)
        let log = EventLog(directory: nil)
        let events = plugIn(log, a, polls: [a, b, a, b, a])      // 3, 11, 19, 27, 35 s
        XCTAssertEqual(events.map(\.event), ["plugged_in", "adapter_settled"])
        XCTAssertEqual(events.last, settled(94, 20, after: 35, plug: (94, 20), changed: false, settled: false))
        // What was written is the starting point, so the adapter settling later is a change.
        XCTAssertTrue(log.batteryEvents(b, isPoll: true, at: at(43)).isEmpty)
        XCTAssertEqual(log.batteryEvents(b, isPoll: true, at: at(51)), [.init(event: "power_source_changed", fields: [
            "fromWatts": 94, "toWatts": 140, "fromVoltageV": 20.0, "toVoltageV": 28.0,
            "fromName": "Charger", "toName": "Charger", "percent": 80])])
    }

    func testAgreementCountsOnlyUpToThirtySeconds() {
        let a = onPower(94, 20), b = onPower(140, 28)
        let onTime = plugIn(EventLog(directory: nil), a, polls: [a, a, b, b], pollsFrom: 6)       // 6, 14, 22, 30 s
        XCTAssertEqual(onTime.last, settled(140, 28, after: 30, plug: (94, 20), changed: true))
        let tooLate = plugIn(EventLog(directory: nil), a, polls: [a, a, b, b], pollsFrom: 7)      // 7, 15, 23, 31 s
        XCTAssertEqual(tooLate.last, settled(140, 28, after: 31, plug: (94, 20), changed: true, settled: false))
    }

    func testOnlyVoltageChanging() {
        let log = EventLog(directory: nil)
        let twenty = onPower(94, 20), twentyEight = onPower(94, 28)
        _ = plugIn(log, twenty, polls: [twenty, twenty, twenty])
        XCTAssertTrue(log.batteryEvents(twentyEight, isPoll: true, at: at(100)).isEmpty, "one poll is a flicker")
        XCTAssertTrue(log.batteryEvents(twenty, isPoll: true, at: at(108)).isEmpty)
        XCTAssertTrue(log.batteryEvents(twentyEight, isPoll: true, at: at(116)).isEmpty)
        XCTAssertEqual(log.batteryEvents(twentyEight, isPoll: true, at: at(124)), [.init(event: "power_source_changed", fields: [
            "fromWatts": 94, "toWatts": 94, "fromVoltageV": 20.0, "toVoltageV": 28.0,
            "fromName": "Charger", "toName": "Charger", "percent": 80])])
        // And during settling it makes the plug-in reading a changed one.
        let events = plugIn(EventLog(directory: nil), twenty, polls: [twentyEight, twentyEight, twentyEight])
        XCTAssertEqual(events.last, settled(94, 28, after: 19, plug: (94, 20), changed: true))
    }

    func testAVoltageWobbleIsNotAChange() {
        let log = EventLog(directory: nil)
        let a = onPower(94, 19.94), b = onPower(94, 19.96)       // logged as 19.9 and 20.0
        let events = plugIn(log, a, polls: [b, a, b])
        XCTAssertEqual(events.first?.fields["adapterVoltageV"] as? Double, 19.9)
        XCTAssertEqual(events.last, settled(94, 20, after: 19, plug: (94, 19.9), changed: false))
        for s in stride(from: 27.0, to: 300, by: 8) {
            XCTAssertTrue(log.batteryEvents(s < 100 ? a : onPower(94, 20.4), isPoll: true, at: at(s)).isEmpty)
        }
        // A slow drift is still measured from what was logged.
        XCTAssertTrue(log.batteryEvents(onPower(94, 20.6), isPoll: true, at: at(300)).isEmpty)
        XCTAssertEqual(log.batteryEvents(onPower(94, 20.6), isPoll: true, at: at(308)).first?.fields["fromVoltageV"] as? Double, 20)
    }

    func testSleepingSoonAfterThePlugInStartsTheWaitAgain() {
        let log = EventLog(directory: nil)
        let low = onPower(94, 20), full = onPower(140, 28)
        XCTAssertEqual(plugIn(log, low, polls: [low, low]).map(\.event), ["plugged_in"])      // asleep after 11 s
        var events: [EventLog.Event] = []
        for s in [3600.0, 3608, 3616] { events += log.batteryEvents(full, isPoll: true, at: at(s)) }
        XCTAssertTrue(events.isEmpty, "no giving up at the first poll after waking")
        events += log.batteryEvents(full, isPoll: true, at: at(3624))
        XCTAssertEqual(events, [settled(140, 28, after: 3624, plug: (94, 20), changed: true)])
    }

    func testUnpluggingFirstWritesNoSettledLine() {
        let log = EventLog(directory: nil)
        let low = onPower(94, 20)
        var events = plugIn(log, low, polls: [low])              // poll at 3 s
        events += log.batteryEvents(onBattery, isPoll: false, at: at(9))
        for s in stride(from: 11.0, to: 60, by: 8) { events += log.batteryEvents(onBattery, isPoll: true, at: at(s)) }
        XCTAssertEqual(events.map(\.event), ["plugged_in", "unplugged"])
        XCTAssertNil(events.last?.fields["adapterVoltageV"], "unplugged is unchanged")
    }

    func testAReplugStartsAgainAndItsLineIsNotRateLimited() {
        let log = EventLog(directory: nil)
        var limiter = EventLog.RateLimiter()
        let low = onPower(94, 20), full = onPower(140, 28)
        XCTAssertEqual(plugIn(log, low, polls: [low, low, low]).last, settled(94, 20, after: 19, plug: (94, 20), changed: false))
        _ = log.batteryEvents(onBattery, isPoll: false, at: at(25))
        var again = log.batteryEvents(full, isPoll: false, at: at(30))
        for s in [35.0, 43, 51, 59] { again += log.batteryEvents(full, isPoll: true, at: at(s)) }
        XCTAssertEqual(again.map(\.event), ["plugged_in", "adapter_settled"], "a replug is not a change")
        XCTAssertEqual(again.last, settled(140, 28, after: 21, plug: (140, 28), changed: false))
        XCTAssertTrue(limiter.allows("adapter_settled", at: at(19)))
        XCTAssertTrue(limiter.allows("adapter_settled", at: at(51)))
    }

    func testShortWakesDoNotPutTheLineOffForEver() {
        let log = EventLog(directory: nil)
        let low = onPower(94, 20), full = onPower(140, 28)
        var events = plugIn(log, low, polls: [low])
        for s in [1800.0, 1808] { events += log.batteryEvents(low, isPoll: true, at: at(s)) }      // one short wake
        XCTAssertEqual(events.map(\.event), ["plugged_in"])
        events = log.batteryEvents(low, isPoll: true, at: at(3600))                                // and another
        XCTAssertEqual(events, [settled(94, 20, after: 3600, plug: (94, 20), changed: false, settled: false)])
        // The change tracker is running again.
        _ = log.batteryEvents(full, isPoll: true, at: at(3608))
        XCTAssertEqual(log.batteryEvents(full, isPoll: true, at: at(3616)).map(\.event), ["power_source_changed"])
    }

    func testWakingUpPluggedInIsNotAGap() {
        // The last poll was before the sleep; the plug-in is seen as the Mac wakes.
        let log = EventLog(directory: nil)
        let full = onPower(140, 28)
        _ = log.batteryEvents(onBattery, isPoll: true, at: at(-7200))
        var events = log.batteryEvents(full, isPoll: false, at: at(0))
        for s in [5.0, 13, 21] { events += log.batteryEvents(full, isPoll: true, at: at(s)) }
        XCTAssertEqual(events.last, settled(140, 28, after: 21, plug: (140, 28), changed: false))
    }

    func testTheClockSetBackDoesNotHoldTheLine() {
        let log = EventLog(directory: nil)
        let full = onPower(140, 28)
        _ = plugIn(log, full, polls: [full])
        var events: [EventLog.Event] = []
        for s in stride(from: -1800.0, through: -1776, by: 8) { events += log.batteryEvents(full, isPoll: true, at: at(s)) }
        XCTAssertEqual(events, [settled(140, 28, after: 0, plug: (140, 28), changed: false)])
    }

    func testANameMissingOnOnePollDoesNotStopItSettling() {
        let low = onPower(94, 20), full = onPower(140, 28)
        let events = plugIn(EventLog(directory: nil), low, polls: [low, low, onPower(140, 28, nil), full, full, full])
        XCTAssertEqual(events.map(\.event), ["plugged_in", "adapter_settled"])
        XCTAssertEqual(events.last, settled(140, 28, after: 27, plug: (94, 20), changed: true))
    }

    func testNoChangeIsWrittenWhileTheReadingIsStillSettling() {
        // Two polls with a new name and no rating are a change to the change tracker, but not
        // a settled reading. It must stay quiet until the settled line.
        let low = onPower(94, 20), other = onPower(nil, nil, "Dock")
        let events = plugIn(EventLog(directory: nil), low, polls: [low, low, other, other, other])
        XCTAssertEqual(events.map(\.event), ["plugged_in", "adapter_settled"])
        XCTAssertEqual(events.last, settled(94, 20, after: 35, plug: (94, 20), changed: false, settled: false))
    }

    func testANameWithNoRatingNeverEndsTheWait() {
        let low = onPower(94, 20), full = onPower(140, 28), nameOnly = onPower(nil, nil)
        // At the second gap after the plug-in only the name is there yet.
        let log = EventLog(directory: nil)
        var events = plugIn(log, low, polls: [low])
        for s in [1800.0, 3600] { events += log.batteryEvents(nameOnly, isPoll: true, at: at(s)) }
        XCTAssertEqual(events.map(\.event), ["plugged_in"])
        XCTAssertEqual(log.batteryEvents(full, isPoll: true, at: at(3608)),
                       [settled(140, 28, after: 3608, plug: (94, 20), changed: true, settled: false)])
        // And on every other poll.
        let mixed = plugIn(EventLog(directory: nil), low, polls: [low, low, nameOnly, full, nameOnly])
        XCTAssertEqual(mixed.last, settled(140, 28, after: 35, plug: (94, 20), changed: true, settled: false))
    }

    // Whatever is read around a plug-in, the log ends on the adapter that is there, with one
    // settled line per plug-in and no change before it.
    func testTheLogAlwaysEndsOnTheRealRating() {
        var seed: UInt64 = 20_261_215
        func pick(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1; return Int(seed >> 33) % n }
        let readings = [onPower(94, 20), onPower(140, 28), onPower(15, 5), onPower(98, 20, nil), onPower(nil, nil), onPower(nil, nil, nil)]
        let last = onPower(140, 28)
        for run in 0..<3000 {
            let log = EventLog(directory: nil)
            var events = log.batteryEvents(onBattery, isPoll: true, at: at(-5))
            events += log.batteryEvents(readings[pick(6)], isPoll: false, at: at(0))
            var t = Double(pick(8)) + 0.5
            for _ in 0..<pick(12) {
                events += log.batteryEvents(readings[pick(6)], isPoll: true, at: at(t))
                t += pick(6) == 0 ? 3600 : 8
            }
            for _ in 0..<20 { events += log.batteryEvents(last, isPoll: true, at: at(t)); t += 8 }
            XCTAssertEqual(Array(events.map(\.event).prefix(2)), ["plugged_in", "adapter_settled"], "run \(run)")
            XCTAssertEqual(events.filter { $0.event == "adapter_settled" }.count, 1, "run \(run)")
            let end = events.last?.fields ?? [:]
            XCTAssertEqual((end["toWatts"] ?? end["watts"]) as? Int, 140, "run \(run)")
            XCTAssertEqual((end["toVoltageV"] ?? end["voltageV"]) as? Double, 28, "run \(run)")
        }
    }

    func testStartingOnPowerIsNotAPlugIn() {
        let log = EventLog(directory: nil)
        let full = onPower(140, 28)
        var events = log.batteryEvents(full, isPoll: false, at: at(0))
        for s in stride(from: 3.0, to: 120, by: 8) { events += log.batteryEvents(full, isPoll: true, at: at(s)) }
        XCTAssertTrue(events.isEmpty)
    }

    func testMissingValuesAreLeftOutAndProveNothing() {
        // A dock that reports no name, and no volts at the instant of the plug-in.
        let log = EventLog(directory: nil)
        let dock = onPower(140, 28, nil)
        let events = plugIn(log, onPower(140, nil, nil), polls: [dock, dock, dock])
        XCTAssertEqual(events, [
            .init(event: "plugged_in", fields: ["percent": 80, "adapterWatts": 140]),
            .init(event: "adapter_settled", fields: ["watts": 140, "voltageV": 28.0, "plugWatts": 140, "secondsAfterPlug": 19,
                                                     "changedSincePlug": false, "settled": true])])
        // Nothing read at all writes nothing; the first reading after the 30 s is written as it is.
        let blank = onPower(nil, nil, nil)
        let late = plugIn(EventLog(directory: nil), blank, polls: Array(repeating: blank, count: 6) + [dock, dock, dock])
        XCTAssertEqual(late.map(\.event), ["plugged_in", "adapter_settled"])
        XCTAssertEqual(late.last, .init(event: "adapter_settled", fields: ["watts": 140, "voltageV": 28.0, "secondsAfterPlug": 51,
                                                                           "changedSincePlug": false, "settled": false]))
        // A poll that reads nothing at the 30 s mark does not hide the reading before it.
        let gap = plugIn(EventLog(directory: nil), dock, polls: [dock, blank, blank, dock, blank])
        XCTAssertEqual(gap.last?.fields["watts"] as? Int, 140)
        XCTAssertEqual(gap.last?.fields["settled"] as? Bool, false)
    }
}

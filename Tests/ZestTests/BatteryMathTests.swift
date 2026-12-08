import XCTest
@testable import Zest

// Battery snapshot math and the health projection, both pure.
final class BatteryMathTests: XCTestCase {
    func testBatteryWattsSignFollowsAmperage() {
        var s = BatterySnapshot(); s.voltageV = 12.0; s.amperageMA = -1500
        XCTAssertEqual(s.batteryWatts, -18.0, accuracy: 0.001)
        XCTAssertEqual(s.batteryPowerState, "discharging")
        s.amperageMA = 2000
        XCTAssertEqual(s.batteryWatts, 24.0, accuracy: 0.001)
        XCTAssertEqual(s.batteryPowerState, "charging")
        s.amperageMA = 20
        XCTAssertEqual(s.batteryPowerState, "idle")
    }

    // Live values from 2026-12-08 12:31 on a 140 W adapter, battery idle at 80 percent:
    // SystemPowerIn 13977 mW. v3.1.2 showed the adapter rating (140.0 W) here.
    func testSystemWattsOnAdapterIsPowerInNotTheRating() {
        var s = BatterySnapshot(); s.isACPower = true; s.adapterWatts = 140
        s.voltageV = 12.314; s.amperageMA = 0; s.systemPowerInWatts = 13.977
        XCTAssertEqual(s.systemWatts ?? -1, 13.977, accuracy: 0.001)
        XCTAssertFalse(s.adapterUnderpowered)
    }

    // While charging, the watts going into the battery come off the power coming in. The
    // sign of SystemPowerIn while charging is TO VERIFY on a live read (CHANGELOG 3.2.0).
    func testSystemWattsOnAdapterSubtractsChargeGoingIntoBattery() {
        var s = BatterySnapshot(); s.isACPower = true; s.adapterWatts = 96
        s.voltageV = 12.0; s.amperageMA = 2000       // 24 W into the battery
        s.systemPowerInWatts = 60
        XCTAssertEqual(s.systemWatts ?? -1, 36.0, accuracy: 0.001)
        XCTAssertFalse(s.adapterUnderpowered)
    }

    func testSystemWattsUnknownOnAdapterWithoutPowerIn() {
        var s = BatterySnapshot(); s.isACPower = true; s.adapterWatts = 140
        s.voltageV = 12.3; s.amperageMA = 0
        XCTAssertNil(s.systemWatts)
        XCTAssertFalse(s.adapterUnderpowered)
    }

    // Just plugged in: SystemPowerIn still holds the 0 it read on battery while 60 W goes
    // into the battery. That is stale, so unknown, never "0.0W".
    func testSystemWattsUnknownWhilePowerInIsStaleAfterPlugIn() {
        var s = BatterySnapshot(); s.isACPower = true; s.adapterWatts = 140
        s.voltageV = 12.0; s.amperageMA = 5000; s.systemPowerInWatts = 0
        XCTAssertNil(s.systemWatts)
        s.systemPowerInWatts = 40                    // stale low value, less than the charge
        XCTAssertNil(s.systemWatts)
    }

    // Live values from 2026-12-08 13:05 on battery: 12253 mV, -515 mA, SystemLoad 6310 mW.
    func testSystemWattsOnBatteryEqualsDischarge() {
        var s = BatterySnapshot(); s.isACPower = false
        s.voltageV = 12.253; s.amperageMA = -515; s.systemPowerInWatts = 0
        XCTAssertEqual(s.systemWatts ?? -1, 6.31, accuracy: 0.01)
    }

    func testAdapterUnderpoweredWhenBatteryDrainsOnAC() {
        var s = BatterySnapshot(); s.isACPower = true; s.adapterWatts = 30
        s.voltageV = 12.0; s.amperageMA = -500       // still discharging while plugged in
        XCTAssertTrue(s.adapterUnderpowered)
    }

    func testAdapterUnderpoweredWhenDrawNearsTheRating() {
        var s = BatterySnapshot(); s.isACPower = true; s.adapterWatts = 30
        s.voltageV = 12.0; s.amperageMA = 0; s.systemPowerInWatts = 29
        XCTAssertTrue(s.adapterUnderpowered)
        s.systemPowerInWatts = 20
        XCTAssertFalse(s.adapterUnderpowered)
    }

    func testServiceRecommendedFromConditionOrCapacity() {
        var s = BatterySnapshot()
        XCTAssertFalse(s.serviceRecommended)
        s.condition = "Service Recommended"
        XCTAssertTrue(s.serviceRecommended)
        s.condition = "Normal"; s.maxCapacityPercent = 79
        XCTAssertTrue(s.serviceRecommended)
        s.maxCapacityPercent = 80
        XCTAssertFalse(s.serviceRecommended)
    }

    func testThermalStateLabelAndElevation() {
        var s = BatterySnapshot()
        XCTAssertEqual(s.thermalLabel, "Nominal")
        XCTAssertFalse(s.thermalIsElevated)
        s.thermalState = .fair
        XCTAssertEqual(s.thermalLabel, "Fair")
        XCTAssertTrue(s.thermalIsElevated)
        XCTAssertEqual(BatterySnapshot.thermalLabel(.serious), "Serious")
        XCTAssertEqual(BatterySnapshot.thermalLabel(.critical), "Critical")
        XCTAssertEqual(EventLog.name(.critical), "critical", "event feed uses the lowercase form")
    }

    private func sample(day: String, daysAgo: Double, cap: Int?, cycles: Int?) -> BatteryHistory.Sample {
        BatteryHistory.Sample(day: day, maxCapacity: cap, cycles: cycles, tempC: nil,
                              ts: Date().timeIntervalSince1970 - daysAgo * 86400)
    }

    func testProjectionNeedsTwoCapacityPoints() {
        let p = BatteryHistory.projection(of: [sample(day: "2026-01-01", daysAgo: 10, cap: 95, cycles: 10)])
        XCTAssertNil(p.perMonthCycles)
        XCTAssertNil(p.monthsTo80)
    }

    func testProjectionDecliningCapacityGivesMonthsTo80() {
        // 100 -> 90 over 300 days: 1 point per 30 days, so 10 points to 80 is ~10 months.
        let p = BatteryHistory.projection(of: [
            sample(day: "2025-11-01", daysAgo: 300, cap: 100, cycles: 100),
            sample(day: "2026-09-01", daysAgo: 0, cap: 90, cycles: 200)
        ])
        XCTAssertEqual(p.monthsTo80, 10)
        XCTAssertEqual(p.perMonthCycles ?? -1, 10.0, accuracy: 0.05)
    }

    // Audit Z-B11. Capacity fell one point a month for six months, but the very first stored
    // reading was low (95). A line through the first and last samples only is flat, so no
    // date was shown. The least-squares line through all seven: slope -300/25200 points a
    // day, 96.07 at the newest sample, 1350 days to 80, so 45 months.
    func testProjectionFitsEverySampleNotJustTheEnds() {
        let caps = [95, 100, 99, 98, 97, 96, 95]
        let series = caps.enumerated().map { i, cap in
            sample(day: "m\(i)", daysAgo: Double(6 - i) * 30, cap: cap, cycles: nil)
        }
        XCTAssertEqual(BatteryHistory.projection(of: series).monthsTo80, 45)
    }

    func testProjectionIgnoresOneLowReadingAtTheEnd() {
        // Exactly one point a month from 99 for ten months, then a one-day low reading (85)
        // as the newest sample. First-and-last made that 4 months; the fit says 7, nearer
        // the ten-month trend.
        var series = (0..<10).map { i in
            sample(day: "m\(i)", daysAgo: Double(10 - i) * 30 + 1, cap: 99 - i, cycles: nil)
        }
        series.append(sample(day: "m10", daysAgo: 0, cap: 85, cycles: nil))
        XCTAssertEqual(BatteryHistory.projection(of: series).monthsTo80, 7)
    }

    // Review round 1: daily samples can sit minutes apart across midnight UTC. Under a day of
    // spread gives no projection (the old line clamped it to a day; a bare fit gave 0 months).
    func testProjectionNeedsADayOfSpread() {
        let p = BatteryHistory.projection(of: [
            sample(day: "2026-10-28", daysAgo: 4.0 / 1440, cap: 100, cycles: 10),
            sample(day: "2026-10-29", daysAgo: 0, cap: 99, cycles: 10)
        ])
        XCTAssertNil(p.monthsTo80)
    }

    // Review round 2: no capacity trend must not blank the cycle rate, which has its own data.
    func testCycleRateSurvivesWithoutACapacityTrend() {
        let p = BatteryHistory.projection(of: [
            sample(day: "2026-09-19", daysAgo: 40, cap: nil, cycles: 10),
            sample(day: "2026-10-28", daysAgo: 4.0 / 1440, cap: 100, cycles: 29),
            sample(day: "2026-10-29", daysAgo: 0, cap: 99, cycles: 30)
        ])
        XCTAssertNil(p.monthsTo80)
        XCTAssertEqual(p.perMonthCycles ?? -1, 15.0, accuracy: 0.05)
    }

    func testProjectionFlatCapacityHasNoDate() {
        let p = BatteryHistory.projection(of: [
            sample(day: "2026-08-01", daysAgo: 30, cap: 92, cycles: 50),
            sample(day: "2026-09-01", daysAgo: 0, cap: 92, cycles: 60)
        ])
        XCTAssertNil(p.monthsTo80)
        XCTAssertEqual(p.perMonthCycles ?? -1, 10.0, accuracy: 0.05)
    }
}

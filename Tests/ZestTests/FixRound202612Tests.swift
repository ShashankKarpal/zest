import XCTest
@testable import Zest

// The 2026-12 fix round (review _audits/zest-review-2026-12, items Z01 to Z23). Pure tests:
// no disk, no network, no config load.
final class FixRound202612Tests: XCTestCase {

    // Z01: the registry's PowerTelemetryData.SystemPowerIn (mW) becomes systemPowerInWatts.
    func testRegistryReadsSystemPowerIn() {
        var s = BatterySnapshot()
        BatteryService.apply(registry: ["ExternalConnected": true,
                                        "AdapterDetails": ["Watts": 140] as [String: Any],
                                        "PowerTelemetryData": ["SystemPowerIn": 13977, "SystemLoad": 13977] as [String: Any]],
                             to: &s)
        XCTAssertEqual(s.systemPowerInWatts ?? -1, 13.977, accuracy: 0.0001)
        XCTAssertEqual(s.adapterWatts, 140)

        var t = BatterySnapshot()
        BatteryService.apply(registry: ["ExternalConnected": true, "AdapterDetails": ["Watts": 140] as [String: Any]], to: &t)
        XCTAssertNil(t.systemPowerInWatts)
        XCTAssertNil(t.systemWatts)
    }

    // Z12: the registry fallback reads the macOS 27 layout (values from this Mac).
    func testRegistryHealthFallbackReadsMacOS27Layout() {
        let h = BatteryService.health(fromRegistry: [
            "CycleCount": 59,
            "BatteryData": ["DesignCapacity": 8579, "FullChargeCapacity": 8160] as [String: Any]])
        XCTAssertEqual(h.cycles, 59)
        XCTAssertEqual(h.maxCap, 95)
    }

    // Z03
    func testRingCaptionHasAPluggedInState() {
        var s = BatterySnapshot()
        XCTAssertEqual(CommandCenterView.ringCaption(s), "ON BATTERY")
        s.isACPower = true
        XCTAssertEqual(CommandCenterView.ringCaption(s), "PLUGGED IN")
        s.isCharging = true
        XCTAssertEqual(CommandCenterView.ringCaption(s), "CHARGING")
    }

    // Z20: one VoiceOver sentence for the Power Flow row.
    func testPowerFlowSpokenSummary() {
        var s = BatterySnapshot(); s.isACPower = true; s.adapterWatts = 140; s.percent = 80
        s.voltageV = 12.3; s.amperageMA = 0; s.systemPowerInWatts = 13.9
        XCTAssertEqual(PowerFlowView.spokenSummary(s),
                       "Power flow. Adapter rated 140 watts, battery 80 percent, idle, system drawing 13.9 watts.")
        s.systemPowerInWatts = nil
        XCTAssertTrue(PowerFlowView.spokenSummary(s).hasSuffix("system draw unknown."))
    }

    // Z02: other processes keep their own names; only what Zest started is left out.
    func testPowermetricsParseKeepsOtherShellsUnderTheirOwnNames() {
        let out = """
        *** Running tasks ***

        Name                               ID     CPU ms/s  User%  Deadlines (<2 ms, 2-5 ms)  Wakeups (Intr, Pkg idle)
        bash                               4001   250.00    90.00  0.00    0.00               1.00    0.00
        grep                               4002   40.00     95.00  0.00    0.00               0.00    0.00
        bash                               5001   30.00     90.00  0.00    0.00               0.00    0.00
        sudo                               5002   2.00      50.00  0.00    0.00               0.00    0.00
        powermetrics                       5003   80.00     40.00  0.00    0.00               2.00    0.00
        Zest                               777    12.00     60.00  0.00    0.00               3.00    0.00
        Foo 2                              9000   3.00      60.00  0.00    0.00               0.00    0.00
        ALL_TASKS                          -2     500.00    70.00  0.00    0.00               9.00    0.00
        """
        let own: Set<Int32> = [5001, 5002]
        let t = EnergySampler.parsePowermetrics(out, mapped: { EnergySampler.mapped($0, pid: $1, ownPIDs: own, selfPID: 777) })
        XCTAssertEqual(t?["bash"] ?? -1, 250, accuracy: 0.001)   // pid 4001 only
        XCTAssertEqual(t?["grep"] ?? -1, 40, accuracy: 0.001)
        XCTAssertNil(t?["sudo"])
        XCTAssertNil(t?["powermetrics"])
        XCTAssertNil(t?["Zest"])                                  // measured separately
        XCTAssertNil(t?["ALL_TASKS"])
        XCTAssertEqual(t?["Foo 2"] ?? -1, 3, accuracy: 0.001)   // a number in the name is not the pid
    }

    // Z07: ps reports percent of one core; the ms/s scale has one core at 1000.
    func testPSFallbackIsScaledToMsPerSecond() {
        let out = """
          PID  %CPU COMM
         4001 100.0 Google Chrome Helper
         5001  50.0 bash
         4002   0.0 idle thing
        """
        let t = EnergySampler.parsePS(out, mapped: { EnergySampler.mapped($0, pid: $1, ownPIDs: [5001], selfPID: 777) })
        XCTAssertEqual(t["Google Chrome Helper"] ?? -1, 1000, accuracy: 0.001)
        XCTAssertNil(t["bash"])
        XCTAssertNil(t["idle thing"])
        XCTAssertEqual(EnergyGrade.app(t["Google Chrome Helper"] ?? 0), .red)
    }

    func testOwnCostIsMsPerSecondOverTheInterval() {
        XCTAssertEqual(EnergySampler.msPerSecond(cpuSeconds: 0.12, over: 12) ?? -1, 10, accuracy: 0.0001)
        XCTAssertNil(EnergySampler.msPerSecond(cpuSeconds: 0.1, over: 0.5))
        XCTAssertGreaterThan(EnergySampler.ownCPUSeconds(), 0)
    }

    // Z15: names are plain Swift strings, and loaded keys keep their values.
    func testAppNameAndNativeKeys() {
        XCTAssertEqual(EnergySampler.appName(from: "/Applications/Safari.app/Contents/MacOS/Safari"), "Safari")
        XCTAssertEqual(EnergySampler.appName(from: "/usr/libexec/searchpartyd"), "searchpartyd")
        XCTAssertEqual(EnergySampler.appName(from: "kernel_task"), "kernel_task")
        let bridged = (["2026-12-08-08": ["Zest": 11.0]] as NSDictionary) as! [String: [String: Double]]
        XCTAssertEqual(EnergySampler.nativeKeys(bridged), ["2026-12-08-08": ["Zest": 11.0]])
    }

    // Z08: ioreg -a output is XML; names come from the entry or its nearest ancestor.
    func testHIDBatteriesFromIoregPlist() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><array>
          <dict><key>Product</key><string>Magic Mouse</string><key>BatteryPercent</key><integer>25</integer></dict>
          <dict><key>BluetoothProductName</key><string>Magic Keyboard</string>
            <key>IORegistryEntryChildren</key><array>
              <dict><key>BatteryPercent</key><integer>100</integer></dict>
            </array></dict>
          <dict><key>Product</key><string>Broken</string><key>BatteryPercent</key><integer>250</integer></dict>
        </array></plist>
        """
        let found = DevicesService.hidBatteries(fromPlist: Data(xml.utf8))
        XCTAssertEqual(found.map(\.name), ["Magic Mouse", "Magic Keyboard"])
        XCTAssertEqual(found.map(\.battery), [25, 100])
        XCTAssertTrue(DevicesService.hidBatteries(fromPlist: Data("not a plist".utf8)).isEmpty)
    }

    // Z09: ISO week names at the year end.
    func testWeeklyReportUsesISOWeeks() {
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
            var c = DateComponents(); c.year = y; c.month = m; c.day = d; c.hour = 12
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeKeys.utc
            return cal.date(from: c)!
        }
        let utc = TimeKeys.utc
        XCTAssertEqual(TimeKeys.isoWeekKey(day(2026, 1, 1), zone: utc), "2026-W01")
        XCTAssertEqual(TimeKeys.isoWeekKey(day(2026, 12, 29), zone: utc), "2026-W53")
        XCTAssertEqual(TimeKeys.isoWeekKey(day(2027, 1, 1), zone: utc), "2026-W53")
        XCTAssertEqual(TimeKeys.isoWeekKey(day(2027, 1, 4), zone: utc), "2027-W01")
        // Sunday 3 Jan 2027 22:00 UTC is already Monday 02:00 in Dubai: the new week there.
        let lateSunday = day(2027, 1, 3).addingTimeInterval(10 * 3600)
        XCTAssertEqual(TimeKeys.isoWeekKey(lateSunday, zone: utc), "2026-W53")
        XCTAssertEqual(TimeKeys.isoWeekKey(lateSunday, zone: TimeZone(identifier: "Asia/Dubai")!), "2027-W01")
    }

    // Z10: one alert at 80 percent with the defaults, and none on the first reading.
    private func silentConfig() -> AppConfig {
        let cfg = AppConfig()
        cfg.quietHours = QuietHours(enabled: true, startHour: 0, endHour: 24, allowCritical: false, criticalPercent: 10)
        return cfg
    }

    func testDefaultsGiveOneAlertAt80() {
        let cfg = silentConfig()
        let history = AlertHistory(url: nil)
        let engine = AlertEngine(config: cfg, overlay: OverlayManager(config: cfg), history: history)
        var s = BatterySnapshot(); s.isACPower = true; s.isCharging = true; s.percent = 79
        engine.evaluateBattery(s)
        s.percent = 80
        engine.evaluateBattery(s)
        XCTAssertEqual(history.entries.map(\.title), ["Charged to 80%"])
    }

    func testFirstReadingAfterLaunchOnlyArms() {
        let cfg = silentConfig()
        cfg.alerts = cfg.alerts.map { var r = $0; r.enabled = true; return r }   // rising 80 on too
        let history = AlertHistory(url: nil)
        let engine = AlertEngine(config: cfg, overlay: OverlayManager(config: cfg), history: history)
        var s = BatterySnapshot(); s.isACPower = true; s.percent = 85
        engine.evaluateBattery(s)
        XCTAssertTrue(history.entries.isEmpty)
        s.isACPower = false; s.percent = 20
        engine.evaluateBattery(s)                     // a real crossing still fires
        XCTAssertFalse(history.entries.isEmpty)

        let h2 = AlertHistory(url: nil)
        let e2 = AlertEngine(config: cfg, overlay: OverlayManager(config: cfg), history: h2)
        var low = BatterySnapshot(); low.percent = 4   // starts on battery, below critical
        e2.evaluateBattery(low)
        XCTAssertEqual(h2.entries.map(\.title), ["Battery dropped to 5%"])   // lowest critical, once
        low.percent = 3
        e2.evaluateBattery(low)
        XCTAssertEqual(h2.entries.count, 1)

        let h3 = AlertHistory(url: nil)
        let e3 = AlertEngine(config: cfg, overlay: OverlayManager(config: cfg), history: h3)
        var lowAC = BatterySnapshot(); lowAC.percent = 4; lowAC.isACPower = true
        e3.evaluateBattery(lowAC)                     // on the adapter: nothing to warn about yet
        XCTAssertTrue(h3.entries.isEmpty)
        lowAC.isACPower = false                       // unplugged while still critical
        e3.evaluateBattery(lowAC)
        XCTAssertEqual(h3.entries.map(\.title), ["Battery dropped to 5%"])
        e3.evaluateBattery(lowAC)
        XCTAssertEqual(h3.entries.count, 1)

        let h4 = AlertHistory(url: nil)
        let e4 = AlertEngine(config: cfg, overlay: OverlayManager(config: cfg), history: h4)
        var charged = BatterySnapshot(); charged.percent = 4; charged.isACPower = true
        e4.evaluateBattery(charged)
        charged.percent = 30; e4.evaluateBattery(charged)   // charged well past it first
        charged.isACPower = false; e4.evaluateBattery(charged)
        XCTAssertTrue(h4.entries.isEmpty)

        // Charged only to threshold + 1 (not enough to re-arm), unplugged, then drains: the
        // 5 percent alert still comes when it is reached.
        let h5 = AlertHistory(url: nil)
        let e5 = AlertEngine(config: cfg, overlay: OverlayManager(config: cfg), history: h5)
        var edge = BatterySnapshot(); edge.percent = 4; edge.isACPower = true
        e5.evaluateBattery(edge)
        edge.percent = 6; e5.evaluateBattery(edge)
        edge.isACPower = false; e5.evaluateBattery(edge)
        XCTAssertTrue(h5.entries.isEmpty)
        edge.percent = 5; e5.evaluateBattery(edge)
        XCTAssertEqual(h5.entries.map(\.title), ["Battery dropped to 5%"])
    }

    // Energy flags wait 7 days after the ps scale change, in estimate mode only.
    func testMisbehavingWaitsForTheOldScaleToAgeOut() {
        let now = 1_000_000_000.0
        XCTAssertFalse(EnergySampler.misbehaving(current: 80, sevenDayAverage: 8, estimate: true, scaleSince: now - 86400, now: now))
        XCTAssertTrue(EnergySampler.misbehaving(current: 80, sevenDayAverage: 8, estimate: false, scaleSince: now - 86400, now: now))
        XCTAssertTrue(EnergySampler.misbehaving(current: 80, sevenDayAverage: 8, estimate: true, scaleSince: now - 8 * 86400, now: now))
        XCTAssertTrue(EnergySampler.misbehaving(current: 80, sevenDayAverage: 8, estimate: true, scaleSince: 0, now: now))
        XCTAssertFalse(EnergySampler.misbehaving(current: 80, sevenDayAverage: 50, estimate: false, scaleSince: 0, now: now))
    }

    // Z11
    func testLifecycleDefaultIsTheSameEverywhere() throws {
        let fresh = AppConfig().lifecycle.filter(\.enabled).map(\.event)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8)).lifecycle.filter(\.enabled).map(\.event)
        XCTAssertEqual(fresh, [.chargedAbove80])
        XCTAssertEqual(decoded, [.chargedAbove80])
        XCTAssertEqual(AppConfig().alerts.filter { $0.threshold == 80 && $0.enabled }.count, 0)
    }

    // Z16
    func testHealthHistoryWritesOnlyOnChange() {
        XCTAssertEqual(BatteryHistory.roundedTemp(32.899999999999999), 32.9)
        let a = BatteryHistory.Sample(day: "2026-12-08", maxCapacity: 98, cycles: 59, tempC: 32.9, ts: 1)
        var b = a; b.ts = 2
        XCTAssertTrue(BatteryHistory.sameValues(a, b))
        b.tempC = 33.0
        XCTAssertFalse(BatteryHistory.sameValues(a, b))
    }

    // Z18: with no status button the retry stops after maxBlankRetries.
    func testIconUpdaterSlowsDownWithoutAButtonAndDrawsWhenOneAppears() {
        var queued: [(TimeInterval, () -> Void)] = []
        var drawn = 0
        var drawable = false
        let updater = MenuBarIconUpdater(
            schedule: { delay, work in queued.append((delay, work)) },
            current: { MenuBarIcon(snapshot: BatterySnapshot(), style: MenuBarStyle(), title: nil) },
            setImage: { _ in drawn += 1 },
            setTitle: { _ in },
            canDraw: { drawable })
        updater.updateNow()
        var delays: [TimeInterval] = []
        while delays.count < 40, !queued.isEmpty { let (d, w) = queued.removeFirst(); delays.append(d); w() }
        XCTAssertEqual(delays.filter { $0 == 1 }.count, MenuBarIconUpdater.maxBlankRetries)
        XCTAssertEqual(delays.last, MenuBarIconUpdater.slowRetryInterval)
        XCTAssertEqual(drawn, 0)
        drawable = true                               // the button turns up late
        let (_, w) = queued.removeFirst(); w()
        XCTAssertEqual(drawn, 1)
        XCTAssertTrue(queued.isEmpty)
    }

    // Z21
    func testArcMatchesTheBrowserOnly() {
        XCTAssertEqual(AppIcon.fallbackSymbol(for: "searchpartyd"), "gearshape")
        XCTAssertEqual(AppIcon.fallbackSymbol(for: "Arc"), "globe")
        XCTAssertEqual(AppIcon.fallbackSymbol(for: "Arc Helper"), "globe")
    }
}

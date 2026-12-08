import Foundation
import Combine

// Discovers auxiliary device battery levels using the same three-strategy merge proven
// in the System Vitals fetch.py: ioreg BatteryPercent keys, system_profiler Bluetooth
// walker (device_batteryLevelLeft/Right/Case/Main), and the CoreBluetooth GATT cache
// written by the existing blebattery helper. Duty-cycled with a 30s cache TTL so the
// Bluetooth radio impact stays near zero.
final class DevicesService: ObservableObject {
    @Published private(set) var devices: [AuxDevice] = []

    private var timer: Timer?
    // Optional cache written by the separate blebattery helper (ble-battery repo,
    // OUTPUT_PATH in its main.swift). The old value "~/../tmp/..." expanded to
    // /Users/tmp/..., so this feature had been silently dead (audit 2026-09-02).
    // /tmp is world-writable, so the reader below only trusts a regular file
    // owned by the current user.
    private let bleCachePath = "/tmp/ubersicht-ble-battery.json"
    private let bleCacheTTL: TimeInterval = 900

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
    }
    deinit { timer?.invalidate() }

    func refresh() {
        DispatchQueue.global(qos: .utility).async {
            var merged: [String: AuxDevice] = [:]
            func add(_ d: AuxDevice) {
                let key = d.name.lowercased()
                if let existing = merged[key] {
                    // Prefer the entry with the most detail.
                    let existingFields = [existing.battery, existing.left, existing.right, existing.caseLevel].compactMap { $0 }.count
                    let newFields = [d.battery, d.left, d.right, d.caseLevel].compactMap { $0 }.count
                    if newFields > existingFields { merged[key] = d }
                } else {
                    merged[key] = d
                }
            }
            self.bluetoothDevices().forEach(add)
            self.bleCacheDevices().forEach(add)
            self.hidDevices().forEach(add)

            let list = merged.values.sorted { $0.sortLevel < $1.sortLevel }
            DispatchQueue.main.async { self.devices = list }
        }
    }

    // MARK: system_profiler SPBluetoothDataType (shared snapshot, see BluetoothInventory)
    private func bluetoothDevices() -> [AuxDevice] {
        guard let obj = BluetoothInventory.shared.snapshot() else { return [] }
        var found: [AuxDevice] = []
        func level(_ v: Any?) -> Int? {
            guard let s = v as? String else { return v as? Int }
            let digits = s.filter { $0.isNumber }
            return Int(digits)
        }
        func walk(_ any: Any, name: String?) {
            if let dict = any as? [String: Any] {
                let main = level(dict["device_batteryLevelMain"])
                let l = level(dict["device_batteryLevelLeft"])
                let r = level(dict["device_batteryLevelRight"])
                let c = level(dict["device_batteryLevelCase"])
                if (main != nil || l != nil || r != nil || c != nil), let name = name {
                    found.append(AuxDevice(name: name, battery: main, left: l, right: r, caseLevel: c, source: "bt"))
                }
                for (k, v) in dict {
                    if v is [String: Any] { walk(v, name: k) }
                    else if v is [Any] { walk(v, name: name) }
                }
            } else if let arr = any as? [Any] {
                for item in arr { walk(item, name: name) }
            }
        }
        walk(obj, name: nil)
        return found
    }

    // MARK: blebattery JSON cache (CoreBluetooth GATT 0x180F)
    private func bleCacheDevices() -> [AuxDevice] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: bleCachePath),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let mod = attrs[.modificationDate] as? Date,
              Date().timeIntervalSince(mod) < bleCacheTTL,
              let data = FileManager.default.contents(atPath: bleCachePath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["devices"] as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            guard let name = d["name"] as? String, let batt = d["battery"] as? Int, (0...100).contains(batt) else { return nil }
            return AuxDevice(name: name, battery: batt, left: nil, right: nil, caseLevel: nil, source: "ble")
        }
    }

    // MARK: ioreg HID walker
    // ioreg -a prints an XML property list (an array of registry entries, each with its
    // children under IORegistryEntryChildren). Up to v3.1.2 this output went through a regex
    // for the text form ("Product" = "..."), which never matches XML, so this path found
    // nothing (review 2026-12-08: 21 Product keys, 0 matches).
    private func hidDevices() -> [AuxDevice] {
        var found: [AuxDevice] = []
        var seen = Set<String>()
        func scan(_ arguments: [String]) {
            let out = Shell.exec("/usr/sbin/ioreg", arguments, timeout: 6)
            for (name, val) in Self.hidBatteries(fromPlist: Data(out.utf8)) {
                let key = name.lowercased()
                if !seen.contains(key) { seen.insert(key); found.append(AuxDevice(name: name, battery: val, left: nil, right: nil, caseLevel: nil, source: "hid")) }
            }
        }
        scan(["-r", "-k", "BatteryPercent", "-a"])
        if found.isEmpty { scan(["-a", "-l", "-r", "-c", "AppleHSBluetoothDevice"]) }
        return found
    }

    // Every (name, battery percent) pair in an ioreg -a plist. The name is the entry's own
    // Product or BluetoothProductName, else the nearest ancestor's. Pure, for tests.
    static func hidBatteries(fromPlist data: Data) -> [(name: String, battery: Int)] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return [] }
        var out: [(name: String, battery: Int)] = []
        func walk(_ node: Any, inherited: String?) {
            if let list = node as? [Any] { list.forEach { walk($0, inherited: inherited) }; return }
            guard let d = node as? [String: Any] else { return }
            let name = (d["Product"] as? String) ?? (d["BluetoothProductName"] as? String) ?? inherited
            let battery = (d["BatteryPercent"] as? Int) ?? (d["BatteryPercentage"] as? Int)
            if let name, let battery, (0...100).contains(battery) { out.append((name, battery)) }
            if let kids = d["IORegistryEntryChildren"] { walk(kids, inherited: name) }
        }
        walk(root, inherited: nil)
        return out
    }
}

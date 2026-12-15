import SwiftUI

// Live animated power flow: adapter -> battery -> Mac. The adapter node shows its rating
// (AdapterDetails.Watts), the battery node Voltage x InstantAmperage, and the system node
// the real draw (BatterySnapshot.systemWatts; "--" when unknown). Dots always run from the
// adapter toward the Mac, the way the power goes; on battery the battery feeds the Mac, so
// that link still runs left to right. Reduce Motion stops the dots.
//
// Core Animation moves the dots (FlowDots). Never drive them from SwiftUI: an endless
// `withAnimation` in onAppear made the dropdown collapse and regrow every 1.2 s
// (2026-10-29), and a TimelineView redrew them from the app at 12 percent CPU (2026-12-15).
struct PowerFlowView: View {
    let snap: BatterySnapshot
    // False stops the dots. The Command Center window is kept between opens.
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let adapterW = Double(snap.adapterWatts ?? 0)
        let battW = snap.batteryWatts
        let systemW = snap.systemWatts

        return VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 0) {
                node(icon: "powerplug.fill", label: snap.isACPower ? "\(Int(adapterW))W" : "No adapter", sub: "Adapter", color: snap.isACPower ? Theme.green : Theme.faint)
                flow(active: snap.isACPower, color: Theme.green, reverse: false)
                node(icon: "battery.100", label: "\(snap.percent)%", sub: battW >= 0 ? "Battery +\(String(format: "%.1f", abs(battW)))W" : "Battery -\(String(format: "%.1f", abs(battW)))W", color: Theme.batteryColor(Double(snap.percent)))
                // On the adapter the Mac is always drawing; an unknown figure is not zero.
                flow(active: systemW.map { $0 > 0.1 } ?? snap.isACPower, color: Theme.blue, reverse: false)
                node(icon: "laptopcomputer", label: systemW.map { "\(String(format: "%.1f", $0))W" } ?? "--", sub: "System", color: Theme.blue)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.spokenSummary(snap))
            if snap.adapterUnderpowered {
                Text("Adapter may be underpowered for the current load")
                    .font(.system(size: 10)).foregroundColor(Theme.orange)
            }
            HStack(spacing: 16) {
                metric("Voltage", snap.voltageV.map { String(format: "%.2f V", $0) } ?? "--")
                metric("Amperage", snap.amperageMA.map { "\($0) mA" } ?? "--")
                metric("Adapter", snap.adapterName ?? (snap.isACPower ? "USB-C" : "None"))
            }
        }
    }

    private func node(icon: String, label: String, sub: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 20)).foregroundColor(color)
            Text(label).font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.text)
            Text(sub).font(.system(size: 9)).foregroundColor(Theme.faint)
        }.frame(width: 76)
    }

    private func flow(active: Bool, color: Color, reverse: Bool) -> some View {
        ZStack {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 2)
            if active { FlowDots(color: color, reverse: reverse, running: animated && !reduceMotion) }
        }.frame(height: 24)
    }

    // One sentence for VoiceOver in place of the three nodes and the moving dots.
    static func spokenSummary(_ snap: BatterySnapshot) -> String {
        let adapter = snap.isACPower ? (snap.adapterWatts.map { "Adapter rated \($0) watts" } ?? "Adapter connected") : "No adapter"
        let w = snap.batteryWatts
        let battery = "battery \(snap.percent) percent, " +
            (w > 0.5 ? String(format: "charging at %.1f watts", w)
             : w < -0.5 ? String(format: "discharging at %.1f watts", -w) : "idle")
        let system = snap.systemWatts.map { String(format: "system drawing %.1f watts", $0) } ?? "system draw unknown"
        return "Power flow. \(adapter), \(battery), \(system)."
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.text)
            Text(label).font(.system(size: 9)).foregroundColor(Theme.faint)
        }.frame(maxWidth: .infinity)
    }
}

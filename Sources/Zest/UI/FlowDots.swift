import SwiftUI
import QuartzCore

// Three dots travelling along one power-flow link. Core Animation moves them: the animation
// is handed over once and Zest does no work per frame. Up to v3.2.0 a TimelineView redrew
// them from the app, which kept the display link running and cost about 12 percent of a core
// for as long as the Battery page was open (2026-12-15).
struct FlowDots: NSViewRepresentable {
    let color: Color
    let reverse: Bool
    let running: Bool      // false: the dots stand still (closed window, Reduce Motion)

    func makeNSView(context: Context) -> FlowDotsView { FlowDotsView() }
    func updateNSView(_ view: FlowDotsView, context: Context) {
        view.configure(color: NSColor(color).cgColor, reverse: reverse, running: running)
    }
}

final class FlowDotsView: NSView {
    static let count = 3
    static let dotSize: CGFloat = 4
    static let cycle: TimeInterval = 1.2   // seconds for a dot to cross one link
    static let key = "flow"

    let dots: [CALayer] = (0..<count).map { _ in CALayer() }
    private struct Motion: Equatable { var width: CGFloat; var reverse: Bool }
    private var motion: Motion?            // what the animations in place were built for
    private var reverse = false
    private var running = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for dot in dots {
            dot.bounds = CGRect(x: 0, y: 0, width: Self.dotSize, height: Self.dotSize)
            dot.cornerRadius = Self.dotSize / 2
            layer?.addSublayer(dot)
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // decoration only
    override func layout() { super.layout(); update() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); motion = nil; update() }

    func configure(color: CGColor, reverse: Bool, running: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dots.forEach { $0.backgroundColor = color }
        CATransaction.commit()
        self.reverse = reverse
        self.running = running
        update()
    }

    // Called on every battery reading, so running animations are left alone unless the
    // link's width or direction changed; replacing them would make the dots jump.
    private func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let width = bounds.width
        for (i, dot) in dots.enumerated() {
            // Where a dot stands when nothing moves: spread evenly along the link.
            dot.position = CGPoint(x: width * (CGFloat(i) + 0.5) / CGFloat(Self.count), y: bounds.midY)
        }
        guard running, width > 0 else {
            dots.forEach { $0.removeAnimation(forKey: Self.key) }
            motion = nil
            return
        }
        let wanted = Motion(width: width, reverse: reverse)
        guard wanted != motion || dots.contains(where: { $0.animation(forKey: Self.key) == nil }) else { return }
        motion = wanted
        let now = CACurrentMediaTime()
        for (i, dot) in dots.enumerated() {
            dot.add(Self.animation(index: i, width: width, reverse: reverse, now: now), forKey: Self.key)
        }
    }

    // Dot `index` crosses the link once per cycle, a third of a cycle ahead of the one before.
    // The start is a whole number of cycles on the system clock, so both links stay in step
    // whenever each was set up. 30 frames a second, as before.
    static func animation(index: Int, width: CGFloat, reverse: Bool, now: CFTimeInterval) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: "position.x")
        a.fromValue = reverse ? width : 0
        a.toValue = reverse ? 0 : width
        a.duration = cycle
        a.repeatCount = .infinity
        a.beginTime = (now / cycle).rounded(.down) * cycle - cycle * Double(index) / Double(count)
        a.isRemovedOnCompletion = false
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        return a
    }
}

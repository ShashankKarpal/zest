import AppKit
import QuartzCore
import XCTest
@testable import Zest

// The power flow dots are moved by Core Animation (v3.3.0). Before, they were redrawn by the
// app 30 times a second; before that (up to v3.1) they never moved at all.
final class PowerFlowDotsTests: XCTestCase {
    private let width: CGFloat = 60
    private let green = NSColor.green.cgColor

    private func view(running: Bool = true, reverse: Bool = false) -> FlowDotsView {
        let v = FlowDotsView()
        v.frame = NSRect(x: 0, y: 0, width: width, height: 24)
        v.configure(color: green, reverse: reverse, running: running)
        return v
    }
    private func animations(_ v: FlowDotsView) -> [CABasicAnimation] {
        v.dots.compactMap { $0.animation(forKey: FlowDotsView.key) as? CABasicAnimation }
    }
    // Where an animation puts its dot at `time`, 0 to `width`.
    private func x(_ a: CABasicAnimation, at time: CFTimeInterval) -> Double {
        let p = ((time - a.beginTime) / a.duration).truncatingRemainder(dividingBy: 1)
        let from = (a.fromValue as! NSNumber).doubleValue, to = (a.toValue as! NSNumber).doubleValue
        return from + (to - from) * p
    }

    func testEveryDotCrossesTheWholeLinkForever() {
        let all = animations(view())
        XCTAssertEqual(all.count, 3)
        for a in all {
            XCTAssertEqual(a.keyPath, "position.x")
            XCTAssertEqual([a.fromValue as? CGFloat, a.toValue as? CGFloat], [0, width])
            XCTAssertEqual(a.duration, 1.2)
            XCTAssertEqual(a.repeatCount, .infinity)
            XCTAssertFalse(a.isRemovedOnCompletion)
        }
    }

    func testDotsAreAThirdApartAndReverseRunsBackwards() {
        let now = 1000.5
        let forward = (0..<3).map { FlowDotsView.animation(index: $0, width: width, reverse: false, now: now) }
        let xs = forward.map { x($0, at: now) }.sorted()
        XCTAssertEqual(xs[1] - xs[0], 20, accuracy: 1e-6)
        XCTAssertEqual(xs[2] - xs[1], 20, accuracy: 1e-6)
        XCTAssertGreaterThan(x(forward[0], at: 1000.6), x(forward[0], at: 1000.5))
        let back = FlowDotsView.animation(index: 0, width: width, reverse: true, now: now)
        XCTAssertLessThan(x(back, at: 1000.6), x(back, at: 1000.5))
    }

    func testLinksSetUpAtDifferentTimesStayInStep() {
        let a = FlowDotsView.animation(index: 1, width: width, reverse: false, now: 1000.1)
        let b = FlowDotsView.animation(index: 1, width: width, reverse: false, now: 1234.9)
        XCTAssertLessThanOrEqual(a.beginTime, 1000.1)
        // Compared around the circle: the end of a link and its start are the same phase.
        let gap = abs(x(a, at: 2000) - x(b, at: 2000))
        XCTAssertEqual(min(gap, Double(width) - gap), 0, accuracy: 1e-6)
    }

    func testANewReadingDoesNotRestartTheDots() {
        let v = view()
        let before = animations(v).map(\.beginTime)
        Thread.sleep(forTimeInterval: 1.3)                       // past a cycle: a restart would show
        v.configure(color: NSColor.blue.cgColor, reverse: false, running: true)
        v.layout()
        XCTAssertEqual(animations(v).map(\.beginTime), before)
    }

    func testAWiderLinkGetsNewAnimations() {
        let v = view()
        v.frame.size.width = 90
        v.layout()
        XCTAssertEqual(animations(v).map { $0.toValue as? CGFloat }, [90, 90, 90])
    }

    func testStoppedDotsStandStillOnTheLink() {
        let v = view()
        v.configure(color: green, reverse: false, running: false)
        XCTAssertTrue(animations(v).isEmpty, "no animation while closed or with Reduce Motion")
        XCTAssertEqual(v.dots.map(\.position.x), [10, 30, 50])
        v.configure(color: green, reverse: false, running: true)
        XCTAssertEqual(animations(v).count, 3, "they start again")
    }

    func testClicksPassThrough() {
        XCTAssertNil(view().hitTest(NSPoint(x: 30, y: 12)))
    }
}

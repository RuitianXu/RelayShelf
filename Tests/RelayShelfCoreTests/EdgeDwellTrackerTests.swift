import CoreGraphics
import Foundation
import Testing
@testable import RelayShelfCore

struct EdgeDwellTrackerTests {
    private let layout = DisplayLayout(displays: [
        DisplayDescriptor(
            id: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        ),
        DisplayDescriptor(
            id: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        )
    ])

    @Test
    func deliberateDwellFiresOncePerDrag() {
        var tracker = EdgeDwellTracker(layout: layout, dwellDuration: 0.6)
        let edge = CGPoint(x: 4, y: 450)
        tracker.beginDrag(at: edge, now: 0)
        #expect(tracker.candidate?.edge == .left)
        #expect(tracker.updateDrag(at: edge, now: 0.59) == nil)
        #expect(tracker.triggerIfDue(at: edge, now: 0.60)?.edge == .left)
        #expect(tracker.firedInCurrentDrag)
        #expect(tracker.updateDrag(at: edge, now: 10) == nil)
        #expect(tracker.triggerIfDue(at: edge, now: 10) == nil)

        tracker.endDrag()
        #expect(!tracker.firedInCurrentDrag)
        tracker.beginDrag(at: edge, now: 20)
        #expect(tracker.updateDrag(at: edge, now: 20.6)?.edge == .left)
    }

    @Test
    func leavingAnEdgeBeforeDwellRestartsTheClock() {
        var tracker = EdgeDwellTracker(layout: layout, dwellDuration: 0.6)
        let edge = CGPoint(x: 4, y: 450)
        let interior = CGPoint(x: 400, y: 450)
        tracker.beginDrag(at: edge, now: 0)
        #expect(tracker.updateDrag(at: edge, now: 0.4) == nil)
        #expect(tracker.updateDrag(at: interior, now: 0.5) == nil)
        #expect(tracker.candidate == nil)
        #expect(tracker.pendingTrigger(now: 0.5) == nil)
        tracker.updateDrag(at: edge, now: 0.7)
        #expect(tracker.updateDrag(at: edge, now: 1.2) == nil)
        #expect((tracker.pendingTrigger(now: 1.2)?.remaining ?? 0.0) > 0.05)
        #expect(tracker.updateDrag(at: edge, now: 1.3)?.edge == .left)
    }

    @Test
    func ordinaryMovementNeverStartsTheGestureBecauseOnlyDragCallsAreAccepted() {
        // The type has no ordinary-mousemove method. A drag that starts and ends
        // inside the interior, including the shared seam, never triggers.
        var tracker = EdgeDwellTracker(layout: layout, dwellDuration: 0.1)
        tracker.beginDrag(at: CGPoint(x: 700, y: 400), now: 0)
        #expect(tracker.updateDrag(at: CGPoint(x: 1436, y: 450), now: 0.05) == nil)
        #expect(tracker.updateDrag(at: CGPoint(x: 1438, y: 450), now: 0.3) == nil)
        #expect(tracker.updateDrag(at: CGPoint(x: 1442, y: 450), now: 0.6) == nil)
        #expect(tracker.triggerIfDue(at: CGPoint(x: 1442, y: 450), now: 1.0) == nil)
        #expect(!tracker.firedInCurrentDrag)
    }

    @Test
    func timerCanFireWithoutAnotherDragEvent() {
        var tracker = EdgeDwellTracker(layout: layout, dwellDuration: 0.6)
        let edge = CGPoint(x: 3355, y: 450)
        tracker.beginDrag(at: edge, now: 100)
        #expect(tracker.triggerIfDue(at: edge, now: 100.5) == nil)
        #expect((tracker.pendingTrigger(now: 100.5)?.remaining ?? 0) > 0)
        #expect(tracker.triggerIfDue(at: edge, now: 100.6)?.edge == .right)
    }

    @Test
    func layoutChangeResetsCandidateButDoesNotRefireDuringSameDrag() {
        var tracker = EdgeDwellTracker(layout: layout, dwellDuration: 0.6)
        let edge = CGPoint(x: 4, y: 450)
        tracker.beginDrag(at: edge, now: 0)
        #expect(tracker.updateDrag(at: edge, now: 0.6)?.edge == .left)

        let onlyOneScreen = DisplayLayout(displays: [layout.displays[0]])
        tracker.updateLayout(onlyOneScreen)
        #expect(tracker.firedInCurrentDrag)
        #expect(tracker.candidate == nil)
        #expect(tracker.updateDrag(at: CGPoint(x: 1435, y: 450), now: 2.0) == nil)
        tracker.endDrag()
        tracker.beginDrag(at: CGPoint(x: 1435, y: 450), now: 3.0)
        #expect(tracker.updateDrag(at: CGPoint(x: 1435, y: 450), now: 3.6)?.edge == .right)

        // A not-yet-fired candidate must be re-established after a topology
        // change, because the old edge may no longer exist.
        var pending = EdgeDwellTracker(layout: layout, dwellDuration: 0.6)
        pending.beginDrag(at: edge, now: 0)
        pending.updateLayout(onlyOneScreen)
        #expect(pending.candidate == nil)
        #expect(pending.updateDrag(at: edge, now: 0.5) == nil)
        #expect(pending.updateDrag(at: edge, now: 1.1)?.edge == .left)
    }

    @Test
    func aCornerChoosesTheClosestOfTheTwoAvailableZones() {
        let zoned = DisplayLayout(displays: [
            DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        ])
        var tracker = EdgeDwellTracker(layout: zoned, dwellDuration: 0.1)
        // Nearer the top boundary inside the top-left corner.
        tracker.beginDrag(at: CGPoint(x: 4, y: 798), now: 0)
        #expect(tracker.updateDrag(at: CGPoint(x: 4, y: 798), now: 0.1)?.edge == .top)
    }
}

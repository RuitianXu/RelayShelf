import CoreGraphics
import Foundation

/// Deliberate edge-dwell state machine. Callers feed it only left-mouse-drag
/// events (never ordinary mouse-move events) plus a one-shot timer. A zone
/// fires at most once per drag so opening the shelf cannot repeatedly steal
/// pointer focus while the same drag continues.
public struct EdgeDwellTracker: Sendable {
    public private(set) var layout: DisplayLayout
    public let dwellDuration: TimeInterval
    public private(set) var candidate: TriggerZone?
    public private(set) var candidateSince: TimeInterval?
    public private(set) var firedInCurrentDrag = false

    public init(layout: DisplayLayout, dwellDuration: TimeInterval = 0.6) {
        self.layout = layout
        self.dwellDuration = max(0, dwellDuration)
    }

    public mutating func beginDrag(at point: CGPoint, now: TimeInterval) {
        candidate = nil
        candidateSince = nil
        firedInCurrentDrag = false
        _ = updateDrag(at: point, now: now)
    }

    @discardableResult
    public mutating func updateDrag(at point: CGPoint, now: TimeInterval) -> TriggerZone? {
        guard !firedInCurrentDrag else { return nil }
        guard let zone = layout.triggerZone(containing: point) else {
            candidate = nil
            candidateSince = nil
            return nil
        }

        if candidate != zone {
            candidate = zone
            candidateSince = now
            return nil
        }
        guard let since = candidateSince, hasDwellElapsed(now: now, since: since) else { return nil }
        firedInCurrentDrag = true
        candidate = nil
        candidateSince = nil
        return zone
    }

    /// Called from a one-shot timer when the pointer has been resting in the
    /// edge region without producing another drag event.
    @discardableResult
    public mutating func triggerIfDue(at point: CGPoint, now: TimeInterval) -> TriggerZone? {
        guard !firedInCurrentDrag,
              let zone = candidate,
              candidateSince != nil,
              layout.triggerZone(containing: point) == zone else {
            return nil
        }
        return updateDrag(at: point, now: now)
    }

    public func pendingTrigger(now: TimeInterval) -> (zone: TriggerZone, remaining: TimeInterval)? {
        guard !firedInCurrentDrag, let zone = candidate, let since = candidateSince else {
            return nil
        }
        return (zone, max(0, dwellDuration - (now - since)))
    }

    public mutating func endDrag() {
        candidate = nil
        candidateSince = nil
        firedInCurrentDrag = false
    }

    /// Recomputes zones after a screen plug/unplug or Dock change. A candidate
    /// must be re-established against the new layout; a zone already fired for
    /// the current drag stays consumed.
    public mutating func updateLayout(_ newLayout: DisplayLayout) {
        layout = newLayout
        candidate = nil
        candidateSince = nil
    }

    private func hasDwellElapsed(now: TimeInterval, since: TimeInterval) -> Bool {
        // Uptime timestamps can have large magnitudes; subtracting them may
        // land a hair below the threshold (for example 0.5999999999999943 for
        // 100.6 - 100). One millisecond is negligible to a human gesture and
        // avoids a missed timer that would otherwise need an extra UI tick.
        now - since >= dwellDuration - 0.001
    }
}

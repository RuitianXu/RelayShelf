import AppKit
import RelayShelfCore

/// Event-driven edge-dwell gesture for external drags. It installs mouse-only
/// monitors and only starts a candidate after `.leftMouseDragged` is observed.
/// No `.mouseMoved` events, keyboard events, or polling timers are used while
/// idle. If the system withholds these mouse events, the menu bar and hotkey
/// remain independent fallbacks.
final class EdgeGestureController {
    var onTrigger: ((TriggerZone, CGPoint) -> Void)?

    private var layout: DisplayLayout
    private var dwellDuration: TimeInterval
    private var tracker: EdgeDwellTracker
    private(set) var isEnabled = false
    private(set) var hasEventMonitors = false

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var dwellTimer: Timer?
    private var dragInProgress = false

    init(layout: DisplayLayout, dwellDuration: TimeInterval) {
        self.layout = layout
        self.dwellDuration = dwellDuration
        self.tracker = EdgeDwellTracker(layout: layout, dwellDuration: dwellDuration)
    }

    deinit {
        uninstallMonitors()
        dwellTimer?.invalidate()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            installMonitors()
        } else {
            uninstallMonitors()
            endTracking()
        }
    }

    func setDwellDuration(_ duration: TimeInterval) {
        guard duration > 0, duration != dwellDuration else { return }
        dwellDuration = duration
        cancelTimer()
        tracker = EdgeDwellTracker(layout: layout, dwellDuration: duration)
        if dragInProgress, isEnabled {
            let point = NSEvent.mouseLocation
            tracker.beginDrag(at: point, now: uptime())
            scheduleTimerIfNeeded()
        }
    }

    func updateLayout(_ newLayout: DisplayLayout) {
        layout = newLayout
        tracker.updateLayout(newLayout)
        cancelTimer()
        if dragInProgress, isEnabled {
            let point = NSEvent.mouseLocation
            tracker.updateDrag(at: point, now: uptime())
            scheduleTimerIfNeeded()
        }
    }

    // MARK: - Monitors

    private func installMonitors() {
        guard globalMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleGlobalEvent(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            // Input inside any RelayShelf window cancels an external candidate.
            // In particular, the mouse-up after dropping onto the shelf is
            // delivered locally, not through the global monitor.
            self?.handleLocalEvent(event)
            return event
        }
        hasEventMonitors = globalMonitor != nil
    }

    private func uninstallMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        hasEventMonitors = false
    }

    private func handleLocalEvent(_ event: NSEvent) {
        if dragInProgress || tracker.candidate != nil || dwellTimer != nil {
            endTracking()
        }
    }

    private func handleGlobalEvent(_ event: NSEvent) {
        guard isEnabled else { return }
        switch event.type {
        case .leftMouseDown:
            // A click/hold without movement must not arm the gesture.
            endTracking()
        case .leftMouseDragged:
            let point = NSEvent.mouseLocation
            let now = uptime()
            if !dragInProgress {
                dragInProgress = true
                tracker.endDrag()
                tracker.beginDrag(at: point, now: now)
            }
            let candidateBefore = tracker.candidate
            let firedZone = tracker.updateDrag(at: point, now: now)
            if let firedZone {
                fire(firedZone, at: point)
                return
            }
            if tracker.candidate != candidateBefore || dwellTimer == nil {
                scheduleTimerIfNeeded()
            }
        case .leftMouseUp:
            endTracking()
        default:
            break
        }
    }

    private func fire(_ zone: TriggerZone, at point: CGPoint) {
        cancelTimer()
        onTrigger?(zone, point)
    }

    private func endTracking() {
        cancelTimer()
        dragInProgress = false
        tracker.endDrag()
    }

    private func uptime() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    // MARK: - One-shot dwell timer

    private func scheduleTimerIfNeeded() {
        cancelTimer()
        guard isEnabled, dragInProgress,
              let pending = tracker.pendingTrigger(now: uptime()) else {
            return
        }
        // A tiny margin avoids a timer waking just before the threshold due to
        // RunLoop scheduling/float rounding. The tracker also accepts a 1 ms
        // tolerance at the threshold.
        let interval = max(0.01, pending.remaining + 0.005)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.dwellTimerFired()
        }
        dwellTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func dwellTimerFired() {
        dwellTimer = nil
        guard isEnabled, dragInProgress else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            endTracking()
            return
        }
        let point = NSEvent.mouseLocation
        let now = uptime()
        if let zone = tracker.triggerIfDue(at: point, now: now) {
            fire(zone, at: point)
            return
        }
        // The pointer moved within the edge (or the timer fired a hair early):
        // schedule for the remaining dwell, or stop if it left the candidate.
        if tracker.pendingTrigger(now: now) != nil {
            scheduleTimerIfNeeded()
        }
    }

    private func cancelTimer() {
        dwellTimer?.invalidate()
        dwellTimer = nil
    }
}

import AppKit
import QuartzCore
import RelayShelfCore

/// Borderless, non-activating panel. Normally it never becomes key, so showing
/// it leaves the current app's focus untouched. Keyboard mode is an explicit
/// opt-in via the keyboard button or the menu command.
final class ShelfPanel: NSPanel {
    weak var keyHandler: ShelfPanelKeyHandling?
    var keyboardModeEnabled = false

    // NSPanel can be a key window without activating its app when it has the
    // nonactivating style. Keeping this capability true also avoids AppKit
    // caching a false answer from before keyboard mode was requested. Normal
    // clicks still do not take key focus because the hit views report
    // `needsPanelToBecomeKey == false` until keyboard mode is explicitly on.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if let keyHandler, keyHandler.handleShelfKey(event) {
            return
        }
        super.keyDown(with: event)
    }

}

/// Owns one panel for one display. It shares ShelfState with every other panel;
/// only placement, pin state, and animation lifetime are per-display.
final class ShelfPanelController: NSObject, NSWindowDelegate {
    let state: ShelfState
    let panel: ShelfPanel
    let rootView: ShelfPanelView

    var onPasteRequested: (() -> Void)?

    private(set) var display: DisplayDescriptor
    private(set) var lastEdge: ScreenEdge?
    private(set) var rememberedFrame: CGRect?
    private(set) var isPinned = false
    private(set) var keyboardMode = false
    private var previousApplication: NSRunningApplication?
    private var animationGeneration = 0
    private var isHiding = false
    private var isShowing = false
    private var isApplyingProgrammaticMove = false

    init(display: DisplayDescriptor, state: ShelfState) {
        self.display = display
        self.state = state
        self.rootView = ShelfPanelView(state: state)
        let style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel, .fullSizeContentView]
        self.panel = ShelfPanel(
            contentRect: NSRect(origin: .zero, size: ShelfMetrics.size),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.title = "RelayShelf"
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.tabbingMode = .disallowed
        panel.contentView = rootView
        panel.delegate = self
        panel.keyHandler = rootView
        panel.setFrame(NSRect(origin: .zero, size: ShelfMetrics.size), display: false)

        rootView.onHide = { [weak self] in self?.hide(animated: true) }
        rootView.onTogglePin = { [weak self] in self?.togglePin() }
        rootView.onToggleKeyboard = { [weak self] in self?.toggleKeyboardMode() }
        rootView.onPaste = { [weak self] in self?.onPasteRequested?() }
        rootView.onExternalDragOutEnded = { [weak self] in self?.externalDragOutEnded() }
    }

    // MARK: - Showing and hiding

    func show(
        in display: DisplayDescriptor,
        layout: DisplayLayout,
        preferredEdge: ScreenEdge?,
        alignedAt point: CGPoint?,
        preferRememberedPosition: Bool = true
    ) {
        self.display = display
        if panel.isVisible && !isHiding {
            panel.orderFrontRegardless()
            return
        }

        let available = layout.availableEdges(for: display.id)
        let fallbackEdge = layout.closestTriggerZone(
            to: point ?? CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY),
            within: display.id
        )?.edge
        let chosenEdge: ScreenEdge?
        let targetFrame: CGRect
        if preferRememberedPosition, let remembered = rememberedFrame {
            chosenEdge = nil
            targetFrame = clampedFrame(remembered, in: display.visibleFrame)
        } else {
            if let preferredEdge, available.contains(preferredEdge) {
                chosenEdge = preferredEdge
            } else {
                chosenEdge = fallbackEdge ?? preferredEdge
            }
            guard let computed = layout.panelFrame(
                for: display.id,
                shelfSize: ShelfMetrics.size,
                preferredEdge: chosenEdge,
                alignedAt: point
            ) else {
                return
            }
            targetFrame = computed
        }
        lastEdge = chosenEdge
        rememberedFrame = targetFrame

        if isHiding {
            // Interrupt a fade-out; generation prevents its completion from
            // ordering out the newly shown panel.
            panel.orderOut(nil)
            panel.alphaValue = 1
            isHiding = false
        }

        state.refreshAvailability()
        animationGeneration += 1
        let generation = animationGeneration
        isShowing = true
        panel.alphaValue = 0
        let startFrame = frameOffsetFromEdge(targetFrame, edge: chosenEdge, offset: 8)
        panel.setFrame(startFrame, display: false)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(targetFrame, display: true)
        }, completionHandler: { [weak self] in
            self?.finishShowAnimation(generation: generation, targetFrame: targetFrame)
        })
        // AppKit can defer window animations in an inactive app or during modal
        // tracking. A run-loop fallback keeps visibility deterministic even if
        // the animation completion is delayed; the generation check prevents
        // a stale callback from touching a subsequently re-shown panel.
        scheduleFallback(after: 0.2) { [weak self] in
            self?.finishShowAnimation(generation: generation, targetFrame: targetFrame)
        }
    }

    func hide(animated: Bool = true) {
        animationGeneration += 1
        let generation = animationGeneration
        isShowing = false
        isHiding = true
        if keyboardMode {
            leaveKeyboardMode(restoreFocus: true)
        }
        guard panel.isVisible else {
            isHiding = false
            panel.alphaValue = 1
            return
        }
        let returnFrame = panel.frame
        rememberedFrame = returnFrame

        guard animated else {
            panel.orderOut(nil)
            panel.alphaValue = 1
            panel.setFrame(returnFrame, display: false)
            isHiding = false
            isShowing = false
            return
        }

        let destination = frameOffsetFromEdge(returnFrame, edge: lastEdge, offset: 6)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(destination, display: true)
        }, completionHandler: { [weak self] in
            self?.finishHideAnimation(generation: generation, returnFrame: returnFrame)
        })
        scheduleFallback(after: 0.15) { [weak self] in
            self?.finishHideAnimation(generation: generation, returnFrame: returnFrame)
        }
    }

    private func finishShowAnimation(generation: Int, targetFrame: CGRect) {
        guard animationGeneration == generation, panel.isVisible else { return }
        panel.alphaValue = 1
        if panel.frame != targetFrame {
            isApplyingProgrammaticMove = true
            panel.setFrame(targetFrame, display: true)
            isApplyingProgrammaticMove = false
        }
        isShowing = false
    }

    private func finishHideAnimation(generation: Int, returnFrame: CGRect) {
        guard animationGeneration == generation, isHiding else { return }
        panel.orderOut(nil)
        panel.alphaValue = 1
        panel.setFrame(returnFrame, display: false)
        isHiding = false
        isShowing = false
    }

    /// One-shot fallback scheduled in the run loop's common modes, so it also
    /// fires while a drag, menu, or window animation is in progress. This is
    /// not a polling timer.
    private func scheduleFallback(after seconds: TimeInterval, _ body: @escaping () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in body() }
        RunLoop.main.add(timer, forMode: .common)
    }

    func close() {
        hide(animated: false)
    }

    /// Re-anchors a visible panel after a display resize/rearrangement. Removed
    /// screens are closed by ScreenCoordinator; if a shared edge becomes
    /// internal, the fallback zone avoids placing the panel on that seam.
    func updateDisplay(_ newDisplay: DisplayDescriptor, layout: DisplayLayout) {
        display = newDisplay
        if let remembered = rememberedFrame {
            rememberedFrame = clampedFrame(remembered, in: newDisplay.visibleFrame)
        }
        guard panel.isVisible, !isHiding else { return }
        let oldCenter = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        let available = layout.availableEdges(for: newDisplay.id)
        let newFrame: CGRect
        if let remembered = rememberedFrame {
            newFrame = remembered
            lastEdge = nil
        } else {
            if lastEdge == nil || !available.contains(lastEdge!) {
                lastEdge = layout.closestTriggerZone(to: oldCenter, within: newDisplay.id)?.edge ?? lastEdge
            }
            guard let computed = layout.panelFrame(
                for: newDisplay.id,
                shelfSize: ShelfMetrics.size,
                preferredEdge: lastEdge,
                alignedAt: oldCenter
            ) else {
                return
            }
            newFrame = computed
        }
        animationGeneration += 1
        isHiding = false
        isShowing = false
        panel.alphaValue = 1
        isApplyingProgrammaticMove = true
        panel.setFrame(newFrame, display: true)
        isApplyingProgrammaticMove = false
        rememberedFrame = newFrame
        lastEdge = nil
    }

    /// Records a user drag of the title handle. Keeping the window inside its
    /// current screen's visibleFrame preserves the no-menu-bar/Dock contract;
    /// the new position is then reused when the shelf is next summoned.
    func windowDidMove(_ notification: Notification) {
        guard panel.isVisible, !isHiding, !isShowing, !isApplyingProgrammaticMove else { return }
        let constrained = clampedFrame(panel.frame, in: display.visibleFrame)
        if constrained != panel.frame {
            isApplyingProgrammaticMove = true
            panel.setFrame(constrained, display: true)
            isApplyingProgrammaticMove = false
        }
        rememberedFrame = panel.frame
        lastEdge = nil
    }

    private func clampedFrame(_ frame: CGRect, in bounds: CGRect) -> CGRect {
        let width = min(frame.width, bounds.width)
        let height = min(frame.height, bounds.height)
        let x = min(max(frame.minX, bounds.minX), bounds.maxX - width)
        let y = min(max(frame.minY, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func frameOffsetFromEdge(
        _ frame: CGRect,
        edge: ScreenEdge?,
        offset: CGFloat
    ) -> CGRect {
        switch edge {
        case .left:
            return frame.offsetBy(dx: -offset, dy: 0)
        case .right:
            return frame.offsetBy(dx: offset, dy: 0)
        case .top:
            return frame.offsetBy(dx: 0, dy: offset)
        case .bottom:
            return frame.offsetBy(dx: 0, dy: -offset)
        case nil:
            return frame
        }
    }

    // MARK: - Pin and focus

    func togglePin() {
        isPinned.toggle()
        rootView.setPinned(isPinned)
        rootView.flash(isPinned ? "已固定显示" : "已取消固定，拖出后自动收起")
    }

    func externalDragOutEnded() {
        guard !isPinned else { return }
        scheduleFallback(after: 0.18) { [weak self] in
            guard let self, !self.isPinned, self.panel.isVisible, !self.keyboardMode else { return }
            self.hide(animated: true)
        }
    }

    func toggleKeyboardMode() {
        if keyboardMode {
            leaveKeyboardMode(restoreFocus: true)
            return
        }
        guard panel.isVisible else { return }
        enterKeyboardMode()
    }

    func enterKeyboardMode() {
        guard panel.isVisible, !keyboardMode else { return }
        let current = NSWorkspace.shared.frontmostApplication
        if current?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApplication = current
        }
        keyboardMode = true
        panel.keyboardModeEnabled = true
        panel.becomesKeyOnlyIfNeeded = false
        rootView.setKeyboardMode(true)
        // A non-activating NSPanel can take key input without making its
        // owning app active; this keeps the menu bar and the user's previous
        // app intact. The hit views only ask to become key while keyboard
        // mode is on, so ordinary clicks never take keyboard focus.
        panel.makeKeyAndOrderFront(nil)
        panel.makeKey()
        panel.makeFirstResponder(rootView)
        scheduleFallback(after: 0.05) { [weak self] in
            guard let self, self.keyboardMode else { return }
            self.panel.makeKeyAndOrderFront(nil)
            self.panel.makeKey()
            self.panel.makeFirstResponder(self.rootView)
        }
    }

    private func leaveKeyboardMode(restoreFocus: Bool) {
        guard keyboardMode else { return }
        let prior = previousApplication
        keyboardMode = false
        panel.keyboardModeEnabled = false
        panel.becomesKeyOnlyIfNeeded = true
        rootView.setKeyboardMode(false)
        previousApplication = nil
        if panel.isKeyWindow {
            panel.resignKey()
        }
        if restoreFocus, let prior, prior.isFinishedLaunching {
            prior.activate(options: [])
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard keyboardMode else { return }
        // The user clicked another app/window. Leave the shelf visible, but
        // drop its temporary key-window state unless they enter keyboard mode
        // again explicitly.
        keyboardMode = false
        panel.keyboardModeEnabled = false
        panel.becomesKeyOnlyIfNeeded = true
        rootView.setKeyboardMode(false)
        previousApplication = nil
    }
}

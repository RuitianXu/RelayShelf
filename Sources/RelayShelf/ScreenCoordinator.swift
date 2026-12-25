import AppKit
import RelayShelfCore

/// Reads the live NSScreen topology and owns one ShelfPanelController per
/// display. Every controller receives the same ShelfState instance, so an item
/// dragged in on screen A is immediately present in screen B's panel.
final class ScreenCoordinator {
    let state: ShelfState
    private(set) var layout: DisplayLayout
    private(set) var mainDisplayID: DisplayID?
    var onLayoutDidChange: ((DisplayLayout) -> Void)?
    var onPasteRequested: (() -> Void)?

    private var controllers: [DisplayID: ShelfPanelController] = [:]

    init(state: ShelfState) {
        self.state = state
        let snapshot = ScreenCoordinator.currentSnapshot()
        self.layout = snapshot.layout
        self.mainDisplayID = snapshot.mainID
    }

    var hasVisiblePanels: Bool {
        controllers.values.contains { $0.panel.isVisible }
    }

    // MARK: - Live screen layout

    static func currentSnapshot() -> (layout: DisplayLayout, mainID: DisplayID?) {
        let screens = NSScreen.screens
        let mainScreen = NSScreen.main
        var displays: [DisplayDescriptor] = []
        var mainID: DisplayID?

        for (index, screen) in screens.enumerated() {
            let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            let id = number ?? DisplayID(0xFFFF0000 + UInt32(index))
            displays.append(
                DisplayDescriptor(
                    id: id,
                    frame: screen.frame,
                    visibleFrame: screen.visibleFrame,
                    scale: screen.backingScaleFactor,
                    name: screen.localizedName
                )
            )
            if let mainScreen, screen === mainScreen {
                mainID = id
            }
        }
        if mainID == nil {
            mainID = displays.first?.id
        }
        return (DisplayLayout(displays: displays), mainID)
    }

    func refreshLayout() {
        let snapshot = ScreenCoordinator.currentSnapshot()
        layout = snapshot.layout
        mainDisplayID = snapshot.mainID
        let validIDs = Set(layout.displays.map(\.id))

        for id in Array(controllers.keys) where !validIDs.contains(id) {
            controllers[id]?.close()
            controllers.removeValue(forKey: id)
        }
        for display in layout.displays {
            controllers[display.id]?.updateDisplay(display, layout: layout)
        }
        onLayoutDidChange?(layout)
    }

    func pointerDisplayID() -> DisplayID? {
        let point = NSEvent.mouseLocation
        if let display = layout.display(containing: point) {
            return display.id
        }
        if let mainDisplayID, layout.display(id: mainDisplayID) != nil {
            return mainDisplayID
        }
        return layout.displays.first?.id
    }

    // MARK: - Panel lifecycle

    private func controller(for display: DisplayDescriptor) -> ShelfPanelController {
        if let existing = controllers[display.id] {
            return existing
        }
        let controller = ShelfPanelController(display: display, state: state)
        controller.onPasteRequested = { [weak self] in self?.onPasteRequested?() }
        controllers[display.id] = controller
        return controller
    }

    func showFromEdge(_ zone: TriggerZone, pointer: CGPoint) {
        guard let display = layout.display(id: zone.displayID) else { return }
        let panelController = controller(for: display)
        panelController.show(
            in: display,
            layout: layout,
            preferredEdge: zone.edge,
            alignedAt: pointer,
            preferRememberedPosition: false
        )
    }

    @discardableResult
    func showFromPointer(toggle: Bool, keyboardFocus: Bool = false) -> ShelfPanelController? {
        guard let id = pointerDisplayID(), let display = layout.display(id: id) else {
            return nil
        }
        if toggle, let existing = controllers[id], existing.panel.isVisible {
            existing.hide(animated: true)
            return nil
        }

        let controller = controller(for: display)
        let point = NSEvent.mouseLocation
        let availableEdges = layout.availableEdges(for: id)
        let preferredEdge: ScreenEdge?
        if availableEdges.contains(.top) {
            preferredEdge = .top
        } else {
            preferredEdge = layout.closestTriggerZone(to: point, within: id)?.edge
        }
        controller.show(
            in: display,
            layout: layout,
            preferredEdge: preferredEdge,
            alignedAt: point,
            preferRememberedPosition: true
        )
        if keyboardFocus {
            controller.enterKeyboardMode()
        }
        return controller
    }

    func toggleFromPointer() {
        _ = showFromPointer(toggle: true)
    }

    @discardableResult
    func showOnPointerDisplay() -> ShelfPanelController? {
        showFromPointer(toggle: false)
    }

    func showOnAllDisplays() {
        for display in layout.displays {
            let controller = controller(for: display)
            if controller.panel.isVisible { continue }
            let availableEdges = layout.availableEdges(for: display.id)
            controller.show(
                in: display,
                layout: layout,
                preferredEdge: availableEdges.contains(.top) ? .top : nil,
                alignedAt: CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY),
                preferRememberedPosition: true
            )
        }
    }

    func showKeyboardOnPointerDisplay() {
        _ = showFromPointer(toggle: false, keyboardFocus: true)
    }

    func hideAll() {
        for controller in controllers.values where controller.panel.isVisible {
            controller.hide(animated: true)
        }
    }

    func flashOnVisiblePanels(_ message: String) {
        for controller in controllers.values where controller.panel.isVisible {
            controller.rootView.flash(message)
        }
    }

    var visiblePanelCount: Int {
        controllers.values.filter { $0.panel.isVisible }.count
    }

    func controllerForDiagnostics(_ displayID: DisplayID) -> ShelfPanelController? {
        controllers[displayID]
    }
}

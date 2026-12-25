import AppKit
import RelayShelfCore

/// Horizontal card strip inside the floating shelf. It owns selection gestures,
/// context actions, drag sources for dragging out/reordering, and the drop
/// insertion marker. The surrounding panel view is the drop destination.
final class ShelfCanvasView: NSView, NSDraggingSource {
    let state: ShelfState
    var onMessage: ((String) -> Void)?
    var onExternalDragOutEnded: (() -> Void)?

    private let cardWidth = ShelfMetrics.cardSize.width
    private let cardHeight = ShelfMetrics.cardSize.height
    private let gap = ShelfMetrics.cardGap
    private let padding = ShelfMetrics.canvasPadding

    private var itemViewsByID: [UUID: ShelfItemView] = [:]
    private var orderedIDs: [UUID] = []
    private var viewportSize = CGSize.zero
    private let emptyStateView = EmptyShelfView()
    private var pendingCollapseID: UUID?
    private var insertionIndex: Int?
    private var didInternalDrop = false
    private var contextClickedID: UUID?

    /// Internal, read-only diagnostics for the in-app UI self-test. It does not
    /// alter behavior and exposes no user data outside the process.
    var displayedItemIDsForDiagnostics: [UUID] { orderedIDs }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(state: ShelfState) {
        self.state = state
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        addSubview(emptyStateView)
        setFrameSize(CGSize(width: ShelfMetrics.size.width, height: ShelfMetrics.bodyHeight))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Synchronization and layout

    func syncFromState() {
        let newIDs = state.items.map(\.id)
        let previousCount = orderedIDs.count
        if newIDs != orderedIDs {
            for view in itemViewsByID.values {
                view.removeFromSuperview()
            }
            itemViewsByID.removeAll()
            for item in state.items {
                let view = ShelfItemView(
                    item: item,
                    availability: state.availability(for: item.id),
                    selected: state.selection.selectedIDs.contains(item.id),
                    assetsDirectory: state.assetsDirectory
                )
                wire(view)
                itemViewsByID[item.id] = view
                addSubview(view)
            }
            orderedIDs = newIDs
            if let pendingCollapseID, !newIDs.contains(pendingCollapseID) {
                self.pendingCollapseID = nil
            }
        }

        for item in state.items {
            guard let view = itemViewsByID[item.id] else { continue }
            view.apply(
                item: item,
                availability: state.availability(for: item.id),
                selected: state.selection.selectedIDs.contains(item.id)
            )
        }

        emptyStateView.isHidden = !state.items.isEmpty
        updateFrameForViewport()
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true

        if orderedIDs.count > previousCount, !state.selection.selectedIDs.isEmpty {
            DispatchQueue.main.async { [weak self] in
                self?.scrollSelectionToVisible()
            }
        }
    }

    func setViewportSize(_ size: CGSize) {
        let clamped = CGSize(width: max(1, size.width), height: max(1, size.height))
        guard clamped != viewportSize else { return }
        viewportSize = clamped
        updateFrameForViewport()
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
    }

    private func updateFrameForViewport() {
        let count = orderedIDs.count
        let contentWidth: CGFloat
        if count == 0 {
            contentWidth = 0
        } else {
            contentWidth = padding * 2
                + CGFloat(count) * cardWidth
                + CGFloat(max(0, count - 1)) * gap
        }
        let width = max(max(viewportSize.width, 1), contentWidth)
        let height = max(max(viewportSize.height, 1), cardHeight + 12)
        if abs(frame.width - width) > 0.25 || abs(frame.height - height) > 0.25 {
            setFrameSize(CGSize(width: width, height: height))
        }
    }

    override func layout() {
        super.layout()
        let cardY = max(4, (bounds.height - cardHeight) / 2)
        for (index, id) in orderedIDs.enumerated() {
            guard let view = itemViewsByID[id] else { continue }
            view.frame = CGRect(
                x: padding + CGFloat(index) * (cardWidth + gap),
                y: cardY,
                width: cardWidth,
                height: cardHeight
            )
        }
        let emptySize = emptyStateView.intrinsicContentSize
        let emptyWidth = min(emptySize.width, max(1, bounds.width - 16))
        emptyStateView.frame = CGRect(
            x: (bounds.width - emptyWidth) / 2,
            y: (bounds.height - emptySize.height) / 2,
            width: emptyWidth,
            height: emptySize.height
        )
    }

    private func wire(_ view: ShelfItemView) {
        view.onMouseDown = { [weak self] itemView, event in
            self?.handleItemMouseDown(itemView, event: event) ?? false
        }
        view.onMouseDragged = { [weak self] itemView, event in
            self?.handleItemMouseDragged(itemView, event: event)
        }
        view.onMouseUp = { [weak self] itemView, event in
            self?.handleItemMouseUp(itemView, event: event)
        }
        view.onRemove = { [weak self] id in
            self?.removeSingleItem(id)
        }
        view.onContextMenu = { [weak self] itemView, event in
            self?.showContextMenu(for: itemView, event: event)
        }
    }

    // MARK: - Selection, opening and context actions

    private func modifiers(from flags: NSEvent.ModifierFlags) -> SelectionModifiers {
        var result: SelectionModifiers = []
        if flags.contains(.command) { result.insert(.toggle) }
        if flags.contains(.shift) { result.insert(.extend) }
        return result
    }

    private func handleItemMouseDown(_ view: ShelfItemView, event: NSEvent) -> Bool {
        let id = view.itemID
        if event.clickCount >= 2 {
            pendingCollapseID = nil
            if !state.selection.selectedIDs.contains(id) {
                state.selectOnly(id)
            }
            openItem(id: id)
            return false
        }

        let selectionModifiers = modifiers(from: event.modifierFlags)
        if selectionModifiers.isEmpty {
            if state.selection.selectedIDs.contains(id) {
                // Preserve a multi-selection for a potential drag. If the mouse
                // simply comes back up, collapse to the clicked card then.
                pendingCollapseID = state.selection.selectedIDs.count > 1 ? id : nil
                return true
            }
            pendingCollapseID = nil
            state.selectOnly(id)
            return true
        }

        pendingCollapseID = nil
        state.select(id, modifiers: selectionModifiers)
        return state.selection.selectedIDs.contains(id)
    }

    private func handleItemMouseDragged(_ view: ShelfItemView, event: NSEvent) {
        pendingCollapseID = nil
        beginDrag(from: view, event: event)
    }

    private func handleItemMouseUp(_ view: ShelfItemView, event: NSEvent) {
        if let pendingCollapseID, pendingCollapseID == view.itemID {
            self.pendingCollapseID = nil
            state.selectOnly(pendingCollapseID)
        } else {
            pendingCollapseID = nil
        }
    }

    private func removeSingleItem(_ id: UUID) {
        // The X button lives inside the card that this operation removes.
        // Deferring until the button action returns avoids mutating its view
        // hierarchy while AppKit is still dispatching that action.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let removed = self.state.remove(ids: [id])
            if removed > 0 {
                self.onMessage?("已移除卡片；原文件未改动")
            }
        }
    }

    private func openItem(id: UUID) {
        guard let item = state.items.first(where: { $0.id == id }) else { return }
        guard state.availability(for: id) == .available else {
            onMessage?("该内容已不可用，无法打开")
            return
        }

        if item.kind == .text {
            let copied = ShelfPasteboardWriter.copyToGeneralPasteboard(
                items: [item],
                assetsDirectory: state.assetsDirectory
            )
            onMessage?(copied > 0 ? "文字已复制到剪贴板" : "无法复制这段文字")
            return
        }

        guard let url = item.resolvedURL(assetsDirectory: state.assetsDirectory) else {
            onMessage?("无法打开：内容地址无效")
            return
        }
        if !NSWorkspace.shared.open(url) {
            onMessage?("系统无法打开该项目")
        }
    }

    func openSelectedFromKeyboard() -> Bool {
        guard let id = state.orderedIDs.first(where: { state.selection.selectedIDs.contains($0) }) else {
            return false
        }
        openItem(id: id)
        return true
    }

    private func revealInFinder(id: UUID) {
        guard let item = state.items.first(where: { $0.id == id }),
              state.availability(for: id) == .available else {
            onMessage?("该内容已不可用，无法在 Finder 中显示")
            return
        }
        switch item.kind {
        case .file, .folder:
            guard let path = item.referencePath else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .image:
            guard let url = item.resolvedURL(assetsDirectory: state.assetsDirectory) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .url, .text:
            break
        }
    }

    private func showContextMenu(for view: ShelfItemView, event: NSEvent) {
        let id = view.itemID
        if !state.selection.selectedIDs.contains(id) {
            state.selectOnly(id)
        }
        contextClickedID = id
        let menu = makeContextMenu(clickedID: id)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func makeContextMenu(clickedID: UUID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if let item = state.items.first(where: { $0.id == clickedID }),
           state.availability(for: clickedID) == .available {
            addItem(
                to: menu,
                title: item.kind == .text ? "复制文字" : "打开",
                action: #selector(contextOpenClicked),
                enabled: true
            )
            if item.kind == .file || item.kind == .folder || item.kind == .image {
                addItem(
                    to: menu,
                    title: item.kind == .image ? "在 Finder 中显示副本" : "在 Finder 中显示",
                    action: #selector(contextRevealClicked),
                    enabled: true
                )
            }
            menu.addItem(.separator())
        }

        let selectedIDs = state.selection.selectedIDs
        addItem(
            to: menu,
            title: "复制所选内容到剪贴板",
            action: #selector(contextCopySelection),
            enabled: !selectedIDs.isEmpty
        )
        menu.addItem(.separator())
        addItem(
            to: menu,
            title: "向左移动",
            action: #selector(contextMoveLeft),
            enabled: ShelfOrder.move(state.items, ids: selectedIDs, by: -1) != state.items
        )
        addItem(
            to: menu,
            title: "向右移动",
            action: #selector(contextMoveRight),
            enabled: ShelfOrder.move(state.items, ids: selectedIDs, by: 1) != state.items
        )
        addItem(
            to: menu,
            title: "移至最前",
            action: #selector(contextBringToFront),
            enabled: ShelfOrder.bringToFront(state.items, ids: selectedIDs) != state.items
        )
        addItem(
            to: menu,
            title: "移至最后",
            action: #selector(contextSendToBack),
            enabled: ShelfOrder.sendToBack(state.items, ids: selectedIDs) != state.items
        )
        menu.addItem(.separator())
        addItem(
            to: menu,
            title: "移除所选卡片",
            action: #selector(contextRemoveSelection),
            enabled: !selectedIDs.isEmpty
        )
        return menu
    }

    @discardableResult
    private func addItem(
        to menu: NSMenu,
        title: String,
        action: Selector,
        enabled: Bool
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    @objc private func contextOpenClicked() {
        guard let id = contextClickedID else { return }
        openItem(id: id)
    }

    @objc private func contextRevealClicked() {
        guard let id = contextClickedID else { return }
        revealInFinder(id: id)
    }

    @objc private func contextCopySelection() {
        copySelectionToPasteboard()
    }

    @objc private func contextMoveLeft() {
        if state.moveSelection(by: -1) { onMessage?("顺序已调整") }
    }

    @objc private func contextMoveRight() {
        if state.moveSelection(by: 1) { onMessage?("顺序已调整") }
    }

    @objc private func contextBringToFront() {
        if state.bringSelectionToFront() { onMessage?("已移至最前") }
    }

    @objc private func contextSendToBack() {
        if state.sendSelectionToBack() { onMessage?("已移至最后") }
    }

    @objc private func contextRemoveSelection() {
        removeSelection()
    }

    func copySelectionToPasteboard() {
        let copied = ShelfPasteboardWriter.copyToGeneralPasteboard(
            items: state.selectedItems,
            assetsDirectory: state.assetsDirectory
        )
        onMessage?(copied > 0 ? "已复制 \(copied) 项到剪贴板" : "所选内容已不可用，无法复制")
    }

    func removeSelection() {
        pendingCollapseID = nil
        let removed = state.removeSelected()
        if removed > 0 {
            onMessage?("已移除 \(removed) 项；原文件未改动")
        }
    }

    // MARK: - Drag out (copy semantics)

    private func beginDrag(from view: ShelfItemView, event: NSEvent) {
        let selectedIDs = state.orderedIDs.filter { state.selection.selectedIDs.contains($0) }
        let availableItems = state.items.filter {
            state.selection.selectedIDs.contains($0.id) && state.availability(for: $0.id) == .available
        }
        let pasteboardItems = ShelfPasteboardWriter.pasteboardItemsForDrag(
            from: availableItems,
            internalIDs: selectedIDs,
            assetsDirectory: state.assetsDirectory
        )
        guard !pasteboardItems.isEmpty, pasteboardItems.count == availableItems.count else {
            onMessage?("所选内容已不可用，无法拖出")
            return
        }

        var draggingItems: [NSDraggingItem] = []
        for (item, pasteboardItem) in zip(availableItems, pasteboardItems) {
            let targetView = itemViewsByID[item.id] ?? view
            let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
            let preview = snapshot(of: targetView)
            draggingItem.setDraggingFrame(targetView.frame, contents: preview)
            draggingItems.append(draggingItem)
        }

        didInternalDrop = false
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    private func snapshot(of view: NSView) -> NSImage? {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let representation = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            return nil
        }
        view.cacheDisplay(in: bounds, to: representation)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(representation)
        return image
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        // Important: `.copy` only. Relied-on user files must never be moved by
        // Finder or another receiver as a side effect of dragging a card out.
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        let wasInternal = didInternalDrop
        didInternalDrop = false
        if !wasInternal && !operation.isEmpty {
            onExternalDragOutEnded?()
        }
    }

    /// Called by the panel drop destination just before it reorders cards.
    func markInternalDropPerformed() {
        didInternalDrop = true
    }

    // MARK: - Drop insertion marker

    func insertionIndex(atCanvasPoint point: NSPoint) -> Int {
        for (index, id) in orderedIDs.enumerated() {
            guard let view = itemViewsByID[id] else { continue }
            if point.x < view.frame.midX {
                return index
            }
        }
        return orderedIDs.count
    }

    func setInsertionIndicator(index: Int?) {
        let clamped = index.map { min(max($0, 0), orderedIDs.count) }
        guard clamped != insertionIndex else { return }
        insertionIndex = clamped
        needsDisplay = true
    }

    func clearInsertionIndicator() {
        if insertionIndex != nil {
            insertionIndex = nil
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let insertionIndex else { return }
        let cardY = max(4, (bounds.height - cardHeight) / 2)
        let markerWidth: CGFloat = 3
        let x: CGFloat
        if orderedIDs.isEmpty {
            x = padding - 4
        } else if insertionIndex <= 0 {
            let firstX = itemViewsByID[orderedIDs[0]]?.frame.minX ?? padding
            x = firstX - gap / 2 - markerWidth / 2
        } else if insertionIndex >= orderedIDs.count {
            let lastX = itemViewsByID[orderedIDs[orderedIDs.count - 1]]?.frame.maxX ?? bounds.width - padding
            x = lastX + gap / 2 - markerWidth / 2
        } else {
            let left = itemViewsByID[orderedIDs[insertionIndex - 1]]?.frame.maxX ?? padding
            let right = itemViewsByID[orderedIDs[insertionIndex]]?.frame.minX ?? bounds.width - padding
            x = (left + right) / 2 - markerWidth / 2
        }
        let marker = CGRect(x: x, y: cardY + 5, width: markerWidth, height: cardHeight - 10)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: marker, xRadius: markerWidth / 2, yRadius: markerWidth / 2).fill()
    }

    func scrollSelectionToVisible() {
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let id = orderedIDs.first(where: { state.selection.selectedIDs.contains($0) }),
           let view = itemViewsByID[id] {
            scrollToVisible(view.frame.insetBy(dx: -gap, dy: 0))
        }
    }
}

import AppKit
import QuartzCore
import RelayShelfCore

protocol ShelfPanelKeyHandling: AnyObject {
    func handleShelfKey(_ event: NSEvent) -> Bool
}

/// Content view for one display's tiny floating shelf. It is a drag destination
/// for the whole panel, so dropping on the header/footer works as well as on the
/// card strip. All panels observe the same ShelfState.
final class ShelfPanelView: NSView, ShelfPanelKeyHandling {
    let state: ShelfState
    let canvasView: ShelfCanvasView

    var onHide: (() -> Void)?
    var onTogglePin: (() -> Void)?
    var onToggleKeyboard: (() -> Void)?
    var onPaste: (() -> Void)?
    var onExternalDragOutEnded: (() -> Void)?

    private let effectView = NSVisualEffectView()
    private let headerStack = NSStackView()
    private let countLabel = NSTextField(labelWithString: "0 项")
    private let pinButton = ActionButton(
        symbolName: "pin",
        tooltip: "固定显示（拖出后不自动收起）",
        accessibilityLabel: "固定显示"
    )
    private let keyboardButton = ActionButton(
        symbolName: "keyboard",
        tooltip: "进入键盘操作（聚焦此浮窗）",
        accessibilityLabel: "进入键盘操作"
    )
    private let hideButton = ActionButton(
        symbolName: "chevron.down",
        symbolPointSize: 12,
        tooltip: "收起暂存架",
        accessibilityLabel: "收起暂存架"
    )
    private let scrollView = NSScrollView()
    private let footerStack = NSStackView()
    private let footerLabel = NSTextField(labelWithString: "")
    private let pasteButton = ActionButton(
        title: "粘贴剪贴板",
        symbolName: "doc.on.clipboard",
        symbolPointSize: 11,
        tooltip: "读取一次剪贴板并加入暂存架（不会后台监视剪贴板）",
        accessibilityLabel: "粘贴剪贴板"
    )
    private let outlineView = PanelOutlineView()
    private let windowDragView = WindowDragView()

    private var stateObserver: UUID?
    private var isPinned = false
    private var isKeyboardMode = false
    private var isDropTargetActive = false
    private var isInternalReorder = false
    private var toastMessage: String?
    private var toastTimer: Timer?
    private var dropIsActive = false
    private var pendingInternalIDs: [UUID]?

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { isKeyboardMode }

    var displayedItemIDsForDiagnostics: [UUID] {
        canvasView.displayedItemIDsForDiagnostics
    }

    var countTextForDiagnostics: String {
        countLabel.stringValue
    }

    init(state: ShelfState) {
        self.state = state
        self.canvasView = ShelfCanvasView(state: state)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        configureAppearance()
        configureHeader()
        configureScrollView()
        configureFooter()
        configureOutline()
        configureCallbacks()
        registerForDraggedTypes(IncomingPasteboardReader.supportedTypes + [ShelfPasteboardWriter.itemIDsType])
        stateObserver = state.addObserver { [weak self] _ in
            self?.syncFromState()
        }
        syncFromState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let stateObserver {
            state.removeObserver(stateObserver)
        }
        toastTimer?.invalidate()
    }

    // MARK: - Construction

    private func configureAppearance() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.cornerRadius = 18
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)
    }

    private func configureHeader() {
        let iconView = NSImageView()
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "tray.full", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        iconView.contentTintColor = .controlAccentColor
        iconView.setAccessibilityElement(false)

        let titleLabel = NSTextField(labelWithString: "RelayShelf")
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .labelColor

        countLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        countLabel.maximumNumberOfLines = 1
        countLabel.lineBreakMode = .byTruncatingTail

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true

        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.distribution = .fill
        headerStack.spacing = 5
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.addArrangedSubview(iconView)
        headerStack.addArrangedSubview(titleLabel)
        headerStack.addArrangedSubview(countLabel)
        headerStack.addArrangedSubview(spacer)
        headerStack.addArrangedSubview(pinButton)
        headerStack.addArrangedSubview(keyboardButton)
        headerStack.addArrangedSubview(hideButton)
        headerStack.setCustomSpacing(8, after: titleLabel)
        headerStack.setCustomSpacing(2, after: countLabel)
        addSubview(headerStack)
    }

    private func configureScrollView() {
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .automatic
        scrollView.verticalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = canvasView
        addSubview(scrollView)
    }

    private func configureFooter() {
        footerLabel.font = .systemFont(ofSize: 11, weight: .regular)
        footerLabel.textColor = .secondaryLabelColor
        footerLabel.maximumNumberOfLines = 1
        footerLabel.lineBreakMode = .byTruncatingTail
        footerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true

        footerStack.orientation = .horizontal
        footerStack.alignment = .centerY
        footerStack.distribution = .fill
        footerStack.spacing = 6
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerStack.addArrangedSubview(footerLabel)
        footerStack.addArrangedSubview(spacer)
        footerStack.addArrangedSubview(pasteButton)
        addSubview(footerStack)
    }

    private func configureOutline() {
        windowDragView.translatesAutoresizingMaskIntoConstraints = false
        windowDragView.toolTip = "拖动标题区域移动浮窗"
        addSubview(windowDragView)
        outlineView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outlineView)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            headerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            headerStack.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            headerStack.heightAnchor.constraint(equalToConstant: 30),

            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 4),
            scrollView.heightAnchor.constraint(equalToConstant: ShelfMetrics.bodyHeight),

            footerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            footerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            footerStack.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 2),
            footerStack.heightAnchor.constraint(equalToConstant: 24),
            footerStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),

            windowDragView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            windowDragView.trailingAnchor.constraint(equalTo: pinButton.leadingAnchor, constant: -4),
            windowDragView.topAnchor.constraint(equalTo: topAnchor),
            windowDragView.heightAnchor.constraint(equalToConstant: 43),

            outlineView.leadingAnchor.constraint(equalTo: leadingAnchor),
            outlineView.trailingAnchor.constraint(equalTo: trailingAnchor),
            outlineView.topAnchor.constraint(equalTo: topAnchor),
            outlineView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func configureCallbacks() {
        hideButton.handler = { [weak self] in self?.onHide?() }
        pinButton.handler = { [weak self] in self?.onTogglePin?() }
        keyboardButton.handler = { [weak self] in self?.onToggleKeyboard?() }
        pasteButton.handler = { [weak self] in self?.onPaste?() }
        canvasView.onMessage = { [weak self] message in self?.flash(message) }
        canvasView.onExternalDragOutEnded = { [weak self] in self?.onExternalDragOutEnded?() }
        setPinned(false)
        setKeyboardMode(false)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        if handleShelfKey(event) { return }
        super.keyDown(with: event)
    }

    // MARK: - State synchronization and appearance

    func syncFromState() {
        let total = state.items.count
        let selected = state.selection.selectedIDs.count
        countLabel.stringValue = selected > 0 ? "\(total) 项 · 已选 \(selected)" : "\(total) 项"
        canvasView.syncFromState()
        updateFooter()
        needsLayout = true
        layoutSubtreeIfNeeded()
        canvasView.setViewportSize(scrollView.contentSize)
        needsDisplay = true
    }

    /// Internal diagnostic for the UI self-test: confirms that the title-row
    /// drag surface sits above the labels and receives the hit at its center.
    func titleDragHandleReceivesHitForDiagnostics() -> Bool {
        guard let handle = subviews.first(where: { $0 is WindowDragView }),
              let superview = superview else {
            return false
        }
        let pointInRoot = convert(NSPoint(x: handle.frame.midX, y: handle.frame.midY), from: self)
        let pointInSuperview = convert(pointInRoot, to: superview)
        return hitTest(pointInSuperview) === handle
    }

    override func layout() {
        super.layout()
        canvasView.setViewportSize(scrollView.contentSize)
    }

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        pinButton.setSymbol(
            named: pinned ? "pin.fill" : "pin",
            tint: pinned ? .controlAccentColor : .secondaryLabelColor
        )
        pinButton.toolTip = pinned ? "取消固定（拖出后自动收起）" : "固定显示（拖出后不自动收起）"
        pinButton.setAccessibilityLabel(pinned ? "取消固定" : "固定显示")
    }

    func setKeyboardMode(_ active: Bool) {
        isKeyboardMode = active
        keyboardButton.setSymbol(
            named: "keyboard",
            tint: active ? .controlAccentColor : .secondaryLabelColor
        )
        keyboardButton.toolTip = active ? "退出键盘操作并返回之前的应用" : "进入键盘操作（聚焦此浮窗）"
        keyboardButton.setAccessibilityLabel(active ? "退出键盘操作" : "进入键盘操作")
        outlineView.isKeyboardMode = active
        updateFooter()
    }

    func setDropTarget(active: Bool, internalReorder: Bool) {
        isDropTargetActive = active
        isInternalReorder = internalReorder
        outlineView.isDropTarget = active
        updateFooter()
    }

    func flash(_ message: String) {
        toastMessage = message
        updateFooter()
        toastTimer?.invalidate()
        let timer = Timer(timeInterval: 2.6, repeats: false) { [weak self] _ in
            self?.toastMessage = nil
            self?.updateFooter()
        }
        toastTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateFooter() {
        let selected = state.selection.selectedIDs.count
        let text: String
        if let toastMessage {
            text = toastMessage
        } else if isDropTargetActive {
            text = isInternalReorder ? "拖到卡片间隙调整顺序" : "松手放入 RelayShelf"
        } else if isKeyboardMode {
            text = "←/→ 选择 · ⇧ 扩展 · ⌥ 移动 · Delete 移除 · Esc 收起"
        } else if selected > 0 {
            text = "已选 \(selected) 项 · 拖出为复制"
        } else {
            text = "拖入内容 · 双击打开 · 右键更多"
        }
        footerLabel.stringValue = text
        footerLabel.toolTip = text
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pasteboard = sender.draggingPasteboard
        if let ids = ShelfPasteboardWriter.internalIDs(from: pasteboard),
           ids.contains(where: { id in state.items.contains(where: { $0.id == id }) }) {
            pendingInternalIDs = ids
            dropIsActive = true
            setDropTarget(active: true, internalReorder: true)
            updateInsertionIndicator(sender)
            return .copy
        }

        if IncomingPasteboardReader.canRead(pasteboard) {
            pendingInternalIDs = nil
            dropIsActive = true
            canvasView.clearInsertionIndicator()
            setDropTarget(active: true, internalReorder: false)
            return .copy
        }

        pendingInternalIDs = nil
        dropIsActive = false
        setDropTarget(active: false, internalReorder: false)
        return []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard dropIsActive else { return [] }
        if pendingInternalIDs != nil {
            updateInsertionIndicator(sender)
        }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        finishDropHighlight()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropIsActive
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        if let ids = ShelfPasteboardWriter.internalIDs(from: pasteboard), !ids.isEmpty {
            let movingIDs = Set(ids)
            let targetID = reorderTarget(for: sender, movingIDs: movingIDs)
            canvasView.markInternalDropPerformed()
            let changed = state.reorder(ids: movingIDs, before: targetID)
            finishDropHighlight()
            if changed { flash("顺序已调整") }
            return true
        }

        let incoming = IncomingPasteboardReader.read(pasteboard)
        let count = state.ingest(incoming)
        finishDropHighlight()
        if count > 0 {
            flash("已添加 \(count) 项")
        } else {
            flash("没有可放入的内容")
        }
        return count > 0
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        finishDropHighlight()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        finishDropHighlight()
    }

    override func wantsPeriodicDraggingUpdates() -> Bool {
        // The insertion marker only depends on actual pointer movement events.
        // No timer-driven drag updates are needed.
        false
    }

    private func finishDropHighlight() {
        dropIsActive = false
        pendingInternalIDs = nil
        canvasView.clearInsertionIndicator()
        setDropTarget(active: false, internalReorder: false)
    }

    private func updateInsertionIndicator(_ sender: NSDraggingInfo) {
        let pointInRoot = convert(sender.draggingLocation, from: nil)
        let pointInCanvas = canvasView.convert(pointInRoot, from: self)
        let index = canvasView.insertionIndex(atCanvasPoint: pointInCanvas)
        canvasView.setInsertionIndicator(index: index)
    }

    private func reorderTarget(for sender: NSDraggingInfo, movingIDs: Set<UUID>) -> UUID? {
        let pointInRoot = convert(sender.draggingLocation, from: nil)
        let pointInCanvas = canvasView.convert(pointInRoot, from: self)
        let index = canvasView.insertionIndex(atCanvasPoint: pointInCanvas)
        let orderedIDs = state.orderedIDs
        guard index < orderedIDs.count else { return nil }
        for candidate in orderedIDs[index...] where !movingIDs.contains(candidate) {
            return candidate
        }
        return nil
    }

    // MARK: - Keyboard

    func handleShelfKey(_ event: NSEvent) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let flags = event.modifierFlags.intersection(relevant)

        switch event.keyCode {
        case 53: // Escape
            onHide?()
            return true
        case 51, 117: // Delete / Forward Delete
            canvasView.removeSelection()
            return true
        case 123, 124: // Left / Right
            let delta = event.keyCode == 123 ? -1 : 1
            if flags.contains(.option) {
                if state.moveSelection(by: delta) {
                    flash("顺序已调整")
                    canvasView.scrollSelectionToVisible()
                }
            } else {
                state.moveKeyboardSelection(by: delta, extending: flags.contains(.shift))
                canvasView.scrollSelectionToVisible()
            }
            return true
        case 36, 76: // Return / Enter
            return canvasView.openSelectedFromKeyboard()
        default:
            break
        }

        let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags.contains(.command) {
            switch characters {
            case "a":
                state.selectAll()
                canvasView.scrollSelectionToVisible()
                return true
            case "c":
                canvasView.copySelectionToPasteboard()
                return true
            case "v":
                onPaste?()
                return true
            case "w":
                onHide?()
                return true
            default:
                return false
            }
        }

        if flags.isEmpty, characters == "p" {
            onTogglePin?()
            return true
        }
        return false
    }
}

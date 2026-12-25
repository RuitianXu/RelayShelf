import AppKit
import QuartzCore

enum ShelfMetrics {
    static let size = CGSize(width: 440, height: 262)
    static let cardSize = CGSize(width: 124, height: 160)
    static let cardGap: CGFloat = 10
    static let canvasPadding: CGFloat = 14
    static let bodyHeight: CGFloat = 184
}

/// A compact symbol/text button that runs a closure. Using an explicit target
/// closure keeps selectors out of view controllers and avoids retain cycles.
final class ActionButton: NSButton {
    var handler: (() -> Void)?

    init(
        title: String = "",
        symbolName: String? = nil,
        symbolPointSize: CGFloat = 13,
        tooltip: String,
        accessibilityLabel: String? = nil,
        tint: NSColor? = nil,
        handler: @escaping () -> Void = {}
    ) {
        self.handler = handler
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        refusesFirstResponder = true
        self.title = title
        if !title.isEmpty {
            font = .systemFont(ofSize: 11.5, weight: .medium)
        }
        if let symbolName {
            let configuration = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .medium)
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?.withSymbolConfiguration(configuration)
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            imageHugsTitle = true
        }
        contentTintColor = tint ?? (title.isEmpty ? .secondaryLabelColor : .controlAccentColor)
        toolTip = tooltip
        setAccessibilityLabel(accessibilityLabel ?? (title.isEmpty ? tooltip : title))
        target = self
        action = #selector(performAction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize {
        if title.isEmpty {
            return NSSize(width: 28, height: 28)
        }
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 4, height: max(22, base.height))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override var needsPanelToBecomeKey: Bool {
        (window as? ShelfPanel)?.keyboardModeEnabled ?? false
    }

    @objc private func performAction() {
        handler?()
    }

    func setSymbol(named name: String, tint: NSColor, pointSize: CGFloat = 13) {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        contentTintColor = tint
        needsDisplay = true
    }
}

final class ThumbnailBackdropView: NSView {
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.labelColor.withAlphaComponent(0.055).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
    }
}

/// Transparent hit area over the title row. Dragging it moves the floating
/// window with AppKit's normal window-drag loop; the open-hand cursor makes the
/// affordance discoverable without adding a bulky title bar.
final class WindowDragView: NSView {
    private var dragStartPhysicalMouse = NSPoint.zero
    private var dragStartWindowOrigin = NSPoint.zero
    private var lastDragLocal = NSPoint.zero
    private var isDraggingWindow = false

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        isDraggingWindow = true
        dragStartPhysicalMouse = NSEvent.mouseLocation
        lastDragLocal = event.locationInWindow
        dragStartWindowOrigin = window.frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingWindow, let window else { return }
        let physicalMouse = NSEvent.mouseLocation
        let origin: NSPoint
        if physicalMouse != dragStartPhysicalMouse {
            // Real mouse (or system-level input): follow the physical pointer
            // delta from the start of this drag. Using screen coordinates avoids
            // feedback from the window moving underneath the cursor.
            origin = NSPoint(
                x: dragStartWindowOrigin.x + physicalMouse.x - dragStartPhysicalMouse.x,
                y: dragStartWindowOrigin.y + physicalMouse.y - dragStartPhysicalMouse.y
            )
        } else {
            // Window-directed synthetic drags keep the real pointer stationary
            // and report cumulative window-local positions. Apply their
            // incremental delta to the current (possibly clamped) origin.
            origin = NSPoint(
                x: window.frame.origin.x + event.locationInWindow.x - lastDragLocal.x,
                y: window.frame.origin.y + event.locationInWindow.y - lastDragLocal.y
            )
        }
        lastDragLocal = event.locationInWindow
        window.setFrameOrigin(origin)
    }

    override func mouseUp(with event: NSEvent) {
        isDraggingWindow = false
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }
}


/// Draws the narrow window outline and the stronger accent states for keyboard
/// mode and an active drag. It sits above the content but ignores hit testing.
final class PanelOutlineView: NSView {
    var isDropTarget = false {
        didSet { if oldValue != isDropTarget { needsDisplay = true } }
    }

    var isKeyboardMode = false {
        didSet { if oldValue != isKeyboardMode { needsDisplay = true } }
    }

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 17, yRadius: 17)
        if isDropTarget {
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2.5
        } else if isKeyboardMode {
            NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
            path.lineWidth = 1.5
        } else {
            NSColor.separatorColor.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 1
        }
        path.stroke()
    }
}

final class EmptyShelfView: NSView {
    private let stack = NSStackView()

    override var isOpaque: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: 320, height: 92) }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true

        let iconView = NSImageView()
        let configuration = NSImage.SymbolConfiguration(pointSize: 27, weight: .thin)
        iconView.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        iconView.contentTintColor = .tertiaryLabelColor
        iconView.imageScaling = .scaleProportionallyDown

        let title = NSTextField(labelWithString: "拖入文件、图片、链接或文字")
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = .secondaryLabelColor
        title.alignment = .center

        let subtitle = NSTextField(labelWithString: "内容会留在本机，直到你移除它")
        subtitle.font = .systemFont(ofSize: 11, weight: .regular)
        subtitle.textColor = .tertiaryLabelColor
        subtitle.alignment = .center

        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(subtitle)
        stack.setCustomSpacing(6, after: iconView)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

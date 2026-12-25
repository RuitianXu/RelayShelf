import AppKit
import RelayShelfCore

/// One card. Drawing and hit testing are kept on this view so a click anywhere
/// except its remove button becomes a selection or drag in the canvas.
final class ShelfItemView: NSView {
    let itemID: UUID
    private(set) var item: ShelfItem
    private var representedAvailability: ItemAvailability
    private(set) var isSelected: Bool

    var onMouseDown: ((ShelfItemView, NSEvent) -> Bool)?
    var onMouseDragged: ((ShelfItemView, NSEvent) -> Void)?
    var onMouseUp: ((ShelfItemView, NSEvent) -> Void)?
    var onRemove: ((UUID) -> Void)?
    var onContextMenu: ((ShelfItemView, NSEvent) -> Void)?

    private let thumbnailBackdrop = ThumbnailBackdropView()
    private let thumbnailView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let removeButton: ActionButton
    private let assetsDirectory: URL
    private var dragArmed = false
    private var mouseDownLocation = NSPoint.zero

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(
        item: ShelfItem,
        availability: ItemAvailability,
        selected: Bool,
        assetsDirectory: URL
    ) {
        self.itemID = item.id
        self.item = item
        self.representedAvailability = availability
        self.isSelected = selected
        self.assetsDirectory = assetsDirectory
        self.removeButton = ActionButton(
            symbolName: "xmark.circle.fill",
            symbolPointSize: 11.5,
            tooltip: "移除卡片（不会删除原文件）",
            accessibilityLabel: "移除 \(item.title)",
            tint: .tertiaryLabelColor
        )
        super.init(frame: .zero)
        wantsLayer = false
        addSubview(thumbnailBackdrop)
        addSubview(thumbnailView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(removeButton)
        configureSubviews()
        removeButton.handler = { [weak self] in
            guard let self else { return }
            self.onRemove?(self.itemID)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        apply(item: item, availability: availability, selected: selected, force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureSubviews() {
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.imageAlignment = .alignCenter
        thumbnailView.setAccessibilityElement(false)

        titleLabel.isEditable = false
        titleLabel.isSelectable = false
        titleLabel.isBordered = false
        titleLabel.drawsBackground = false
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.usesSingleLineMode = false
        titleLabel.cell?.wraps = true
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.cell?.isScrollable = false
        titleLabel.setAccessibilityElement(false)

        subtitleLabel.isEditable = false
        subtitleLabel.isSelectable = false
        subtitleLabel.isBordered = false
        subtitleLabel.drawsBackground = false
        subtitleLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setAccessibilityElement(false)
    }

    func apply(
        item: ShelfItem,
        availability: ItemAvailability,
        selected: Bool,
        force: Bool = false
    ) {
        let contentChanged = force || item != self.item || availability != representedAvailability
        self.item = item
        self.representedAvailability = availability
        self.isSelected = selected
        if contentChanged {
            updateContent()
        }
        let selectionText = selected ? "已选中" : "未选中"
        setAccessibilityLabel("\(item.title)，\(subtitleLabel.stringValue)，\(selectionText)")
        needsDisplay = true
    }

    private func updateContent() {
        let available = representedAvailability == .available
        titleLabel.stringValue = item.title
        thumbnailView.image = image(for: item, available: available)
        thumbnailView.alphaValue = available ? 0.96 : 0.32
        removeButton.setAccessibilityLabel("移除 \(item.title)")

        switch representedAvailability {
        case .available:
            titleLabel.textColor = .labelColor
            subtitleLabel.textColor = .secondaryLabelColor
            subtitleLabel.stringValue = typeAndSizeDescription(for: item)
        case .missing:
            titleLabel.textColor = .secondaryLabelColor
            subtitleLabel.textColor = .systemRed
            subtitleLabel.stringValue = missingDescription(for: item)
        case .unreadable:
            titleLabel.textColor = .secondaryLabelColor
            subtitleLabel.textColor = .systemRed
            subtitleLabel.stringValue = "无法读取（权限不足）"
        }
    }

    private func typeAndSizeDescription(for item: ShelfItem) -> String {
        let type: String
        switch item.kind {
        case .file:
            let ext = (item.referencePath as NSString?)?.pathExtension ?? ""
            type = ext.isEmpty ? "文件" : "\(ext.uppercased()) 文件"
        case .folder:
            type = "文件夹"
        case .image:
            type = "图片"
        case .url:
            type = "链接"
        case .text:
            type = "文字"
        }

        if item.kind == .text, let text = item.text, !text.isEmpty {
            return "\(type) · \(text.count) 字"
        }
        if let byteSize = item.byteSize, byteSize > 0, item.kind != .folder {
            let size = ShelfItemView.localizedByteCount(byteSize)
            return "\(type) · \(size)"
        }
        return type
    }

    private static func localizedByteCount(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) 字节" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unitIndex = -1
        while value >= 1024, unitIndex < units.count - 1 {
            value /= 1024
            unitIndex += 1
        }
        let format = value >= 100 ? "%.0f %@" : "%.1f %@"
        return String(format: format, value, units[max(0, unitIndex)])
    }

    private func missingDescription(for item: ShelfItem) -> String {
        switch item.kind {
        case .file, .folder:
            return "已移走或不存在"
        case .image:
            return "临时副本已丢失"
        case .url:
            return "链接内容无效"
        case .text:
            return "文字内容无效"
        }
    }

    private func image(for item: ShelfItem, available: Bool) -> NSImage? {
        let symbolName: String
        let tint: NSColor
        switch item.kind {
        case .file, .folder:
            if let path = item.referencePath {
                let icon = NSWorkspace.shared.icon(forFile: path)
                icon.size = NSSize(width: 64, height: 64)
                return icon
            }
            symbolName = item.kind == .folder ? "folder" : "doc"
            tint = .secondaryLabelColor
        case .image:
            guard available,
                  let url = item.resolvedURL(assetsDirectory: assetsDirectory),
                  let image = NSImage(contentsOf: url) else {
                symbolName = "photo"
                tint = .secondaryLabelColor
                break
            }
            return image
        case .url:
            symbolName = "link"
            tint = .controlAccentColor
        case .text:
            symbolName = "text.alignleft"
            tint = .secondaryLabelColor
        }

        let configuration = NSImage.SymbolConfiguration(pointSize: 31, weight: .regular)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        thumbnailView.contentTintColor = tint
        return image
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        thumbnailBackdrop.frame = CGRect(x: (width - 92) / 2, y: 9, width: 92, height: 80)
        thumbnailView.frame = CGRect(x: (width - 88) / 2, y: 11, width: 88, height: 76)
        titleLabel.frame = CGRect(x: 9, y: 92, width: width - 18, height: 34)
        subtitleLabel.frame = CGRect(x: 9, y: 129, width: width - 18, height: 15)
        removeButton.frame = CGRect(x: width - 29, y: 2, width: 26, height: 26)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2
        } else {
            NSColor.controlBackgroundColor.withAlphaComponent(0.58).setFill()
            path.fill()
            NSColor.separatorColor.withAlphaComponent(0.65).setStroke()
            path.lineWidth = 1
        }
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === removeButton { return removeButton }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = event.locationInWindow
        dragArmed = onMouseDown?(self, event) ?? false
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragArmed else { return }
        let dx = event.locationInWindow.x - mouseDownLocation.x
        let dy = event.locationInWindow.y - mouseDownLocation.y
        if dx * dx + dy * dy >= 16 {
            dragArmed = false
            onMouseDragged?(self, event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragArmed = false
        onMouseUp?(self, event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(self, event)
    }
}

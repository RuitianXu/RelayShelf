import AppKit
import RelayShelfCore

/// One settings window. Its controls write AppSettings; AppDelegate observes
/// the corresponding notification and applies the change immediately.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let settings: AppSettings
    var shortcutIsRegistered: (() -> Bool)?
    var onOpenPrivacy: (() -> Void)?
    var onOpenDataFolder: (() -> Void)?

    private let window: NSWindow
    private let shortcutPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let dwellPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let edgeCheckbox: NSButton
    private let hotkeyStatusLabel: NSTextField
    private var hasCenteredOnce = false

    override init() {
        fatalError("Use init(settings:)")
    }

    init(settings: AppSettings) {
        self.settings = settings
        self.edgeCheckbox = NSButton(
            checkboxWithTitle: "启用边缘拖拽手势",
            target: nil,
            action: nil
        )
        self.hotkeyStatusLabel = NSTextField(wrappingLabelWithString: "")
        self.window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 474, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "RelayShelf 设置"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        buildContent()
        refreshFromSettings()
    }

    func show() {
        refreshFromSettings()
        if !hasCenteredOnce {
            window.center()
            hasCenteredOnce = true
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func refreshFromSettings() {
        shortcutPopup.selectItem(at: ShortcutChoice.allCases.firstIndex(of: settings.shortcut) ?? 0)
        edgeCheckbox.state = settings.edgeGesturesEnabled ? .on : .off
        dwellPopup.isEnabled = settings.edgeGesturesEnabled
        if let index = AppSettings.dwellChoices.firstIndex(where: { abs($0 - settings.dwellDuration) < 0.001 }) {
            dwellPopup.selectItem(at: index)
        } else {
            dwellPopup.selectItem(at: 1)
        }
        updateHotkeyStatus()
    }

    private func buildContent() {
        guard let content = window.contentView else { return }
        content.wantsLayer = true

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20)
        ])

        let title = NSTextField(labelWithString: "RelayShelf 设置")
        title.font = .systemFont(ofSize: 19, weight: .semibold)
        let titleDetail = NSTextField(wrappingLabelWithString: "所有选项立即生效，数据只保存在这台 Mac 上。")
        titleDetail.font = .systemFont(ofSize: 11.5)
        titleDetail.textColor = .secondaryLabelColor

        let summonHeading = sectionHeading("召唤")
        shortcutPopup.addItems(withTitles: ShortcutChoice.allCases.map { choice in
            choice == .optionCommandR ? "\(choice.displayName)（默认）" : choice.displayName
        })
        shortcutPopup.target = self
        shortcutPopup.action = #selector(shortcutChanged)
        shortcutPopup.toolTip = "系统级全局快捷键；不会监听键盘输入。"
        let summonRow = row(label: "全局快捷键", control: shortcutPopup)

        let summonHint = NSTextField(wrappingLabelWithString: "也可以随时点击菜单栏图标手动显示或隐藏暂存架。快捷键被占用时，其它入口仍然可用。")
        summonHint.font = .systemFont(ofSize: 11)
        summonHint.textColor = .secondaryLabelColor

        hotkeyStatusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        hotkeyStatusLabel.maximumNumberOfLines = 2
        hotkeyStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        edgeCheckbox.target = self
        edgeCheckbox.action = #selector(edgeToggleChanged)
        edgeCheckbox.font = .systemFont(ofSize: 13, weight: .regular)
        edgeCheckbox.toolTip = "只对真正的拖动生效；停在屏幕边缘约 0.6 秒才召出，普通鼠标移动和屏幕内部接缝不会触发。"

        dwellPopup.addItems(withTitles: AppSettings.dwellChoices.map { String(format: "%.1f 秒", $0) })
        dwellPopup.target = self
        dwellPopup.action = #selector(dwellChanged)
        dwellPopup.toolTip = "需要持续停留的时间。时间越长越不容易误触。"
        let dwellRow = row(label: "停留时间", control: dwellPopup)

        let edgeDetail = NSTextField(wrappingLabelWithString: "仅在检测到鼠标左键拖动后，在显示器的可用外边缘开始计时；不会监听普通鼠标移动、键盘输入或后台剪贴板，也不会在屏幕之间的接缝触发。")
        edgeDetail.font = .systemFont(ofSize: 11)
        edgeDetail.textColor = .secondaryLabelColor

        let privacyDetail = NSTextField(wrappingLabelWithString: "RelayShelf 不请求网络、屏幕录制或辅助功能权限。边缘手势只使用鼠标事件；若系统策略屏蔽这些事件，菜单栏和快捷键仍是完整的手动入口。")
        privacyDetail.font = .systemFont(ofSize: 11)
        privacyDetail.textColor = .secondaryLabelColor

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8
        let permissionButton = NSButton(title: "权限说明…", target: self, action: #selector(showPrivacyInfo))
        let dataButton = NSButton(title: "打开数据文件夹", target: self, action: #selector(openDataFolder))
        let doneButton = NSButton(title: "完成", target: self, action: #selector(closeWindow))
        doneButton.keyEquivalent = "\r"
        permissionButton.bezelStyle = .rounded
        dataButton.bezelStyle = .rounded
        doneButton.bezelStyle = .rounded
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        buttons.addArrangedSubview(permissionButton)
        buttons.addArrangedSubview(dataButton)
        buttons.addArrangedSubview(spacer)
        buttons.addArrangedSubview(doneButton)

        let separatorOne = separator()
        let separatorTwo = separator()

        stack.addArrangedSubview(title)
        stack.setCustomSpacing(2, after: title)
        stack.addArrangedSubview(titleDetail)
        stack.setCustomSpacing(14, after: titleDetail)
        stack.addArrangedSubview(summonHeading)
        stack.addArrangedSubview(summonRow)
        stack.addArrangedSubview(summonHint)
        stack.addArrangedSubview(hotkeyStatusLabel)
        stack.setCustomSpacing(12, after: hotkeyStatusLabel)
        stack.addArrangedSubview(separatorOne)
        stack.addArrangedSubview(sectionHeading("边缘拖拽手势"))
        stack.addArrangedSubview(edgeCheckbox)
        stack.addArrangedSubview(dwellRow)
        stack.addArrangedSubview(edgeDetail)
        stack.setCustomSpacing(12, after: edgeDetail)
        stack.addArrangedSubview(separatorTwo)
        stack.addArrangedSubview(sectionHeading("权限与本地数据"))
        stack.addArrangedSubview(privacyDetail)
        stack.setCustomSpacing(14, after: privacyDetail)
        stack.addArrangedSubview(buttons)

        for view in [
            titleDetail, summonRow, summonHint, hotkeyStatusLabel,
            separatorOne, edgeCheckbox, dwellRow, edgeDetail, separatorTwo,
            privacyDetail, buttons
        ] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        content.layoutSubtreeIfNeeded()
        let fitting = stack.fittingSize
        let height = ceil(fitting.height) + 44
        window.setContentSize(NSSize(width: 474, height: min(max(height, 320), 680)))
    }

    private func sectionHeading(_ value: String) -> NSTextField {
        let label = NSTextField(labelWithString: value)
        label.font = .systemFont(ofSize: 12.5, weight: .semibold)
        label.textColor = .labelColor
        return label
    }

    private func row(label: String, control: NSView) -> NSView {
        let labelView = NSTextField(labelWithString: label)
        labelView.font = .systemFont(ofSize: 13)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [labelView, spacer, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        control.translatesAutoresizingMaskIntoConstraints = false
        control.widthAnchor.constraint(greaterThanOrEqualToConstant: 170).isActive = true
        return row
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private func updateHotkeyStatus() {
        let choice = settings.shortcut
        if choice == .disabled {
            hotkeyStatusLabel.stringValue = "快捷键已关闭；仍可通过菜单栏或边缘手势使用。"
            hotkeyStatusLabel.textColor = .secondaryLabelColor
        } else if shortcutIsRegistered?() == true {
            hotkeyStatusLabel.stringValue = "\(choice.displayName) 已生效。"
            hotkeyStatusLabel.textColor = .secondaryLabelColor
        } else {
            hotkeyStatusLabel.stringValue = "该快捷键被系统或其他应用占用，请换一个组合；菜单栏入口仍然可用。"
            hotkeyStatusLabel.textColor = .systemOrange
        }
    }

    // MARK: - Actions

    @objc private func shortcutChanged() {
        let all = ShortcutChoice.allCases
        guard shortcutPopup.indexOfSelectedItem >= 0, shortcutPopup.indexOfSelectedItem < all.count else { return }
        settings.setShortcut(all[shortcutPopup.indexOfSelectedItem])
        updateHotkeyStatus()
    }

    @objc private func dwellChanged() {
        let choices = AppSettings.dwellChoices
        let index = dwellPopup.indexOfSelectedItem
        guard index >= 0, index < choices.count else { return }
        settings.setDwellDuration(choices[index])
    }

    @objc private func edgeToggleChanged() {
        settings.setEdgeGesturesEnabled(edgeCheckbox.state == .on)
        dwellPopup.isEnabled = settings.edgeGesturesEnabled
    }

    @objc private func showPrivacyInfo() {
        onOpenPrivacy?()
    }

    @objc private func openDataFolder() {
        onOpenDataFolder?()
    }

    @objc private func closeWindow() {
        window.performClose(nil)
    }
}

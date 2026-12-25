import AppKit
import Darwin
import RelayShelfCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var settings: AppSettings!
    private var state: ShelfState!
    private var persistence: ShelfPersistence!
    private var hotkeyManager: HotkeyManager!
    private var screenCoordinator: ScreenCoordinator!
    private var edgeGestureController: EdgeGestureController!
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var stateObserver: UUID?
    private var settingsWindowController: SettingsWindowController?
    private var appliedShortcut: ShortcutChoice?
    private var queuedErrors: [String] = []
    private var isShowingError = false
    private var didFinishLaunching = false
    private var smokeStartCPUTime: TimeInterval = 0
    private var smokeStartUptime: TimeInterval = 0

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let dataDirectory = AppDelegate.dataDirectoryURL()
        persistence = ShelfPersistence(directoryURL: dataDirectory)
        state = ShelfState(persistence: persistence)
        settings = AppSettings()

        hotkeyManager = HotkeyManager()
        hotkeyManager.onPressed = { [weak self] in
            self?.screenCoordinator.toggleFromPointer()
        }

        screenCoordinator = ScreenCoordinator(state: state)
        screenCoordinator.onPasteRequested = { [weak self] in
            self?.pasteFromClipboard()
        }

        edgeGestureController = EdgeGestureController(
            layout: screenCoordinator.layout,
            dwellDuration: settings.dwellDuration
        )
        edgeGestureController.onTrigger = { [weak self] zone, point in
            self?.screenCoordinator.showFromEdge(zone, pointer: point)
        }
        screenCoordinator.onLayoutDidChange = { [weak self] layout in
            self?.edgeGestureController.updateLayout(layout)
        }
        edgeGestureController.setEnabled(settings.edgeGesturesEnabled)

        state.onError = { [weak self] message in
            self?.enqueueError(message)
        }
        stateObserver = state.addObserver { [weak self] _ in
            self?.stateDidChange()
        }

        setUpStatusItem()
        registerNotifications()
        applyShortcutIfNeeded()
        updateStatusButton()
        rebuildStatusMenu()

        didFinishLaunching = true

        // Launching the app should reveal the shelf without activating it;
        // afterwards it lives in the menu bar. Re-opening the app or activating
        // it again from Finder/LS will also show the shelf.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            _ = self.screenCoordinator.showOnPointerDisplay()
        }
        if let warning = state.startupWarning {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.presentStartupWarning(warning)
            }
        }
        if let smokePath = ProcessInfo.processInfo.environment["RELAYSHELF_SMOKE_OUTPUT"],
           !smokePath.isEmpty {
            scheduleSmokeReport(at: URL(fileURLWithPath: smokePath))
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, didFinishLaunching {
            _ = screenCoordinator.showOnPointerDisplay()
        }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let stateObserver {
            state.removeObserver(stateObserver)
        }
        edgeGestureController?.setEnabled(false)
        hotkeyManager?.setShortcut(.disabled)
    }

    private static func dataDirectoryURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["RELAYSHELF_DATA_DIRECTORY"],
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("RelayShelf", isDirectory: true)
    }

    /// Development smoke hook. It exercises the ordinary AppDelegate startup
    /// (status item, menu, shortcuts, monitor setup, first panel), writes one
    /// local JSON snapshot, and terminates. No hook runs unless the environment
    /// variable is explicitly set by a test script.
    private func scheduleSmokeReport(at url: URL) {
        let timer = Timer(timeInterval: 2.0, repeats: false) { [weak self] _ in
            self?.beginSmokeIdleMeasurement(at: url)
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func beginSmokeIdleMeasurement(at url: URL) {
        smokeStartCPUTime = AppDelegate.currentCPUTimeSeconds()
        smokeStartUptime = ProcessInfo.processInfo.systemUptime
        // Let the just-shown panel settle, then measure a 3 s idle window.
        let timer = Timer(timeInterval: 3.0, repeats: false) { [weak self] _ in
            self?.writeSmokeReportAndTerminate(to: url)
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func writeSmokeReportAndTerminate(to url: URL) {
        rebuildStatusMenu()
        let elapsed = max(0.001, ProcessInfo.processInfo.systemUptime - smokeStartUptime)
        let cpuDelta = max(0, AppDelegate.currentCPUTimeSeconds() - smokeStartCPUTime)
        let idleCPUPercent = cpuDelta / elapsed * 100
        let visiblePanels: [[String: Any]] = NSApp.windows.compactMap { window in
            guard window.isVisible, let rootView = window.contentView as? ShelfPanelView else {
                return nil
            }
            return [
                "frame": NSStringFromRect(window.frame),
                "screen": window.screen?.localizedName ?? "",
                "displayedItems": rootView.displayedItemIDsForDiagnostics.count,
                "header": rootView.countTextForDiagnostics
            ]
        }
        let report: [String: Any] = [
            "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
            "statusItemIsVisible": statusItem.isVisible,
            "statusItemHasButton": statusItem.button != nil,
            "statusItemHasImage": statusItem.button?.image != nil,
            "statusMenuHasQuit": statusMenu.items.contains { $0.action == #selector(quitRelayShelf) },
            "statusMenuTitles": statusMenu.items.map(\.title),
            "shortcut": settings.shortcut.displayName,
            "hotkeyRegistered": settings.shortcut == .disabled || hotkeyManager.lastRegistrationStatus == noErr,
            "edgeGesturesEnabled": settings.edgeGesturesEnabled,
            "edgeEventMonitorsInstalled": edgeGestureController.hasEventMonitors,
            "visiblePanelCount": visiblePanels.count,
            "visiblePanels": visiblePanels,
            "displayCount": screenCoordinator.layout.displays.count,
            "dataDirectory": persistence.directoryURL.path,
            "itemCount": state.items.count,
            "hasStartupWarning": state.startupWarning != nil,
            "idleSampleWallSeconds": elapsed,
            "idleCPUPercent": idleCPUPercent,
            "physicalFootprintBytes": AppDelegate.physicalFootprintBytes() ?? 0
        ]
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(
                withJSONObject: report,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            try data.write(to: url, options: .atomic)
        } catch {
            fputs("RelayShelf smoke report failed: \(error.localizedDescription)\n", stderr)
        }
        NSApp.terminate(nil)
    }

    private static func currentCPUTimeSeconds() -> TimeInterval {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func timevalSeconds(_ value: timeval) -> TimeInterval {
            TimeInterval(value.tv_sec) + TimeInterval(value.tv_usec) / 1_000_000
        }
        return timevalSeconds(usage.ru_utime) + timevalSeconds(usage.ru_stime)
    }

    private static func physicalFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { integerPointer in
                task_info(
                    mach_task_self_,
                    task_flavor_t(TASK_VM_INFO),
                    integerPointer,
                    &count
                )
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return UInt64(info.phys_footprint)
    }

    private func registerNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsDidChange),
            name: .relayShelfSettingsDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        workspaceCenter.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
    }

    @objc private func screenParametersDidChange() {
        screenCoordinator.refreshLayout()
        state.refreshAvailability()
    }

    @objc private func systemDidWake() {
        screenCoordinator.refreshLayout()
        state.refreshAvailability()
    }

    // MARK: - Settings

    @objc private func settingsDidChange() {
        applyShortcutIfNeeded()
        edgeGestureController.setEnabled(settings.edgeGesturesEnabled)
        edgeGestureController.setDwellDuration(settings.dwellDuration)
        updateStatusButton()
        settingsWindowController?.refreshFromSettings()
    }

    private func applyShortcutIfNeeded() {
        guard appliedShortcut != settings.shortcut else { return }
        appliedShortcut = settings.shortcut
        _ = hotkeyManager.setShortcut(settings.shortcut)
        settingsWindowController?.refreshFromSettings()
    }

    private func makeSettingsControllerIfNeeded() -> SettingsWindowController {
        if let settingsWindowController { return settingsWindowController }
        let controller = SettingsWindowController(settings: settings)
        controller.shortcutIsRegistered = { [weak self] in
            guard let self else { return false }
            return self.hotkeyManager.currentShortcut == self.settings.shortcut
                && self.hotkeyManager.lastRegistrationStatus == noErr
        }
        controller.onOpenPrivacy = { [weak self] in self?.showPrivacyInfo() }
        controller.onOpenDataFolder = { [weak self] in self?.openDataFolder() }
        settingsWindowController = controller
        return controller
    }

    @objc private func openSettings() {
        makeSettingsControllerIfNeeded().show()
    }

    private func openDataFolder() {
        do {
            try FileManager.default.createDirectory(
                at: persistence.directoryURL,
                withIntermediateDirectories: true
            )
        } catch {
            enqueueError("无法创建数据文件夹：\(error.localizedDescription)")
            return
        }
        NSWorkspace.shared.open(persistence.directoryURL)
    }

    private func showPrivacyInfo() {
        runModalAlert { alert in
            alert.alertStyle = .informational
            alert.messageText = "RelayShelf 的权限与本地数据"
            alert.informativeText = [
                "RelayShelf 不接入网络，不请求屏幕录制、辅助功能、输入监控、相机、麦克风或通讯录权限。",
                "",
                "边缘拖拽手势只通过 AppKit 的全局事件监视器接收鼠标左键的按下、拖动和松开，不接收键盘事件。按照 Apple 文档，仅监听按键才需要辅助功能信任。",
                "",
                "快捷键使用系统的 RegisterEventHotKey。剪贴板只会在拖放或你点击“粘贴剪贴板”等明确操作时读取，不在后台轮询或采集。",
                "",
                "若企业安全策略屏蔽了全局鼠标事件，边缘手势会没有反应；菜单栏、快捷键和“粘贴剪贴板”仍可使用，不会丢失暂存内容。"
            ].joined(separator: "\n")
            alert.addButton(withTitle: "好")
        }
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let initial = NSImage(systemSymbolName: "tray", accessibilityDescription: "RelayShelf")
        initial?.isTemplate = true
        item.button?.image = initial
        item.button?.imagePosition = .imageOnly
        item.button?.toolTip = "RelayShelf"
        item.button?.setAccessibilityLabel("RelayShelf 菜单栏入口")

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
        statusMenu = menu
    }

    private func updateStatusButton() {
        guard let button = statusItem?.button else { return }
        let symbol = state.items.isEmpty ? "tray" : "tray.full"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "RelayShelf")
        image?.isTemplate = true
        button.image = image
        button.toolTip = "RelayShelf · \(state.items.count) 项"
        button.setAccessibilityLabel("RelayShelf 菜单栏入口，\(state.items.count) 项")
    }

    private func stateDidChange() {
        updateStatusButton()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        guard let menu = statusMenu else { return }
        menu.removeAllItems()

        let selected = state.selection.selectedIDs.count
        let countText = selected > 0
            ? "\(state.items.count) 项 · 已选 \(selected)"
            : "\(state.items.count) 项"
        let header = NSMenuItem(title: "RelayShelf · \(countText)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        addMenuItem(
            to: menu,
            title: "显示 / 隐藏暂存架（当前屏幕）",
            action: #selector(toggleShelfFromMenu)
        )
        let hotkeyText = settings.shortcut == .disabled ? "已关闭" : settings.shortcut.displayName
        let hint = NSMenuItem(title: "快捷键：\(hotkeyText)", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        hint.indentationLevel = 1
        menu.addItem(hint)

        if settings.shortcut != .disabled, hotkeyManager.lastRegistrationStatus != noErr {
            let warn = NSMenuItem(title: "快捷键不可用（被占用）；可到设置中更换", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            warn.indentationLevel = 1
            menu.addItem(warn)
        }
        if settings.edgeGesturesEnabled, !edgeGestureController.hasEventMonitors {
            let warn = NSMenuItem(title: "边缘手势不可用；请用菜单栏或快捷键", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            warn.indentationLevel = 1
            menu.addItem(warn)
        }

        addMenuItem(
            to: menu,
            title: "在全部屏幕显示",
            action: #selector(showOnAllScreens),
            enabled: !screenCoordinator.layout.displays.isEmpty
        )
        addMenuItem(
            to: menu,
            title: "全部收起",
            action: #selector(hideAllPanels),
            enabled: screenCoordinator.hasVisiblePanels
        )
        menu.addItem(.separator())
        addMenuItem(
            to: menu,
            title: "键盘打开暂存架（聚焦）",
            action: #selector(openShelfWithKeyboard)
        )
        addMenuItem(
            to: menu,
            title: "从剪贴板添加",
            action: #selector(pasteClipboardFromMenu)
        )
        addMenuItem(
            to: menu,
            title: "清空暂存架…",
            action: #selector(confirmClearAll),
            enabled: !state.items.isEmpty
        )
        menu.addItem(.separator())

        let edgeToggle = addMenuItem(
            to: menu,
            title: "边缘拖拽手势（停留 \(String(format: "%.1f", settings.dwellDuration)) 秒）",
            action: #selector(toggleEdgeGesturesFromMenu)
        )
        edgeToggle.state = settings.edgeGesturesEnabled ? .on : .off

        addMenuItem(to: menu, title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        addMenuItem(to: menu, title: "权限与隐私说明…", action: #selector(showPrivacyFromMenu))
        menu.addItem(.separator())
        addMenuItem(
            to: menu,
            title: "退出 RelayShelf",
            action: #selector(quitRelayShelf),
            keyEquivalent: "q"
        )
    }

    @discardableResult
    private func addMenuItem(
        to menu: NSMenu,
        title: String,
        action: Selector,
        enabled: Bool = true,
        keyEquivalent: String = ""
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    // MARK: - Menu actions

    @objc private func toggleShelfFromMenu() {
        screenCoordinator.toggleFromPointer()
    }

    @objc private func showOnAllScreens() {
        screenCoordinator.showOnAllDisplays()
    }

    @objc private func hideAllPanels() {
        screenCoordinator.hideAll()
    }

    @objc private func openShelfWithKeyboard() {
        screenCoordinator.showKeyboardOnPointerDisplay()
    }

    @objc private func pasteClipboardFromMenu() {
        pasteFromClipboard()
    }

    private func pasteFromClipboard() {
        let count = state.ingestPasteboard(.general)
        let message: String
        if count > 0 {
            message = "已从剪贴板添加 \(count) 项"
        } else {
            message = "剪贴板里没有可添加的文件、图片、链接或文字"
        }
        if !screenCoordinator.hasVisiblePanels {
            _ = screenCoordinator.showOnPointerDisplay()
        }
        screenCoordinator.flashOnVisiblePanels(message)
    }

    @objc private func confirmClearAll() {
        guard !state.items.isEmpty else { return }
        let count = state.items.count
        let response = runModalAlert { alert in
            alert.alertStyle = .warning
            alert.messageText = "清空暂存架？"
            alert.informativeText = "将移除 \(count) 张卡片。原始文件不会被删除；RelayShelf 自己管理的临时图片副本会一并清理。此操作不可撤销。"
            alert.addButton(withTitle: "清空")
            alert.addButton(withTitle: "取消")
        }
        guard response == .alertFirstButtonReturn else { return }
        if state.clearAll() {
            screenCoordinator.flashOnVisiblePanels("已清空 \(count) 项；原文件未改动")
        }
    }

    @objc private func toggleEdgeGesturesFromMenu() {
        settings.setEdgeGesturesEnabled(!settings.edgeGesturesEnabled)
    }

    @objc private func showPrivacyFromMenu() {
        showPrivacyInfo()
    }

    @objc private func quitRelayShelf() {
        NSApp.terminate(nil)
    }

    // MARK: - Alerts and recovery

    @discardableResult
    private func runModalAlert(_ configure: (NSAlert) -> Void) -> NSApplication.ModalResponse {
        let prior = NSWorkspace.shared.frontmostApplication
        let priorIsOurs = prior?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        if !priorIsOurs {
            NSApp.activate()
        }
        let alert = NSAlert()
        configure(alert)
        let response = alert.runModal()
        if !priorIsOurs, let prior, prior.isFinishedLaunching {
            prior.activate(options: [])
        }
        return response
    }

    private func presentStartupWarning(_ warning: String) {
        let backupNote: String
        if let backup = state.startupBackupURL {
            backupNote = "\n\n原文件备份：\(backup.path)"
        } else {
            backupNote = ""
        }
        _ = runModalAlert { alert in
            alert.alertStyle = .warning
            alert.messageText = "RelayShelf 暂存数据需要处理"
            alert.informativeText = warning + backupNote
            alert.addButton(withTitle: "好")
        }
    }

    private func enqueueError(_ message: String) {
        queuedErrors.append(message)
        if !isShowingError {
            showNextQueuedError()
        }
    }

    private func showNextQueuedError() {
        guard !queuedErrors.isEmpty else {
            isShowingError = false
            return
        }
        isShowingError = true
        let next = queuedErrors.removeFirst()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            _ = self.runModalAlert { alert in
                alert.alertStyle = .warning
                alert.messageText = "RelayShelf 无法完成本地操作"
                alert.informativeText = next
                alert.addButton(withTitle: "好")
            }
            self.isShowingError = false
            if !self.queuedErrors.isEmpty {
                self.showNextQueuedError()
            }
        }
    }
}

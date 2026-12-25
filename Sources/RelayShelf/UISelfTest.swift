import AppKit
import RelayShelfCore

/// In-app UI diagnostics used while developing RelayShelf. It runs inside the
/// real .app bundle, drives the actual AppKit panel/view controllers, renders
/// snapshots from those live views, and uses a temporary store so it never
/// touches the user's shelf or the real clipboard.
final class UISelfTestDelegate: NSObject, NSApplicationDelegate {
    struct CheckRecord: Codable {
        let name: String
        let passed: Bool
        let detail: String
    }

    struct DisplayRecord: Codable {
        let id: UInt32
        let name: String
        let frame: String
        let visibleFrame: String
        let scale: Double
        let triggerEdgeCount: Int
    }

    struct Report: Codable {
        let startedAt: String
        let finishedAt: String
        let passed: Bool
        let bundleIdentifier: String
        let checks: [CheckRecord]
        let snapshots: [String]
        let displays: [DisplayRecord]
    }

    private let outputDirectory: URL
    private var checks: [CheckRecord] = []
    private var snapshotNames: [String] = []
    private var displayRecords: [DisplayRecord] = []
    private var startedAt = Date()
    private var priorApplication: NSRunningApplication?

    init(outputDirectory: URL) {
        self.outputDirectory = outputDirectory
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        priorApplication = NSWorkspace.shared.frontmostApplication
        DispatchQueue.main.async { [weak self] in
            self?.run()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Harness

    private func check(_ name: String, _ condition: @autoclosure () -> Bool, detail: String = "") {
        let passed = condition()
        checks.append(CheckRecord(name: name, passed: passed, detail: detail))
        print("[\(passed ? "PASS" : "FAIL")] \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }

    private func pump(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
        }
    }

    private func safeName(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let result = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return result.isEmpty ? "display" : result
    }

    private func snapshot(_ rootView: ShelfPanelView, named name: String) -> Bool {
        do {
            rootView.layoutSubtreeIfNeeded()
            let bounds = rootView.bounds
            guard !bounds.isEmpty,
                  let representation = rootView.bitmapImageRepForCachingDisplay(in: bounds) else {
                check("snapshot \(name)", false, detail: "view has no drawable bounds")
                return false
            }
            rootView.cacheDisplay(in: bounds, to: representation)
            guard let png = representation.representation(using: .png, properties: [:]) else {
                check("snapshot \(name)", false, detail: "PNG encoding failed")
                return false
            }
            let directory = outputDirectory.appendingPathComponent("screenshots", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let filename = "\(name).png"
            try png.write(to: directory.appendingPathComponent(filename))
            if !snapshotNames.contains(filename) { snapshotNames.append(filename) }
            check("snapshot \(name)", true, detail: "\(Int(bounds.width))x\(Int(bounds.height)) points")
            return true
        } catch {
            check("snapshot \(name)", false, detail: "\(error.localizedDescription)")
            return false
        }
    }

    private func makeMouseEvent(
        type: NSEvent.EventType,
        windowNumber: Int,
        modifiers: NSEvent.ModifierFlags = [],
        clickCount: Int = 1
    ) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: clickCount,
            pressure: 1
        )
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        windowNumber: Int
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )
    }

    private func itemView(
        withID id: UUID,
        in rootView: ShelfPanelView
    ) -> ShelfItemView? {
        rootView.canvasView.subviews.compactMap { $0 as? ShelfItemView }.first { $0.itemID == id }
    }

    private func allDisplayIDs(in coordinator: ScreenCoordinator) -> [DisplayID] {
        coordinator.layout.displays.map(\.id).sorted()
    }

    private func rootsWithIDs(
        in coordinator: ScreenCoordinator
    ) -> [(id: DisplayID, root: ShelfPanelView)] {
        allDisplayIDs(in: coordinator).compactMap { id in
            guard let controller = coordinator.controllerForDiagnostics(id), controller.panel.isVisible else {
                return nil
            }
            return (id, controller.rootView)
        }
    }

    // MARK: - Run

    private func run() {
        do {
            try runTests()
        } catch {
            check("self-test completed without aborting", false, detail: "\(error.localizedDescription)")
        }
        writeReport()
        finish()
    }

    private func runTests() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let runRoot = outputDirectory.appendingPathComponent("TestRun-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let fixtureDirectory = runRoot.appendingPathComponent("Fixtures", isDirectory: true)
        let storeDirectory = runRoot.appendingPathComponent("Store", isDirectory: true)
        try fileManager.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)

        let reportFile = fixtureDirectory.appendingPathComponent("report.txt")
        let reportBytes = Data("RelayShelf 的原始文件内容。\n本文件必须始终保持不变。\n".utf8)
        try reportBytes.write(to: reportFile)
        let folder = fixtureDirectory.appendingPathComponent("项目资料", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("child file".utf8).write(to: folder.appendingPathComponent("notes.md"))
        let keepFile = fixtureDirectory.appendingPathComponent("keep-untouched.txt")
        let keepBytes = Data("remove the card, keep this file byte-for-byte\n".utf8)
        try keepBytes.write(to: keepFile)
        let movingFile = fixtureDirectory.appendingPathComponent("moving-away.txt")
        try Data("this file will be moved by the test\n".utf8).write(to: movingFile)
        let unreadableFile = fixtureDirectory.appendingPathComponent("unreadable.txt")
        try Data("permission test".utf8).write(to: unreadableFile)
        guard let png = UISelfTestDelegate.makeTestImagePNG() else {
            throw SelfTestError.message("Unable to render PNG test fixture")
        }
        try png.write(to: fixtureDirectory.appendingPathComponent("relay-preview.png"))
        let textValue = "RelayShelf 多屏暂存测试\n第二行必须原样保留。"
        let linkValue = "https://example.com/relayshelf?from=selftest"

        let persistence = ShelfPersistence(directoryURL: storeDirectory)
        let state = ShelfState(persistence: persistence)
        check("fresh temp store starts empty", state.items.isEmpty, detail: "warning=\(state.startupWarning ?? "none")")

        let coordinator = ScreenCoordinator(state: state)
        let layout = coordinator.layout
        displayRecords = layout.displays.map { display in
            let zones = layout.triggerZones().filter { $0.displayID == display.id }
            return DisplayRecord(
                id: display.id,
                name: display.name,
                frame: "\(display.frame)",
                visibleFrame: "\(display.visibleFrame)",
                scale: Double(display.scale),
                triggerEdgeCount: zones.count
            )
        }
        check("live NSScreen topology has at least one display", !layout.displays.isEmpty,
              detail: layout.displays.map { "\($0.name) \($0.frame) scale \($0.scale)" }.joined(separator: " | "))
        for display in layout.displays {
            let zones = layout.triggerZones().filter { $0.displayID == display.id }
            check("display \(display.name) has an available outer-edge trigger", !zones.isEmpty,
                  detail: "zones=\(zones.count) edges=\(Set(zones.map(\.edge.rawValue)).sorted())")
        }

        coordinator.showOnAllDisplays()
        pump(0.45)

        let visibleRoots = rootsWithIDs(in: coordinator)
        check("one real panel window exists per live display",
              visibleRoots.count == layout.displays.count,
              detail: "panels=\(visibleRoots.count), displays=\(layout.displays.count)")
        check("all panels share the exact same ShelfState object",
              visibleRoots.allSatisfy { $0.root.state === state },
              detail: "state references=\(Set(visibleRoots.map { ObjectIdentifier($0.root.state) }).count)")

        var panelGeometry: [String] = []
        for display in layout.displays {
            guard let controller = coordinator.controllerForDiagnostics(display.id) else {
                check("controller exists for \(display.name)", false)
                continue
            }
            let panelFrame = controller.panel.frame
            let inside = panelFrame.minX >= display.visibleFrame.minX - 0.5
                && panelFrame.maxX <= display.visibleFrame.maxX + 0.5
                && panelFrame.minY >= display.visibleFrame.minY - 0.5
                && panelFrame.maxY <= display.visibleFrame.maxY + 0.5
            check("panel stays inside visibleFrame on \(display.name)", inside, detail: "panel=\(panelFrame)")
            if layout.availableEdges(for: display.id).contains(.top) {
                let topGap = display.visibleFrame.maxY - panelFrame.maxY
                check("first summon opens at the top edge on \(display.name)",
                      abs(topGap - 10) <= 1,
                      detail: "topGap=\(topGap), frame=\(panelFrame)")
            }
            check("title drag handle exists on \(display.name)",
                  controller.rootView.subviews.contains { $0 is WindowDragView })
            check("title drag handle receives the hit above the title labels on \(display.name)",
                  controller.rootView.titleDragHandleReceivesHitForDiagnostics())
            let onCorrectScreen: Bool = {
                guard let screen = controller.panel.screen else { return false }
                return abs(screen.frame.minX - display.frame.minX) < 1
                    && abs(screen.frame.minY - display.frame.minY) < 1
                    && abs(screen.frame.width - display.frame.width) < 1
                    && abs(screen.frame.height - display.frame.height) < 1
            }()
            check("panel window is on \(display.name)", onCorrectScreen,
                  detail: "window.screen=\(controller.panel.screen?.localizedName ?? "nil")")
            panelGeometry.append("\(display.name): \(panelFrame)")
            _ = snapshot(controller.rootView, named: "01-empty-display-\(display.id)-\(safeName(display.name))")
        }

        let orderedIDs = layout.displays.map(\.id).sorted()
        guard let primaryID = coordinator.mainDisplayID ?? orderedIDs.first,
              let primaryRoot = coordinator.controllerForDiagnostics(primaryID)?.rootView,
              let windowNumber = primaryRoot.window?.windowNumber else {
            throw SelfTestError.message("No primary panel is available")
        }

        // Five content kinds, all through the same ingest path used by a drop.
        let added = state.ingest([
            .fileReference(reportFile),
            .fileReference(folder),
            .imagePNG(png, suggestedTitle: "截图 · UI 自测"),
            .link(linkValue),
            .text(textValue)
        ])
        pump(0.3)
        check("drop/import pipeline adds file, folder, image, URL and text", added == 5,
              detail: "added=\(added), total=\(state.items.count)")
        check("the model preserves all five kinds",
              state.items.map(\.kind) == [.file, .folder, .image, .url, .text])
        let initialIDs = state.orderedIDs
        for (id, root) in rootsWithIDs(in: coordinator) {
            check("live panel \(id) shows the shared items after import",
                  root.displayedItemIDsForDiagnostics == initialIDs,
                  detail: "shown=\(root.displayedItemIDsForDiagnostics.count), model=\(initialIDs.count)")
            check("header count reflects items and selection on display \(id)",
                  root.countTextForDiagnostics == "5 项 · 已选 5",
                  detail: root.countTextForDiagnostics)
            _ = snapshot(root, named: "02-items-display-\(id)-\(safeName(layout.display(id: id)?.name ?? "display"))")
        }

        let fileID = state.items[0].id
        let folderID = state.items[1].id
        let imageID = state.items[2].id
        let urlID = state.items[3].id
        let textID = state.items[4].id

        // Real view handlers, driven with synthetic NSEvents (no system input).
        state.selectOnly(fileID)
        if let secondView = itemView(withID: folderID, in: primaryRoot),
           let down = makeMouseEvent(type: .leftMouseDown, windowNumber: windowNumber),
           let up = makeMouseEvent(type: .leftMouseUp, windowNumber: windowNumber) {
            _ = secondView.onMouseDown?(secondView, down)
            secondView.onMouseUp?(secondView, up)
            check("plain click selects only the clicked card",
                  state.selection.selectedIDs == [folderID])
        } else {
            check("plain click test can create events", false)
        }
        if let fourthView = itemView(withID: urlID, in: primaryRoot),
           let down = makeMouseEvent(type: .leftMouseDown, windowNumber: windowNumber, modifiers: .shift),
           let up = makeMouseEvent(type: .leftMouseUp, windowNumber: windowNumber, modifiers: .shift) {
            _ = fourthView.onMouseDown?(fourthView, down)
            fourthView.onMouseUp?(fourthView, up)
            check("shift-click extends the selection range",
                  state.selection.selectedIDs == Set([folderID, imageID, urlID]),
                  detail: "selected=\(state.selection.selectedIDs.count)")
        } else {
            check("shift-click test can create events", false)
        }
        if let thirdView = itemView(withID: imageID, in: primaryRoot),
           let down = makeMouseEvent(type: .leftMouseDown, windowNumber: windowNumber, modifiers: .command),
           let up = makeMouseEvent(type: .leftMouseUp, windowNumber: windowNumber, modifiers: .command) {
            _ = thirdView.onMouseDown?(thirdView, down)
            thirdView.onMouseUp?(thirdView, up)
            check("command-click toggles one member of the selection",
                  state.selection.selectedIDs == Set([folderID, urlID]))
        } else {
            check("command-click test can create events", false)
        }
        if let secondView = itemView(withID: folderID, in: primaryRoot),
           let down = makeMouseEvent(type: .leftMouseDown, windowNumber: windowNumber),
           let up = makeMouseEvent(type: .leftMouseUp, windowNumber: windowNumber) {
            _ = secondView.onMouseDown?(secondView, down)
            check("pressing a selected card preserves multi-selection for a drag",
                  state.selection.selectedIDs == Set([folderID, urlID]))
            secondView.onMouseUp?(secondView, up)
            check("releasing without dragging collapses to the clicked card",
                  state.selection.selectedIDs == [folderID])
        }

        // Keyboard commands via the same handler the key window uses.
        if let cmdA = makeKeyEvent(keyCode: 0, characters: "a", modifiers: .command, windowNumber: windowNumber) {
            _ = primaryRoot.handleShelfKey(cmdA)
            check("Cmd+A selects all cards", state.selection.selectedIDs == Set(initialIDs))
        } else {
            check("Cmd+A event can be created", false)
        }
        if let right = makeKeyEvent(keyCode: 124, windowNumber: windowNumber) {
            _ = primaryRoot.handleShelfKey(right)
            check("Right Arrow moves single selection", state.selection.selectedIDs == [folderID])
        }
        if let shiftRight = makeKeyEvent(keyCode: 124, modifiers: .shift, windowNumber: windowNumber) {
            _ = primaryRoot.handleShelfKey(shiftRight)
            check("Shift+Right extends keyboard selection", state.selection.selectedIDs == Set([folderID, imageID]))
        }
        if let optionRight = makeKeyEvent(keyCode: 124, modifiers: .option, windowNumber: windowNumber) {
            _ = primaryRoot.handleShelfKey(optionRight)
            check("Option+Right moves the selected block one position",
                  state.orderedIDs == [fileID, urlID, folderID, imageID, textID],
                  detail: "order=\(state.orderedIDs)")
        }
        if let optionLeft = makeKeyEvent(keyCode: 123, modifiers: .option, windowNumber: windowNumber) {
            _ = primaryRoot.handleShelfKey(optionLeft)
            check("Option+Left moves it back", state.orderedIDs == initialIDs)
        }

        state.selectOnly(urlID)
        primaryRoot.canvasView.scrollSelectionToVisible()
        pump(0.2)
        _ = snapshot(primaryRoot, named: "03-link-selected")

        let originalAppearance = primaryRoot.appearance
        primaryRoot.appearance = NSAppearance(named: .darkAqua)
        pump(0.15)
        _ = snapshot(primaryRoot, named: "04-link-selected-dark")
        primaryRoot.appearance = originalAppearance
        pump(0.1)

        // Removing a card must leave the referenced original byte-for-byte.
        let extra = state.ingest([.fileReference(keepFile)])
        check("extra reference file added", extra == 1)
        guard let keepItem = state.items.first(where: { $0.referencePath == keepFile.path }) else {
            throw SelfTestError.message("Keep fixture item missing")
        }
        state.selectOnly(keepItem.id)
        pump(0.15)
        let beforeRemoval = try Data(contentsOf: keepFile)
        if let deleteEvent = makeKeyEvent(keyCode: 51, windowNumber: windowNumber) {
            _ = primaryRoot.handleShelfKey(deleteEvent)
        }
        let afterRemoval = try Data(contentsOf: keepFile)
        check("Delete removes the selected card", !state.orderedIDs.contains(keepItem.id))
        check("removing a file card leaves original bytes untouched",
              beforeRemoval == afterRemoval && afterRemoval == keepBytes,
              detail: "sha-equal=\(beforeRemoval == afterRemoval), bytes=\(afterRemoval.count)")

        // A file reference moved away by another process remains in the shelf
        // with an understandable missing status.
        _ = state.ingest([.fileReference(movingFile)])
        guard let movingItem = state.items.first(where: { $0.referencePath == movingFile.path }) else {
            throw SelfTestError.message("Moving fixture item missing")
        }
        try fileManager.removeItem(at: movingFile)
        state.refreshAvailability()
        state.selectOnly(movingItem.id)
        primaryRoot.canvasView.scrollSelectionToVisible()
        pump(0.2)
        check("externally moved file is shown as missing",
              state.availability(for: movingItem.id) == .missing)
        _ = snapshot(primaryRoot, named: "05-missing-file")

        // An unreadable reference is differentiated from a missing one.
        _ = state.ingest([.fileReference(unreadableFile)])
        guard let unreadableItem = state.items.first(where: { $0.referencePath == unreadableFile.path }) else {
            throw SelfTestError.message("Unreadable fixture item missing")
        }
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableFile.path)
        state.refreshAvailability()
        check("unreadable reference has distinct permission status",
              state.availability(for: unreadableItem.id) == .unreadable)
        state.selectOnly(unreadableItem.id)
        primaryRoot.canvasView.scrollSelectionToVisible()
        pump(0.2)
        _ = snapshot(primaryRoot, named: "06-unreadable-file")
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadableFile.path)
        state.refreshAvailability()
        check("restoring permissions makes the reference available again",
              state.availability(for: unreadableItem.id) == .available)

        // Pasteboard writer/reader roundtrips use a private named pasteboard.
        // The real NSPasteboard.general is intentionally not touched here.
        let pasteboardName = NSPasteboard.Name("com.relayshelf.selftest.\(UUID().uuidString)")
        let testPasteboard = NSPasteboard(name: pasteboardName)
        let currentItems = state.items
        guard let fileItem = currentItems.first(where: { $0.id == fileID }),
              let folderItem = currentItems.first(where: { $0.id == folderID }),
              let imageItem = currentItems.first(where: { $0.id == imageID }),
              let urlItem = currentItems.first(where: { $0.id == urlID }),
              let textItem = currentItems.first(where: { $0.id == textID }) else {
            throw SelfTestError.message("Main fixture items missing")
        }

        testPasteboard.clearContents()
        let fileRepresentations = ShelfPasteboardWriter.pasteboardItems(for: [fileItem], assetsDirectory: state.assetsDirectory)
        if let item = fileRepresentations.first {
            check("file drag representation includes file URL and path text",
                  item.types.contains(.fileURL) && item.types.contains(.string))
            check("file URL refers to the original path, not a copied asset",
                  item.string(forType: .fileURL) == reportFile.absoluteString,
                  detail: item.string(forType: .fileURL) ?? "nil")
            testPasteboard.clearContents()
            _ = testPasteboard.writeObjects(fileRepresentations)
            if case .fileReference(let url)? = IncomingPasteboardReader.read(testPasteboard).first {
                check("file pasteboard roundtrip resolves the same reference", url.path == reportFile.path)
            } else {
                check("file pasteboard roundtrip resolves the same reference", false)
            }
        } else {
            check("file drag representation exists", false)
        }

        let folderRepresentations = ShelfPasteboardWriter.pasteboardItems(for: [folderItem], assetsDirectory: state.assetsDirectory)
        if let item = folderRepresentations.first, let fileURL = item.string(forType: .fileURL) {
            check("folder drag representation points at the folder", fileURL.contains("项目资料") || fileURL.contains("%E9%A1%B9%E7%9B%AE%E8%B5%84%E6%96%99"),
                  detail: fileURL)
        } else {
            check("folder drag representation exists", false)
        }

        let imageRepresentations = ShelfPasteboardWriter.pasteboardItems(for: [imageItem], assetsDirectory: state.assetsDirectory)
        if let item = imageRepresentations.first {
            check("image drag representation offers file URL plus PNG and TIFF",
                  item.types.contains(.fileURL) && item.types.contains(.png) && item.types.contains(.tiff))
            if let writtenPNG = item.data(forType: .png) {
                check("managed image drag data decodes as a PNG-like image",
                      NSImage(data: writtenPNG) != nil,
                      detail: "bytes=\(writtenPNG.count)")
            }
        } else {
            check("image drag representation exists", false)
        }

        let linkRepresentations = ShelfPasteboardWriter.pasteboardItems(for: [urlItem], assetsDirectory: state.assetsDirectory)
        if let item = linkRepresentations.first {
            check("link drag offers public.url and plain text",
                  item.string(forType: .URL) == linkValue && item.string(forType: .string) == linkValue)
            testPasteboard.clearContents()
            _ = testPasteboard.writeObjects(linkRepresentations)
            if case .link(let value)? = IncomingPasteboardReader.read(testPasteboard).first {
                check("link pasteboard roundtrip survives", value == linkValue)
            } else {
                check("link pasteboard roundtrip survives", false)
            }
        } else {
            check("link drag representation exists", false)
        }

        let textRepresentations = ShelfPasteboardWriter.pasteboardItems(for: [textItem], assetsDirectory: state.assetsDirectory)
        if let item = textRepresentations.first, let value = item.string(forType: .string) {
            check("text drag representation preserves the exact payload including newlines",
                  value == textValue,
                  detail: "characters=\(value.count)")
        } else {
            check("text drag representation exists", false)
        }
        testPasteboard.clearContents()
        if let textRepresentation = textRepresentations.first {
            _ = testPasteboard.writeObjects([textRepresentation])
            if case .text(let value)? = IncomingPasteboardReader.read(testPasteboard).first {
                check("text pasteboard roundtrip preserves whitespace", value == textValue)
            } else {
                check("text pasteboard roundtrip preserves whitespace", false)
            }
        }

        // Multi-item drag payload and internal reorder identifier.
        let dragItems = ShelfPasteboardWriter.pasteboardItemsForDrag(
            from: [fileItem, textItem],
            internalIDs: [fileID, textID],
            assetsDirectory: state.assetsDirectory
        )
        testPasteboard.clearContents()
        _ = testPasteboard.writeObjects(dragItems)
        check("multi-selection drag writes two pasteboard items", dragItems.count == 2)
        check("multi-selection drag has two destination items", testPasteboard.pasteboardItems?.count == 2)
        check("internal reorder identifiers roundtrip intact",
              ShelfPasteboardWriter.internalIDs(from: testPasteboard) == [fileID, textID])

        testPasteboard.clearContents()
        let twoFileRepresentations = ShelfPasteboardWriter.pasteboardItems(
            for: [fileItem, folderItem],
            assetsDirectory: state.assetsDirectory
        )
        _ = testPasteboard.writeObjects(twoFileRepresentations)
        let twoFilePaths = IncomingPasteboardReader.read(testPasteboard).compactMap { content -> String? in
            guard case .fileReference(let url) = content else { return nil }
            return url.standardizedFileURL.path
        }
        check("multi-file pasteboard yields one reference per file in order",
              twoFilePaths == [reportFile.standardizedFileURL.path, folder.standardizedFileURL.path],
              detail: "paths=\(twoFilePaths)")

        // Explicit clipboard reads: a link and an image, only when invoked.
        testPasteboard.clearContents()
        testPasteboard.setString("https://example.org/from-clipboard", forType: .string)
        if case .link(let value)? = IncomingPasteboardReader.read(testPasteboard).first {
            check("clipboard text that is exactly a URL becomes a link", value == "https://example.org/from-clipboard")
            check("clipboard link imports into shared state", state.ingest(IncomingPasteboardReader.read(testPasteboard)) == 1)
        } else {
            check("clipboard text that is exactly a URL becomes a link", false)
        }

        testPasteboard.clearContents()
        testPasteboard.setData(png, forType: .png)
        if case .imagePNG(let clipboardPNG, _)? = IncomingPasteboardReader.read(testPasteboard).first {
            check("clipboard PNG is read once as a managed image candidate", NSImage(data: clipboardPNG) != nil)
            check("clipboard image imports into shared state", state.ingest(IncomingPasteboardReader.read(testPasteboard)) == 1)
        } else {
            check("clipboard PNG is read once as a managed image candidate", false)
        }
        pump(0.3)
        for (id, root) in rootsWithIDs(in: coordinator) {
            check("live panel \(id) updates after clipboard import and status changes",
                  root.displayedItemIDsForDiagnostics == state.orderedIDs,
                  detail: "shown=\(root.displayedItemIDsForDiagnostics.count), model=\(state.orderedIDs.count)")
        }
        if let lastItem = state.items.last {
            state.selectOnly(lastItem.id)
            primaryRoot.canvasView.scrollSelectionToVisible()
            pump(0.2)
            _ = snapshot(primaryRoot, named: "07-clipboard-import-and-availability")
        }

        // Persistence: a brand-new persistence object sees the same document.
        let reloaded = ShelfPersistence(directoryURL: storeDirectory).load()
        check("fresh load after mutations reports no recovery warning", reloaded.warning == nil)
        let restoredContentMatches = reloaded.items.count == state.items.count
            && zip(reloaded.items, state.items).allSatisfy { lhs, rhs in
                lhs.id == rhs.id
                    && lhs.kind == rhs.kind
                    && lhs.title == rhs.title
                    && lhs.referencePath == rhs.referencePath
                    && lhs.storedAssetName == rhs.storedAssetName
                    && lhs.urlString == rhs.urlString
                    && lhs.text == rhs.text
                    && lhs.byteSize == rhs.byteSize
                    && abs(lhs.createdAt.timeIntervalSince(rhs.createdAt)) < 0.002
            }
        check("all cards and kinds restore from shelf.json", restoredContentMatches,
              detail: "restored=\(reloaded.items.count)")
        if let persistedImage = reloaded.items.first(where: { $0.kind == .image }),
           let assetURL = persistedImage.resolvedURL(assetsDirectory: persistence.assetsDirectoryURL) {
            check("managed image copy exists under Assets/ after reload",
                  FileManager.default.fileExists(atPath: assetURL.path), detail: assetURL.lastPathComponent)
        } else {
            check("managed image copy exists under Assets/ after reload", false)
        }
        check("referenced original still has exact bytes after persistence roundtrip",
              (try? Data(contentsOf: reportFile)) == reportBytes)

        // Permission/event integration without requiring Accessibility trust.
        let edgeController = EdgeGestureController(layout: layout, dwellDuration: 0.6)
        edgeController.setEnabled(true)
        check("mouse-only global/local edge monitors install", edgeController.hasEventMonitors)
        edgeController.setEnabled(false)
        check("disabling edge gestures removes the monitors", !edgeController.hasEventMonitors)

        let hotkeyManager = HotkeyManager()
        var registeredChoice: ShortcutChoice?
        for choice in [ShortcutChoice.controlOptionR, .optionCommandR, .shiftCommandR, .optionCommandSpace] {
            if hotkeyManager.setShortcut(choice) {
                registeredChoice = choice
                break
            }
        }
        check("at least one configurable global hotkey registers with Carbon",
              registeredChoice != nil, detail: registeredChoice?.displayName ?? "all tested choices occupied")
        if registeredChoice != nil, let pointerID = coordinator.pointerDisplayID() {
            coordinator.hideAll()
            pump(0.45)
            let pointerController = coordinator.controllerForDiagnostics(pointerID)
            hotkeyManager.onPressed = { [weak coordinator] in
                coordinator?.toggleFromPointer()
            }
            let firstEventStatus = hotkeyManager.postHotKeyEventForTesting()
            pump(0.45)
            check("Carbon hotkey event handler + target action shows the pointer-display panel",
                  firstEventStatus == noErr && pointerController?.panel.isVisible == true,
                  detail: "status=\(firstEventStatus), visible=\(pointerController?.panel.isVisible ?? false)")
            let secondEventStatus = hotkeyManager.postHotKeyEventForTesting()
            pump(0.5)
            check("a second Carbon hotkey event hides that panel",
                  secondEventStatus == noErr && pointerController?.panel.isVisible == false,
                  detail: "status=\(secondEventStatus), visible=\(pointerController?.panel.isVisible ?? false)")
            hotkeyManager.onPressed = nil
        } else {
            check("Carbon hotkey event handler test can run", false)
        }
        hotkeyManager.setShortcut(.disabled)

        // Focus, pin, collapse, and auto-hide lifecycle.
        if let primaryController = coordinator.controllerForDiagnostics(primaryID) {
            // First prove that ordinary show/hide does not pull focus away from
            // another app. Deactivate this test app, then reopen both panels.
            coordinator.hideAll()
            pump(0.45)
            NSApp.deactivate()
            pump(0.2)
            let wasInactiveBeforeShow = !NSApp.isActive
            coordinator.showOnAllDisplays()
            pump(0.45)
            check("normal show/hide does not activate RelayShelf",
                  wasInactiveBeforeShow && !NSApp.isActive
                      && coordinator.visiblePanelCount == layout.displays.count,
                  detail: "inactiveBefore=\(wasInactiveBeforeShow), activeAfter=\(NSApp.isActive), visible=\(coordinator.visiblePanelCount)")
            check("normally shown panels do not request key focus",
                  !primaryController.rootView.needsPanelToBecomeKey
                      && !primaryController.panel.isKeyWindow,
                  detail: "needsKey=\(primaryController.rootView.needsPanelToBecomeKey), key=\(primaryController.panel.isKeyWindow)")

            primaryController.enterKeyboardMode()
            pump(0.2)
            check("keyboard mode makes the panel key only when explicitly requested",
                  primaryController.keyboardMode && primaryController.panel.isKeyWindow
                      && (primaryController.panel.firstResponder === primaryController.rootView)
                      && primaryController.rootView.needsPanelToBecomeKey,
                  detail: "mode=\(primaryController.keyboardMode), key=\(primaryController.panel.isKeyWindow), active=\(NSApp.isActive), firstResponder=\(String(describing: primaryController.panel.firstResponder))")
            primaryController.toggleKeyboardMode()
            pump(0.2)
            check("leaving keyboard mode clears key state",
                  !primaryController.keyboardMode && !primaryController.panel.isKeyWindow
                      && !primaryController.rootView.needsPanelToBecomeKey)

            primaryController.togglePin()
            check("pin toggles on", primaryController.isPinned)
            primaryController.externalDragOutEnded()
            pump(0.45)
            check("pinned panel stays visible after a drag-out finishes",
                  primaryController.panel.isVisible)
            primaryController.togglePin()
            check("pin toggles off", !primaryController.isPinned)
            primaryController.externalDragOutEnded()
            pump(0.55)
            check("unpinned panel auto-hides after drag-out finishes",
                  !primaryController.panel.isVisible)
        }

        coordinator.showOnAllDisplays()
        pump(0.4)
        check("show-all restores the panel on every live display",
              coordinator.visiblePanelCount == layout.displays.count,
              detail: "visible=\(coordinator.visiblePanelCount)")

        if let primaryController = coordinator.controllerForDiagnostics(primaryID),
           let primaryDisplay = layout.display(id: primaryID) {
            let visible = primaryDisplay.visibleFrame
            let moved = CGRect(
                x: visible.minX + 64,
                y: max(visible.minY + 12, visible.maxY - ShelfMetrics.size.height - 160),
                width: ShelfMetrics.size.width,
                height: ShelfMetrics.size.height
            )
            primaryController.panel.setFrame(moved, display: true)
            primaryController.windowDidMove(
                Notification(name: NSWindow.didMoveNotification, object: primaryController.panel)
            )
            pump(0.1)
            check("dragged window position is remembered",
                  primaryController.rememberedFrame.map { framesClose($0, moved) } == true,
                  detail: "frame=\(primaryController.panel.frame)")

            coordinator.hideAll()
            pump(0.45)
            coordinator.showOnAllDisplays()
            pump(0.45)
            check("next normal summon restores the remembered position",
                  framesClose(primaryController.panel.frame, moved),
                  detail: "frame=\(primaryController.panel.frame), remembered=\(String(describing: primaryController.rememberedFrame))")

            coordinator.hideAll()
            pump(0.45)
            if let bottomZone = layout.triggerZones().first(where: {
                $0.displayID == primaryID && $0.edge == .bottom
            }) {
                primaryController.show(
                    in: primaryDisplay,
                    layout: layout,
                    preferredEdge: bottomZone.edge,
                    alignedAt: CGPoint(x: bottomZone.rect.midX, y: bottomZone.rect.midY),
                    preferRememberedPosition: false
                )
                pump(0.4)
                check("an edge summon re-anchors to the gesture edge instead of the remembered position",
                      abs(primaryController.panel.frame.minY - primaryDisplay.visibleFrame.minY - 10) <= 1,
                      detail: "frame=\(primaryController.panel.frame), edge=\(bottomZone.edge)")
            } else {
                check("a lower outer gesture region is available on the primary display", false)
            }
        }

        coordinator.hideAll()
        pump(0.45)
        check("hide-all collapses every display panel", coordinator.visiblePanelCount == 0)
        check("hiding all panels keeps all model items", state.items.count == initialIDs.count + 4,
              detail: "items=\(state.items.count), expected=\(initialIDs.count + 4)")

        print("Panel geometry: \(panelGeometry.joined(separator: " | "))")
    }

    // MARK: - Report and finish

    private func writeReport() {
        let finishedAt = Date()
        let formatter = ISO8601DateFormatter()
        let passed = !checks.isEmpty && checks.allSatisfy(\.passed)
        let report = Report(
            startedAt: formatter.string(from: startedAt),
            finishedAt: formatter.string(from: finishedAt),
            passed: passed,
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "unknown",
            checks: checks,
            snapshots: snapshotNames,
            displays: displayRecords
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try data.write(to: outputDirectory.appendingPathComponent("ui-self-test-report.json"), options: .atomic)
            let passedCount = checks.filter(\.passed).count
            var lines: [String] = [
                "RelayShelf UI self-test",
                "passed: \(passed ? "YES" : "NO")",
                "checks: \(passedCount)/\(checks.count)",
                "bundle: \(report.bundleIdentifier)",
                "snapshots: \(snapshotNames.count)",
                "displays: \(displayRecords.count)",
                ""
            ]
            for (index, check) in checks.enumerated() {
                lines.append("[\(check.passed ? "PASS" : "FAIL")] \(index + 1). \(check.name)\(check.detail.isEmpty ? "" : " — \(check.detail)")")
            }
            try lines.joined(separator: "\n").write(
                to: outputDirectory.appendingPathComponent("ui-self-test-report.txt"),
                atomically: true,
                encoding: .utf8
            )
        } catch {
            print("Failed to write self-test report: \(error)")
        }
    }

    private func framesClose(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 1.5) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    private func finish() {
        if let priorApplication, priorApplication.isFinishedLaunching {
            priorApplication.activate(options: [])
        }
        NSApp.terminate(nil)
    }

    private enum SelfTestError: LocalizedError {
        case message(String)

        var errorDescription: String? {
            switch self {
            case .message(let value): return value
            }
        }
    }

    private static func makeTestImagePNG(width: Int = 640, height: Int = 400) -> Data? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let bounds = NSRect(x: 0, y: 0, width: width, height: height)
        NSGradient(colors: [
            NSColor(srgbRed: 0.05, green: 0.21, blue: 0.36, alpha: 1),
            NSColor(srgbRed: 0.05, green: 0.52, blue: 0.58, alpha: 1)
        ])?.draw(in: bounds, angle: -45)

        let glass = NSBezierPath(
            roundedRect: NSRect(x: 36, y: 86, width: width - 72, height: height - 122),
            xRadius: 28,
            yRadius: 28
        )
        NSColor.white.withAlphaComponent(0.12).setFill()
        glass.fill()
        NSColor.white.withAlphaComponent(0.25).setStroke()
        glass.lineWidth = 2
        glass.stroke()

        let title = NSAttributedString(
            string: "RelayShelf",
            attributes: [
                .font: NSFont.systemFont(ofSize: 58, weight: .bold),
                .foregroundColor: NSColor.white
            ]
        )
        title.draw(at: NSPoint(x: 66, y: CGFloat(height) - 160))
        let subtitle = NSAttributedString(
            string: "temporary shelf · clipboard image test",
            attributes: [
                .font: NSFont.systemFont(ofSize: 21, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.82)
            ]
        )
        subtitle.draw(at: NSPoint(x: 70, y: 112))

        let dot = NSBezierPath(ovalIn: NSRect(x: width - 104, y: height - 106, width: 44, height: 44))
        NSColor(srgbRed: 0.55, green: 1, blue: 0.86, alpha: 1).setFill()
        dot.fill()

        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}

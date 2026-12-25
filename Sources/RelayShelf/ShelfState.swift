import AppKit
import Foundation
import RelayShelfCore

enum IncomingContent {
    case fileReference(URL)
    case imagePNG(Data, suggestedTitle: String)
    case link(String)
    case text(String)
}

/// Shared in-memory shelf for every screen panel. All mutating operations first
/// save atomically and only then publish the new state, so a failed write does
/// not make the UI disagree with disk.
final class ShelfState {
    let persistence: ShelfPersistence
    private(set) var items: [ShelfItem]
    private(set) var selection = ShelfSelection()
    private(set) var availability: [UUID: ItemAvailability]
    private(set) var startupWarning: String?
    let startupBackupURL: URL?
    var onError: ((String) -> Void)?

    private var observers: [UUID: (ShelfState) -> Void] = [:]

    init(persistence: ShelfPersistence) {
        self.persistence = persistence
        let result = persistence.load()
        self.items = result.items
        self.startupWarning = result.warning
        self.startupBackupURL = result.backupURL
        self.availability = ShelfState.computeAvailability(
            items: result.items,
            assetsDirectory: persistence.assetsDirectoryURL
        )
    }

    var assetsDirectory: URL { persistence.assetsDirectoryURL }
    var orderedIDs: [UUID] { items.map(\.id) }
    var selectedItems: [ShelfItem] { items.filter { selection.selectedIDs.contains($0.id) } }

    func addObserver(_ observer: @escaping (ShelfState) -> Void) -> UUID {
        let token = UUID()
        observers[token] = observer
        return token
    }

    func removeObserver(_ token: UUID) {
        observers.removeValue(forKey: token)
    }

    func availability(for id: UUID) -> ItemAvailability {
        availability[id] ?? .available
    }

    func select(_ id: UUID, modifiers: SelectionModifiers) {
        var next = selection
        next.click(id, orderedIDs: orderedIDs, modifiers: modifiers)
        selection = next
        notifyObservers()
    }

    func selectOnly(_ id: UUID) {
        var next = selection
        next.click(id, orderedIDs: orderedIDs, modifiers: [])
        selection = next
        notifyObservers()
    }

    func selectAll() {
        selection.selectAll(in: orderedIDs)
        notifyObservers()
    }

    func clearSelection() {
        selection.clear()
        notifyObservers()
    }

    /// Moves keyboard focus by one card. Shift extends the range from the anchor.
    @discardableResult
    func moveKeyboardSelection(by delta: Int, extending: Bool) -> UUID? {
        guard !items.isEmpty else { return nil }
        let currentIndex: Int
        if let anchor = selection.anchorID, let index = orderedIDs.firstIndex(of: anchor) {
            currentIndex = index
        } else if let firstSelected = items.firstIndex(where: { selection.selectedIDs.contains($0.id) }) {
            currentIndex = firstSelected
        } else {
            currentIndex = delta >= 0 ? 0 : items.count - 1
        }
        let targetIndex = min(max(currentIndex + delta, 0), items.count - 1)
        let target = items[targetIndex].id
        var next = selection
        if extending {
            if next.anchorID == nil {
                next.click(target, orderedIDs: orderedIDs, modifiers: [])
            }
            next.click(target, orderedIDs: orderedIDs, modifiers: [.extend])
        } else {
            next.click(target, orderedIDs: orderedIDs, modifiers: [])
        }
        selection = next
        notifyObservers()
        return target
    }

    /// Reads the clipboard only when the caller explicitly asks (Paste command,
    /// menu item, or keyboard shortcut). Returns the number of cards added.
    @discardableResult
    func ingestPasteboard(_ pasteboard: NSPasteboard) -> Int {
        ingest(IncomingPasteboardReader.read(pasteboard))
    }

    @discardableResult
    func ingest(_ incoming: [IncomingContent]) -> Int {
        guard !incoming.isEmpty else { return 0 }
        var nextItems = items
        var addedIDs: [UUID] = []
        var createdAssets: [String] = []
        var changed = false

        for content in incoming {
            switch content {
            case .fileReference(let url):
                let item = ShelfItem.localFile(url: url)
                nextItems.append(item)
                addedIDs.append(item.id)
            case .imagePNG(let data, let suggestedTitle):
                do {
                    let assetName = try persistence.saveAsset(data: data, preferredExtension: "png")
                    createdAssets.append(assetName)
                    let item = ShelfItem.managedImage(
                        assetName: assetName,
                        title: suggestedTitle,
                        byteSize: Int64(data.count)
                    )
                    nextItems.append(item)
                    addedIDs.append(item.id)
                } catch {
                    changed = true
                    onError?("无法保存临时图片副本：\(error.localizedDescription)")
                }
            case .link(let value):
                if let item = ShelfItem.webURL(value) {
                    nextItems.append(item)
                    addedIDs.append(item.id)
                }
            case .text(let value):
                if let item = ShelfItem.plainText(value) {
                    nextItems.append(item)
                    addedIDs.append(item.id)
                }
            }
        }

        guard !addedIDs.isEmpty else {
            if changed {
                // Nothing was committed; remove any partial managed copies.
                for name in createdAssets { try? persistence.removeAsset(named: name) }
            }
            return 0
        }

        var nextSelection = selection
        nextSelection.clear()
        nextSelection.selectAll(in: addedIDs)

        let committed = commit(
            newItems: nextItems,
            newSelection: nextSelection,
            newAssets: createdAssets,
            assetsToDelete: []
        )
        return committed ? addedIDs.count : 0
    }

    @discardableResult
    func remove(ids: Set<UUID>) -> Int {
        guard !ids.isEmpty else { return 0 }
        let removed = items.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return 0 }
        let remaining = items.filter { !ids.contains($0.id) }
        var nextSelection = selection
        nextSelection.clear()
        nextSelection.reconcile(with: remaining.map(\.id))
        let assetsToDelete = removed.compactMap { item -> String? in
            guard item.storedAssetName != nil else { return nil }
            return item.storedAssetName
        }
        let committed = commit(
            newItems: remaining,
            newSelection: nextSelection,
            newAssets: [],
            assetsToDelete: assetsToDelete
        )
        return committed ? removed.count : 0
    }

    @discardableResult
    func removeSelected() -> Int {
        remove(ids: selection.selectedIDs)
    }

    @discardableResult
    func clearAll() -> Bool {
        guard !items.isEmpty else { return false }
        let assets = items.compactMap(\.storedAssetName)
        return commit(
            newItems: [],
            newSelection: ShelfSelection(),
            newAssets: [],
            assetsToDelete: assets
        )
    }

    @discardableResult
    func reorderSelection(before targetID: UUID?) -> Bool {
        reorder(ids: selection.selectedIDs, before: targetID)
    }

    @discardableResult
    func reorder(ids: Set<UUID>, before targetID: UUID?) -> Bool {
        let moved = ShelfOrder.reorder(items, movingIDs: ids, before: targetID)
        guard moved != items else { return false }
        return commit(newItems: moved, newSelection: selection, newAssets: [], assetsToDelete: [])
    }

    @discardableResult
    func moveSelection(by offset: Int) -> Bool {
        let moved = ShelfOrder.move(items, ids: selection.selectedIDs, by: offset)
        guard moved != items else { return false }
        return commit(newItems: moved, newSelection: selection, newAssets: [], assetsToDelete: [])
    }

    @discardableResult
    func bringSelectionToFront() -> Bool {
        let moved = ShelfOrder.bringToFront(items, ids: selection.selectedIDs)
        guard moved != items else { return false }
        return commit(newItems: moved, newSelection: selection, newAssets: [], assetsToDelete: [])
    }

    @discardableResult
    func sendSelectionToBack() -> Bool {
        let moved = ShelfOrder.sendToBack(items, ids: selection.selectedIDs)
        guard moved != items else { return false }
        return commit(newItems: moved, newSelection: selection, newAssets: [], assetsToDelete: [])
    }

    /// Re-check references on explicit lifecycle moments (panel opening, app
    /// activation) rather than polling the filesystem on a timer.
    func refreshAvailability() {
        let next = ShelfState.computeAvailability(items: items, assetsDirectory: assetsDirectory)
        if next != availability {
            availability = next
            notifyObservers()
        }
    }

    @discardableResult
    private func commit(
        newItems: [ShelfItem],
        newSelection: ShelfSelection,
        newAssets: [String],
        assetsToDelete: [String]
    ) -> Bool {
        var reconciledSelection = newSelection
        reconciledSelection.reconcile(with: newItems.map(\.id))
        do {
            try persistence.save(newItems)
        } catch {
            for name in newAssets { try? persistence.removeAsset(named: name) }
            onError?("无法保存暂存架：\(error.localizedDescription)")
            return false
        }

        items = newItems
        selection = reconciledSelection
        availability = ShelfState.computeAvailability(items: newItems, assetsDirectory: assetsDirectory)
        for name in assetsToDelete {
            do {
                try persistence.removeAsset(named: name)
            } catch {
                onError?("已移除卡片，但清理 RelayShelf 临时副本时失败：\(error.localizedDescription)")
            }
        }
        notifyObservers()
        return true
    }

    private func notifyObservers() {
        for observer in Array(observers.values) {
            observer(self)
        }
    }

    private static func computeAvailability(
        items: [ShelfItem],
        assetsDirectory: URL
    ) -> [UUID: ItemAvailability] {
        var result: [UUID: ItemAvailability] = [:]
        for item in items {
            result[item.id] = item.availability(assetsDirectory: assetsDirectory)
        }
        return result
    }
}

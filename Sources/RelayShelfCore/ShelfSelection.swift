import Foundation

public struct SelectionModifiers: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let toggle = SelectionModifiers(rawValue: 1 << 0)
    public static let extend = SelectionModifiers(rawValue: 1 << 1)
}

/// Stable, model-independent multi-selection behavior for a single ordered list.
public struct ShelfSelection: Equatable, Sendable {
    public private(set) var selectedIDs: Set<UUID>
    public private(set) var anchorID: UUID?

    public init(selectedIDs: Set<UUID> = [], anchorID: UUID? = nil) {
        self.selectedIDs = selectedIDs
        self.anchorID = anchorID
    }

    public mutating func click(
        _ id: UUID,
        orderedIDs: [UUID],
        modifiers: SelectionModifiers
    ) {
        guard orderedIDs.contains(id) else { return }

        if modifiers.contains(.extend) {
            guard let anchor = anchorID,
                  let anchorIndex = orderedIDs.firstIndex(of: anchor),
                  let targetIndex = orderedIDs.firstIndex(of: id) else {
                selectedIDs = [id]
                anchorID = id
                return
            }
            let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
            selectedIDs = Set(orderedIDs[range])
            return
        }

        if modifiers.contains(.toggle) {
            if selectedIDs.contains(id) {
                selectedIDs.remove(id)
            } else {
                selectedIDs.insert(id)
            }
            anchorID = id
            return
        }

        selectedIDs = [id]
        anchorID = id
    }

    public mutating func selectAll(in orderedIDs: [UUID]) {
        selectedIDs = Set(orderedIDs)
        anchorID = orderedIDs.first
    }

    public mutating func clear() {
        selectedIDs.removeAll()
        anchorID = nil
    }

    /// Keeps selection valid after items have been removed or restored.
    public mutating func reconcile(with orderedIDs: [UUID]) {
        let valid = Set(orderedIDs)
        selectedIDs.formIntersection(valid)
        if let anchorID, !valid.contains(anchorID) {
            self.anchorID = orderedIDs.first(where: { selectedIDs.contains($0) })
        }
        if selectedIDs.isEmpty {
            anchorID = nil
        }
    }

    public func orderedSelection(in orderedIDs: [UUID]) -> [UUID] {
        orderedIDs.filter { selectedIDs.contains($0) }
    }
}

public enum ShelfOrder {
    /// Removes the selected cards and reinserts them, in their original relative
    /// order, immediately before `targetID` (or at the end when nil).
    public static func reorder(
        _ items: [ShelfItem],
        movingIDs ids: Set<UUID>,
        before targetID: UUID?
    ) -> [ShelfItem] {
        guard !ids.isEmpty else { return items }
        if let targetID, ids.contains(targetID) { return items }
        let moving = items.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return items }
        let remaining = items.filter { !ids.contains($0.id) }
        if let targetID, let targetIndex = remaining.firstIndex(where: { $0.id == targetID }) {
            var result = remaining
            result.insert(contentsOf: moving, at: targetIndex)
            return result
        }
        return remaining + moving
    }

    public static func move(_ items: [ShelfItem], ids: Set<UUID>, by offset: Int) -> [ShelfItem] {
        guard offset != 0, !ids.isEmpty else { return items }
        let selectedIndices = items.indices.filter { ids.contains(items[$0].id) }
        guard let first = selectedIndices.first, let last = selectedIndices.last else { return items }

        if offset < 0 {
            guard first > 0 else { return items }
            let target = items[max(first + offset, 0)].id
            return reorder(items, movingIDs: ids, before: target)
        } else {
            guard last < items.count - 1 else { return items }
            let passedIndex = min(last + offset, items.count - 1)
            let insertionIndex = passedIndex + 1
            if insertionIndex < items.count {
                return reorder(items, movingIDs: ids, before: items[insertionIndex].id)
            }
            return reorder(items, movingIDs: ids, before: nil)
        }
    }

    public static func bringToFront(_ items: [ShelfItem], ids: Set<UUID>) -> [ShelfItem] {
        guard !ids.isEmpty else { return items }
        return items.filter { ids.contains($0.id) } + items.filter { !ids.contains($0.id) }
    }

    public static func sendToBack(_ items: [ShelfItem], ids: Set<UUID>) -> [ShelfItem] {
        guard !ids.isEmpty else { return items }
        return items.filter { !ids.contains($0.id) } + items.filter { ids.contains($0.id) }
    }
}

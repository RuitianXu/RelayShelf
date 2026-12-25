import Foundation
import Testing
@testable import RelayShelfCore

struct SelectionAndOrderTests {
    private let ids = (0..<5).map { _ in UUID() }
    private var items: [ShelfItem] {
        ids.enumerated().map { index, id in
            ShelfItem(id: id, kind: .text, title: "item \(index)", text: "\(index)")
        }
    }

    @Test
    func clickCommandClickAndShiftClickFollowMacListSemantics() {
        var selection = ShelfSelection()
        selection.click(ids[2], orderedIDs: ids, modifiers: [])
        #expect(selection.selectedIDs == [ids[2]])
        #expect(selection.anchorID == ids[2])

        selection.click(ids[0], orderedIDs: ids, modifiers: [.toggle])
        #expect(selection.selectedIDs == [ids[0], ids[2]])
        #expect(selection.anchorID == ids[0])

        // A plain click replaces the selection and moves the anchor.
        selection.click(ids[3], orderedIDs: ids, modifiers: [])
        #expect(selection.selectedIDs == [ids[3]])
        #expect(selection.anchorID == ids[3])

        // Shift-click extends from the existing anchor.
        selection.click(ids[1], orderedIDs: ids, modifiers: [.extend])
        #expect(selection.selectedIDs == Set(ids[1...3]))
        #expect(selection.anchorID == ids[3])

        // Command-click toggles membership and keeps the range logical.
        selection.click(ids[2], orderedIDs: ids, modifiers: [.toggle])
        #expect(selection.selectedIDs == [ids[1], ids[3]])
        #expect(selection.anchorID == ids[2])
        selection.selectAll(in: ids)
        #expect(selection.selectedIDs == Set(ids))
        selection.clear()
        #expect(selection.selectedIDs.isEmpty)
        #expect(selection.anchorID == nil)
    }

    @Test
    func selectionReconciliationDropsRemovedIDsAndPreservesOrder() {
        var selection = ShelfSelection(selectedIDs: [ids[1], ids[3]], anchorID: ids[1])
        selection.reconcile(with: [ids[0], ids[2], ids[3]])
        #expect(selection.selectedIDs == [ids[3]])
        #expect(selection.anchorID == ids[3])
        #expect(selection.orderedSelection(in: [ids[3], ids[2], ids[0]]) == [ids[3]])

        selection.reconcile(with: [ids[0], ids[1]])
        #expect(selection.selectedIDs.isEmpty)
        #expect(selection.anchorID == nil)
    }

    @Test
    func reorderPreservesRelativeOrderOfMultiSelection() {
        let original = items
        let moved = ShelfOrder.reorder(original, movingIDs: [ids[1], ids[4]], before: ids[2])
        #expect(moved.map(\.id) == [ids[0], ids[1], ids[4], ids[2], ids[3]])

        let appended = ShelfOrder.reorder(original, movingIDs: [ids[1], ids[4]], before: nil)
        #expect(appended.map(\.id) == [ids[0], ids[2], ids[3], ids[1], ids[4]])

        // Dropping a selection before one of its own members is a no-op.
        #expect(ShelfOrder.reorder(original, movingIDs: [ids[1], ids[4]], before: ids[4]) == original)
        #expect(ShelfOrder.reorder(original, movingIDs: [], before: nil) == original)
    }

    @Test
    func movingSelectedBlockByOneSwapsWithNeighborCorrectly() {
        let original = items
        let moveBCRight = ShelfOrder.move(original, ids: [ids[1], ids[2]], by: 1)
        #expect(moveBCRight.map(\.id) == [ids[0], ids[3], ids[1], ids[2], ids[4]])

        let moveBCLeft = ShelfOrder.move(original, ids: [ids[1], ids[2]], by: -1)
        #expect(moveBCLeft.map(\.id) == [ids[1], ids[2], ids[0], ids[3], ids[4]])

        let moveSingleRight = ShelfOrder.move(original, ids: [ids[1]], by: 1)
        #expect(moveSingleRight.map(\.id) == [ids[0], ids[2], ids[1], ids[3], ids[4]])

        let moveSingleLeft = ShelfOrder.move(original, ids: [ids[3]], by: -1)
        #expect(moveSingleLeft.map(\.id) == [ids[0], ids[1], ids[3], ids[2], ids[4]])

        // Boundaries are no-ops.
        #expect(ShelfOrder.move(original, ids: [ids[0]], by: -1) == original)
        #expect(ShelfOrder.move(original, ids: [ids[4]], by: 1) == original)
    }

    @Test
    func frontAndBackPreserveSelectionOrder() {
        let original = items
        let front = ShelfOrder.bringToFront(original, ids: [ids[1], ids[3]])
        #expect(front.map(\.id) == [ids[1], ids[3], ids[0], ids[2], ids[4]])
        let back = ShelfOrder.sendToBack(original, ids: [ids[1], ids[3]])
        #expect(back.map(\.id) == [ids[0], ids[2], ids[4], ids[1], ids[3]])
    }
}


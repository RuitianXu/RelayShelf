import CoreGraphics
import Foundation
import Testing
@testable import RelayShelfCore

struct DisplayGeometryTests {
    private func display(
        _ id: DisplayID,
        _ x: CGFloat,
        _ y: CGFloat,
        _ width: CGFloat,
        _ height: CGFloat,
        scale: CGFloat = 1,
        visibleFrame: CGRect? = nil
    ) -> DisplayDescriptor {
        DisplayDescriptor(
            id: id,
            frame: CGRect(x: x, y: y, width: width, height: height),
            visibleFrame: visibleFrame,
            scale: scale,
            name: "Display \(id)"
        )
    }

    @Test
    func internalSeamIsExcludedButExposedPartOfTallerNeighborRemainsUsable() {
        let left = display(1, 0, 0, 1440, 900)
        let right = display(2, 1440, 0, 1920, 1080)
        let layout = DisplayLayout(displays: [left, right])
        let zones = layout.triggerZones()

        #expect(!zones.contains { $0.displayID == 1 && $0.edge == .right })
        let rightLeftZones = zones.filter { $0.displayID == 2 && $0.edge == .left }
        #expect(rightLeftZones.count == 1)
        #expect(rightLeftZones[0].rect.minY == 900)
        #expect(rightLeftZones[0].rect.maxY == 1080)
        // A point on the actual shared boundary is never a trigger.
        #expect(layout.triggerZone(containing: CGPoint(x: 1440, y: 450)) == nil)
        #expect(layout.triggerZone(containing: CGPoint(x: 1436, y: 450)) == nil)
        #expect(layout.triggerZone(containing: CGPoint(x: 4, y: 450))?.edge == .left)
        #expect(layout.triggerZone(containing: CGPoint(x: 1450, y: 1000))?.edge == .left)
        #expect(layout.triggerZone(containing: CGPoint(x: 3350, y: 450))?.edge == .right)
    }

    @Test
    func negativeCoordinatesAndLeftOfPrimaryWorkInAppKitPoints() {
        let primary = display(10, 0, 0, 1440, 900, scale: 2)
        let left = display(11, -1600, 0, 1600, 900, scale: 1)
        let above = display(12, 0, 900, 1440, 900, scale: 2)
        let layout = DisplayLayout(displays: [primary, left, above])
        let zones = layout.triggerZones()

        #expect(layout.display(containing: CGPoint(x: -800, y: 300))?.id == 11)
        #expect(layout.display(containing: CGPoint(x: 800, y: 1400))?.id == 12)
        #expect(!zones.contains { $0.displayID == 10 && ($0.edge == .left || $0.edge == .top) })
        #expect(zones.contains { $0.displayID == 10 && $0.edge == .right })
        #expect(zones.contains { $0.displayID == 10 && $0.edge == .bottom })
        #expect(zones.contains { $0.displayID == 11 && $0.edge == .left && $0.rect.minX == -1600 })
        #expect(zones.contains { $0.displayID == 12 && $0.edge == .top && $0.rect.maxY == 1800 })
        #expect(layout.triggerZone(containing: CGPoint(x: -1595, y: 400))?.displayID == 11)
        #expect(layout.triggerZone(containing: CGPoint(x: 720, y: 900 + 895))?.edge == .top)

        let leftPanel = layout.panelFrame(
            for: 11,
            shelfSize: CGSize(width: 420, height: 260),
            alignedAt: CGPoint(x: -900, y: 300)
        )
        #expect(leftPanel != nil)
        #expect(left.frame.contains(leftPanel!))
        #expect(leftPanel!.minX >= -1600 && leftPanel!.maxX <= 0)

        let abovePanel = layout.panelFrame(
            for: 12,
            shelfSize: CGSize(width: 420, height: 260),
            alignedAt: CGPoint(x: 1000, y: 1600)
        )
        #expect(abovePanel != nil)
        #expect(above.frame.contains(abovePanel!))
    }

    @Test
    func displayBelowPrimaryWithNegativeYAndDifferentSizesWorks() {
        let primary = display(20, 0, 0, 1728, 1117)
        let below = display(21, -320, -1200, 2560, 1200, scale: 1.5)
        let layout = DisplayLayout(displays: [primary, below])
        #expect(layout.triggerZone(containing: CGPoint(x: 1000, y: -1192))?.edge == .bottom)
        #expect(layout.triggerZone(containing: CGPoint(x: 1000, y: -4)) == nil)
        let panel = layout.panelFrame(
            for: 21,
            shelfSize: CGSize(width: 420, height: 260),
            alignedAt: CGPoint(x: 1000, y: -1100)
        )
        #expect(panel != nil)
        #expect(below.frame.contains(panel!))

        // Changing the main/primary display shifts global coordinates. Geometry
        // must translate as a whole rather than assuming the main display at 0,0.
        let shifted = DisplayLayout(displays: [
            display(20, 1200, -300, 1728, 1117),
            display(21, 880, -1500, 2560, 1200, scale: 1.5)
        ])
        let shiftedZones = shifted.triggerZones()
        #expect(shiftedZones.contains { $0.displayID == 21 && $0.edge == .bottom && $0.rect.minY == -1500 })
        let shiftedPanel = shifted.panelFrame(
            for: 21,
            shelfSize: CGSize(width: 420, height: 260),
            alignedAt: CGPoint(x: 2200, y: -1400)
        )
        #expect(shiftedPanel != nil && panel != nil)
        #expect(shiftedPanel!.origin.x == panel!.origin.x + 1200)
        #expect(shiftedPanel!.origin.y == panel!.origin.y - 300)
    }

    @Test
    func partialAdjacencyOnlyRemovesTheCoveredPartOfAnEdge() {
        let tall = display(30, 0, 0, 1000, 1000)
        let shortLeft = display(31, -800, 0, 800, 400)
        let layout = DisplayLayout(displays: [tall, shortLeft])
        let leftZones = layout.triggerZones().filter { $0.displayID == 30 && $0.edge == .left }

        #expect(leftZones.count == 1)
        #expect(leftZones[0].rect.minY == 400)
        #expect(leftZones[0].rect.maxY == 1000)
        #expect(layout.triggerZone(containing: CGPoint(x: 4, y: 250)) == nil)
        #expect(layout.triggerZone(containing: CGPoint(x: 4, y: 650))?.edge == .left)

        let shortRightZones = layout.triggerZones().filter { $0.displayID == 31 && $0.edge == .right }
        #expect(shortRightZones.isEmpty)
    }

    @Test
    func scaleFactorDoesNotChangePointGeometry() {
        let retinaPrimary = display(40, 0, 0, 1512, 982, scale: 2)
        let nonRetinaRight = display(41, 1512, 0, 1920, 1080, scale: 1)
        let scaledPrimary = display(40, 0, 0, 1512, 982, scale: 1)
        let scaledRight = display(41, 1512, 0, 1920, 1080, scale: 2)

        let first = DisplayLayout(displays: [retinaPrimary, nonRetinaRight])
        let second = DisplayLayout(displays: [scaledPrimary, scaledRight])
        #expect(first.triggerZones() == second.triggerZones())
        #expect(
            first.panelFrame(for: 40, shelfSize: CGSize(width: 420, height: 260)) ==
            second.panelFrame(for: 40, shelfSize: CGSize(width: 420, height: 260))
        )
    }

    @Test
    func triggerZonesAndPanelsStayInsideVisibleFrame() {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 70, y: 25, width: 1290, height: 815)
        let screen = display(50, 0, 0, 1440, 900, visibleFrame: visible)
        let layout = DisplayLayout(displays: [screen])
        let zones = layout.triggerZones(edgeDepth: 16)
        let shelfSize = CGSize(width: 430, height: 270)

        #expect(zones.count == 4)
        for zone in zones {
            #expect(visible.contains(zone.rect))
            if zone.edge == .top {
                #expect(zone.rect.maxY == visible.maxY)
                #expect(zone.rect.maxY < frame.maxY)
            }
            if zone.edge == .bottom {
                #expect(zone.rect.minY == visible.minY)
                #expect(zone.rect.minY > frame.minY)
            }
            let panel = layout.panelFrame(
                for: 50,
                shelfSize: shelfSize,
                preferredEdge: zone.edge,
                alignedAt: CGPoint(x: visible.midX, y: visible.midY)
            )
            #expect(panel != nil)
            #expect(visible.contains(panel!))
            #expect(frame.contains(panel!))
            #expect(panel!.width == shelfSize.width)
            #expect(panel!.height == shelfSize.height)
        }
    }

    @Test
    func panelIsClampedForSmallDisplaysAndEdgeAlignedPointer() {
        let tiny = DisplayDescriptor(
            id: 60,
            frame: CGRect(x: -320, y: -180, width: 320, height: 180)
        )
        let layout = DisplayLayout(displays: [tiny])
        let panel = layout.panelFrame(
            for: 60,
            shelfSize: CGSize(width: 430, height: 270),
            preferredEdge: .right,
            alignedAt: CGPoint(x: -2000, y: -2000)
        )
        #expect(panel != nil)
        #expect(tiny.frame.contains(panel!))
        #expect(panel!.width == 300)
        #expect(panel!.height == 160)
        #expect(panel!.maxX == -10)
        #expect(panel!.minY == -170)

        let fallback = DisplayLayout(displays: [display(61, 0, 0, 1440, 900)])
        let bottomAligned = fallback.panelFrame(
            for: 61,
            shelfSize: CGSize(width: 420, height: 260),
            preferredEdge: .bottom,
            alignedAt: CGPoint(x: 2000, y: -500)
        )
        #expect(bottomAligned != nil)
        #expect(bottomAligned!.maxX <= 1440 - 10)
        #expect(bottomAligned!.minX >= 10)
        #expect(bottomAligned!.minY == 10)
    }

    @Test
    func removingDisplayRecomputesPreviouslyInternalEdge() {
        let left = display(70, -1440, 0, 1440, 900)
        let primary = display(71, 0, 0, 1440, 900)
        let before = DisplayLayout(displays: [left, primary])
        #expect(!before.availableEdges(for: 71).contains(.left))
        #expect(!before.availableEdges(for: 70).contains(.right))

        let afterUnplug = DisplayLayout(displays: [primary])
        let afterEdges = afterUnplug.availableEdges(for: 71)
        #expect(afterEdges == Set(ScreenEdge.allCases))
        #expect(afterUnplug.triggerZone(containing: CGPoint(x: 4, y: 450))?.edge == .left)

        // Reconnecting creates a shared seam again and keeps every other edge.
        let afterReconnect = DisplayLayout(displays: [left, primary])
        #expect(!afterReconnect.availableEdges(for: 70).contains(.right))
        #expect(afterReconnect.availableEdges(for: 70).contains(.left))
        let panel = afterReconnect.panelFrame(
            for: 70,
            shelfSize: CGSize(width: 420, height: 260),
            preferredEdge: .right
        )
        #expect(panel != nil)
        #expect(left.frame.contains(panel!))
        #expect(panel!.maxX <= -10)
    }

    @Test
    func nearestTriggerAndPanelFallbackChooseUsableOuterEdge() {
        let left = display(80, 0, 0, 1440, 900)
        let right = display(81, 1440, 0, 1440, 900)
        let layout = DisplayLayout(displays: [left, right])
        let point = CGPoint(x: 1435, y: 450)
        #expect(layout.triggerZone(containing: point) == nil)
        let nearestFromSeam = layout.closestTriggerZone(to: point, within: 80)
        #expect(nearestFromSeam == nil || (nearestFromSeam!.edge != .right))

        let leftZone = layout.closestTriggerZone(to: CGPoint(x: 30, y: 450), within: 80)
        #expect(leftZone?.edge == .left)
        let rightZone = layout.closestTriggerZone(to: CGPoint(x: 2850, y: 450), within: 81)
        #expect(rightZone?.edge == .right)

        // `.right` is internal for the left screen. The fallback must not place
        // a shelf over the shared seam; it should select a usable outer edge.
        let fallback = layout.panelFrame(
            for: 80,
            shelfSize: CGSize(width: 420, height: 260),
            preferredEdge: .right
        )
        #expect(fallback != nil)
        #expect(left.frame.contains(fallback!))
        #expect(fallback!.maxX <= 1440 - 10)
    }
}

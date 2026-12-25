import CoreGraphics
import Foundation

public typealias DisplayID = UInt32

/// A scale-independent description of one screen, in AppKit global points.
/// Negative origins and screens located on any side of the primary display are
/// represented directly and require no special case in the UI.
public struct DisplayDescriptor: Hashable, Sendable {
    public let id: DisplayID
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let scale: CGFloat
    public let name: String

    public init(
        id: DisplayID,
        frame: CGRect,
        visibleFrame: CGRect? = nil,
        scale: CGFloat = 1,
        name: String = ""
    ) {
        let standardizedFrame = frame.standardized
        self.id = id
        self.frame = standardizedFrame
        let standardVisible = (visibleFrame ?? standardizedFrame).standardized
        if standardVisible.isNull || standardVisible.isEmpty {
            self.visibleFrame = standardizedFrame
        } else {
            let intersection = standardVisible.intersection(standardizedFrame).standardized
            self.visibleFrame = (intersection.isNull || intersection.isEmpty) ? standardizedFrame : intersection
        }
        self.scale = scale > 0 ? scale : 1
        self.name = name
    }
}

public enum ScreenEdge: String, CaseIterable, Sendable {
    case left
    case right
    case top
    case bottom
}

/// An interactive region just inside a display's usable outer edge. A side
/// shared with another display is never described by a trigger zone.
public struct TriggerZone: Equatable, Sendable {
    public let displayID: DisplayID
    public let edge: ScreenEdge
    public let rect: CGRect

    public init(displayID: DisplayID, edge: ScreenEdge, rect: CGRect) {
        self.displayID = displayID
        self.edge = edge
        self.rect = rect.standardized
    }
}

/// Pure multi-display geometry. AppKit screen frames and mouse locations are
/// both in global points with a bottom-left origin, so Retina and non-Retina
/// displays need no pixel conversion here. Tests use synthetic descriptors to
/// cover negative coordinates, mismatched sizes, partial adjacency, layout
/// changes, and display removal.
public struct DisplayLayout: Equatable, Sendable {
    public let displays: [DisplayDescriptor]

    public init(displays: [DisplayDescriptor]) {
        self.displays = displays.filter { $0.frame.width > 0 && $0.frame.height > 0 }
    }

    public func display(id: DisplayID) -> DisplayDescriptor? {
        displays.first { $0.id == id }
    }

    public func display(containing point: CGPoint) -> DisplayDescriptor? {
        if let inside = displays.first(where: { $0.frame.contains(point) }) {
            return inside
        }
        // Accept points exactly on the outer max edge of a screen. This matters
        // for event locations sampled at the menu bar or a display boundary.
        return displays.first {
            point.x >= $0.frame.minX && point.x <= $0.frame.maxX &&
            point.y >= $0.frame.minY && point.y <= $0.frame.maxY
        }
    }

    /// Computes every usable outer-edge trigger region. Internal seams are
    /// subtracted along their shared span, including partial overlaps where a
    /// smaller display sits next to only part of a taller one.
    public func triggerZones(
        edgeDepth: CGFloat = 16,
        adjacencyTolerance: CGFloat = 1,
        minimumSegmentLength: CGFloat = 8
    ) -> [TriggerZone] {
        guard edgeDepth > 0, !displays.isEmpty else { return [] }
        var zones: [TriggerZone] = []

        for display in displays {
            let usable = display.visibleFrame
            for edge in ScreenEdge.allCases {
                let horizontalBand = edge == .top || edge == .bottom
                let usableStart = horizontalBand ? usable.minX : usable.minY
                let usableEnd = horizontalBand ? usable.maxX : usable.maxY
                guard usableEnd > usableStart else { continue }

                var covered: [ClosedRange<CGFloat>] = []
                for other in displays where other.id != display.id {
                    let adjacent: Bool
                    let otherStart: CGFloat
                    let otherEnd: CGFloat
                    switch edge {
                    case .left:
                        adjacent = abs(other.frame.maxX - display.frame.minX) <= adjacencyTolerance
                        otherStart = other.frame.minY
                        otherEnd = other.frame.maxY
                    case .right:
                        adjacent = abs(other.frame.minX - display.frame.maxX) <= adjacencyTolerance
                        otherStart = other.frame.minY
                        otherEnd = other.frame.maxY
                    case .top:
                        adjacent = abs(other.frame.minY - display.frame.maxY) <= adjacencyTolerance
                        otherStart = other.frame.minX
                        otherEnd = other.frame.maxX
                    case .bottom:
                        adjacent = abs(other.frame.maxY - display.frame.minY) <= adjacencyTolerance
                        otherStart = other.frame.minX
                        otherEnd = other.frame.maxX
                    }
                    guard adjacent else { continue }
                    let low = max(usableStart, otherStart)
                    let high = min(usableEnd, otherEnd)
                    if high > low {
                        covered.append(low...high)
                    }
                }

                let spans = DisplayLayout.uncoveredSpans(
                    in: usableStart...usableEnd,
                    excluding: covered,
                    minimumLength: minimumSegmentLength
                )
                for span in spans {
                    let rectangle: CGRect
                    switch edge {
                    case .left:
                        let depth = min(edgeDepth, usable.width)
                        rectangle = CGRect(x: usable.minX, y: span.lowerBound, width: depth, height: span.upperBound - span.lowerBound)
                    case .right:
                        let depth = min(edgeDepth, usable.width)
                        rectangle = CGRect(x: usable.maxX - depth, y: span.lowerBound, width: depth, height: span.upperBound - span.lowerBound)
                    case .bottom:
                        let depth = min(edgeDepth, usable.height)
                        rectangle = CGRect(x: span.lowerBound, y: usable.minY, width: span.upperBound - span.lowerBound, height: depth)
                    case .top:
                        let depth = min(edgeDepth, usable.height)
                        rectangle = CGRect(x: span.lowerBound, y: usable.maxY - depth, width: span.upperBound - span.lowerBound, height: depth)
                    }
                    zones.append(TriggerZone(displayID: display.id, edge: edge, rect: rectangle))
                }
            }
        }
        return zones
    }

    public func triggerZone(
        containing point: CGPoint,
        edgeDepth: CGFloat = 16,
        adjacencyTolerance: CGFloat = 1,
        minimumSegmentLength: CGFloat = 8
    ) -> TriggerZone? {
        let candidates = triggerZones(
            edgeDepth: edgeDepth,
            adjacencyTolerance: adjacencyTolerance,
            minimumSegmentLength: minimumSegmentLength
        ).filter { DisplayLayout.containsInclusively($0.rect, point: point) }

        // At a screen corner two zones meet. Pick the edge the pointer is
        // actually closest to, with stable ordering as a deterministic tie-break.
        let orderedEdges: [ScreenEdge] = [.left, .right, .bottom, .top]
        return candidates.min { lhs, rhs in
            let leftScore = DisplayLayout.distance(point, to: lhs.edge, in: lhs.rect)
            let rightScore = DisplayLayout.distance(point, to: rhs.edge, in: rhs.rect)
            if leftScore != rightScore { return leftScore < rightScore }
            let leftIndex = orderedEdges.firstIndex(of: lhs.edge) ?? 0
            let rightIndex = orderedEdges.firstIndex(of: rhs.edge) ?? 0
            return leftIndex < rightIndex
        }
    }

    public func closestTriggerZone(
        to point: CGPoint,
        within displayID: DisplayID? = nil,
        edgeDepth: CGFloat = 16
    ) -> TriggerZone? {
        let candidates = triggerZones(edgeDepth: edgeDepth).filter {
            displayID == nil || $0.displayID == displayID
        }
        return candidates.min { lhs, rhs in
            let leftDistance = DisplayLayout.squaredDistance(point, to: lhs.rect)
            let rightDistance = DisplayLayout.squaredDistance(point, to: rhs.rect)
            return leftDistance < rightDistance
        }
    }

    public func availableEdges(for displayID: DisplayID) -> Set<ScreenEdge> {
        Set(triggerZones().filter { $0.displayID == displayID }.map(\.edge))
    }

    /// Positions a shelf entirely inside the usable frame. `alignedAt` is the
    /// perpendicular point the shelf tries to stay centered on (usually the
    /// mouse location), clamped to the display. It never enters the menu bar or
    /// Dock because `visibleFrame` excludes both.
    public func panelFrame(
        for displayID: DisplayID,
        shelfSize: CGSize,
        preferredEdge: ScreenEdge? = nil,
        alignedAt point: CGPoint? = nil,
        edgeInset: CGFloat = 10
    ) -> CGRect? {
        guard let display = display(id: displayID) else { return nil }
        let usable = display.visibleFrame
        let available = availableEdges(for: displayID)
        let referencePoint = point ?? CGPoint(x: usable.midX, y: usable.midY)
        let chosenEdge: ScreenEdge
        if let preferredEdge, available.contains(preferredEdge) {
            chosenEdge = preferredEdge
        } else {
            chosenEdge = closestTriggerZone(to: referencePoint, within: displayID)?.edge
                ?? preferredEdge
                ?? .right
        }

        let safeInset = max(0, min(edgeInset, min(usable.width, usable.height) / 4))
        let width = min(max(1, shelfSize.width), max(1, usable.width - 2 * safeInset))
        let height = min(max(1, shelfSize.height), max(1, usable.height - 2 * safeInset))
        let minX = usable.minX + safeInset
        let maxX = usable.maxX - safeInset - width
        let minY = usable.minY + safeInset
        let maxY = usable.maxY - safeInset - height
        let alignedX = clamp(referencePoint.x - width / 2, minX, maxX)
        let alignedY = clamp(referencePoint.y - height / 2, minY, maxY)

        let origin: CGPoint
        switch chosenEdge {
        case .left:
            origin = CGPoint(x: minX, y: alignedY)
        case .right:
            origin = CGPoint(x: maxX, y: alignedY)
        case .top:
            origin = CGPoint(x: alignedX, y: maxY)
        case .bottom:
            origin = CGPoint(x: alignedX, y: minY)
        }
        return CGRect(origin: origin, size: CGSize(width: width, height: height))
    }

    // MARK: - Interval and distance helpers

    private static func uncoveredSpans(
        in span: ClosedRange<CGFloat>,
        excluding covered: [ClosedRange<CGFloat>],
        minimumLength: CGFloat
    ) -> [ClosedRange<CGFloat>] {
        let usable = covered
            .map { max($0.lowerBound, span.lowerBound)...min($0.upperBound, span.upperBound) }
            .filter { $0.upperBound > $0.lowerBound }
            .sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<CGFloat>] = []
        for interval in usable {
            if let last = merged.last, interval.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, interval.upperBound)
            } else {
                merged.append(interval)
            }
        }

        var result: [ClosedRange<CGFloat>] = []
        var cursor = span.lowerBound
        for interval in merged {
            if interval.lowerBound - cursor >= minimumLength {
                result.append(cursor...min(interval.lowerBound, span.upperBound))
            }
            cursor = max(cursor, interval.upperBound)
            if cursor >= span.upperBound { break }
        }
        if span.upperBound - cursor >= minimumLength {
            result.append(cursor...span.upperBound)
        }
        return result
    }

    private static func containsInclusively(_ rect: CGRect, point: CGPoint) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX &&
        point.y >= rect.minY && point.y <= rect.maxY
    }

    private static func distance(_ point: CGPoint, to edge: ScreenEdge, in rect: CGRect) -> CGFloat {
        switch edge {
        case .left: return abs(point.x - rect.minX)
        case .right: return abs(point.x - rect.maxX)
        case .bottom: return abs(point.y - rect.minY)
        case .top: return abs(point.y - rect.maxY)
        }
    }

    private static func squaredDistance(_ point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }

    private func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        if upper < lower { return lower }
        return min(max(value, lower), upper)
    }
}


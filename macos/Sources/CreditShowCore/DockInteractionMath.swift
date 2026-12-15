import Foundation

// MARK: - Order List Drag Math (P1-1)

public struct OrderDragMetrics: Equatable, Sendable {
    public let clampedY: Double
    public let slot: Int
    public let visualOffset: Double
    public let draggedRowOffset: Double
    public let previewOrder: [ServiceId]

    public init(
        clampedY: Double,
        slot: Int,
        visualOffset: Double,
        draggedRowOffset: Double,
        previewOrder: [ServiceId]
    ) {
        self.clampedY = clampedY
        self.slot = slot
        self.visualOffset = visualOffset
        self.draggedRowOffset = draggedRowOffset
        self.previewOrder = previewOrder
    }
}

public enum OrderDragCalculator {
    public static func compute(
        originalOrder: [ServiceId],
        draggingService: ServiceId,
        startIndex: Int,
        translationY: Double,
        rowHeight: Double = 34.0,
        rowSpacing: Double = 4.0
    ) -> OrderDragMetrics {
        guard !originalOrder.isEmpty,
              startIndex >= 0 && startIndex < originalOrder.count
        else {
            return OrderDragMetrics(
                clampedY: 0,
                slot: 0,
                visualOffset: 0,
                draggedRowOffset: 0,
                previewOrder: originalOrder
            )
        }

        let stride = rowHeight + rowSpacing
        let maxY = Double(originalOrder.count - 1) * stride
        let rawY = Double(startIndex) * stride + translationY
        let clampedY = min(maxY, max(0.0, rawY))
        let slot = Int((clampedY / stride).rounded())
        let visualOffset = clampedY - Double(slot) * stride
        let draggedRowOffset = clampedY - Double(startIndex) * stride

        var preview = originalOrder
        if let idx = preview.firstIndex(of: draggingService) {
            preview.remove(at: idx)
            let boundedSlot = max(0, min(preview.count, slot))
            preview.insert(draggingService, at: boundedSlot)
        }

        return OrderDragMetrics(
            clampedY: clampedY,
            slot: slot,
            visualOffset: visualOffset,
            draggedRowOffset: draggedRowOffset,
            previewOrder: preview
        )
    }

    public static func nonDraggedRowDisplacement(
        rowIndex: Int,
        startIndex: Int,
        targetSlot: Int,
        rowHeight: Double = 34.0,
        rowSpacing: Double = 4.0
    ) -> Double {
        let stride = rowHeight + rowSpacing
        if rowIndex == startIndex {
            return 0.0
        }
        if startIndex < targetSlot && rowIndex > startIndex && rowIndex <= targetSlot {
            return -stride
        }
        if startIndex > targetSlot && rowIndex >= targetSlot && rowIndex < startIndex {
            return stride
        }
        return 0.0
    }
}

// MARK: - Multi-Screen Cocoa <-> Top-Left Coordinate Conversion (P1-4)

public struct CocoaRect: Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct CocoaPoint: Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ScreenFrameSnapshot: Equatable, Hashable, Sendable {
    public let frame: CocoaRect
    public let visibleFrame: CocoaRect

    public init(frame: CocoaRect, visibleFrame: CocoaRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

public struct ScreenLayoutSnapshot: Equatable, Sendable {
    public let referenceY: Double
    public let workAreas: [RectBounds]
    public let primaryWorkArea: RectBounds

    public init(referenceY: Double, workAreas: [RectBounds], primaryWorkArea: RectBounds) {
        self.referenceY = referenceY
        self.workAreas = workAreas
        self.primaryWorkArea = primaryWorkArea
    }
}

public enum ScreenCoordinateConverter {
    public static func buildLayout(screens: [ScreenFrameSnapshot]) -> ScreenLayoutSnapshot {
        guard let first = screens.first else {
            let fallback = RectBounds(left: 0, top: 25, width: 1440, height: 875)
            return ScreenLayoutSnapshot(referenceY: 900.0, workAreas: [fallback], primaryWorkArea: fallback)
        }

        let referenceY = first.frame.maxY
        let areas = screens.map { cocoaRectToTopLeft($0.visibleFrame, referenceY: referenceY) }
        return ScreenLayoutSnapshot(
            referenceY: referenceY,
            workAreas: areas,
            primaryWorkArea: areas[0]
        )
    }

    public static func cocoaRectToTopLeft(_ rect: CocoaRect, referenceY: Double) -> RectBounds {
        RectBounds(
            left: rect.x,
            top: referenceY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    public static func topLeftToCocoaRect(
        left: Double,
        top: Double,
        width: Double,
        height: Double,
        referenceY: Double
    ) -> CocoaRect {
        CocoaRect(
            x: left,
            y: referenceY - (top + height),
            width: width,
            height: height
        )
    }

    public static func cocoaPointToTopLeft(_ point: CocoaPoint, referenceY: Double) -> (x: Double, y: Double) {
        (point.x, referenceY - point.y)
    }

    public static func topLeftPointToCocoa(x: Double, y: Double, referenceY: Double) -> CocoaPoint {
        CocoaPoint(x: x, y: referenceY - y)
    }
}

// MARK: - Monotonic Animation Clock & Motion Stepper (P1-2)

public struct DockAnimationClock: Equatable, Sendable {
    public static let maxDeltaSeconds: Double = 1.0 / 15.0

    private var lastTimestamp: Double?

    public init() {}

    public mutating func reset(now: Double) {
        lastTimestamp = now
    }

    public mutating func advance(now: Double) -> Double? {
        guard now.isFinite else { return nil }
        guard let prev = lastTimestamp else {
            lastTimestamp = now
            return nil
        }
        let raw = now - prev
        lastTimestamp = now
        guard raw > 0.0 else { return nil }
        return min(raw, Self.maxDeltaSeconds)
    }
}

public struct DockMotionSimulationState: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var targetX: Double
    public var targetY: Double
    public var collapse: Double
    public var collapseTarget: Double
    public var adhesion: Double
    public var adhesionTarget: Double
    public var wallAnchor: Double
    public var wallAnchorTarget: Double
    public var wallTether: Double
    public var wallTetherTarget: Double
    public var pullStretch: Double
    public var pullTarget: Double
    public var shadowElevation: Double
    public var shadowTarget: Double
    public var bridgeAmount: Double
    public var bridgeTarget: Double
    public var isHorizontal: Bool
    public var previewEdge: DockEdge
    public var bridgeEdge: DockEdge
    public var bridgeConnected: Bool
    public var shimmerTriggeredCount: Int

    public init(
        x: Double = 0,
        y: Double = 0,
        targetX: Double = 0,
        targetY: Double = 0,
        collapse: Double = 0,
        collapseTarget: Double = 0,
        adhesion: Double = 1,
        adhesionTarget: Double = 1,
        wallAnchor: Double = 1,
        wallAnchorTarget: Double = 1,
        wallTether: Double = 1,
        wallTetherTarget: Double = 1,
        pullStretch: Double = 0,
        pullTarget: Double = 0,
        shadowElevation: Double = 0,
        shadowTarget: Double = 0,
        bridgeAmount: Double = 0,
        bridgeTarget: Double = 0,
        isHorizontal: Bool = false,
        previewEdge: DockEdge = .none,
        bridgeEdge: DockEdge = .none,
        bridgeConnected: Bool = false,
        shimmerTriggeredCount: Int = 0
    ) {
        self.x = x
        self.y = y
        self.targetX = targetX
        self.targetY = targetY
        self.collapse = collapse
        self.collapseTarget = collapseTarget
        self.adhesion = adhesion
        self.adhesionTarget = adhesionTarget
        self.wallAnchor = wallAnchor
        self.wallAnchorTarget = wallAnchorTarget
        self.wallTether = wallTether
        self.wallTetherTarget = wallTetherTarget
        self.pullStretch = pullStretch
        self.pullTarget = pullTarget
        self.shadowElevation = shadowElevation
        self.shadowTarget = shadowTarget
        self.bridgeAmount = bridgeAmount
        self.bridgeTarget = bridgeTarget
        self.isHorizontal = isHorizontal
        self.previewEdge = previewEdge
        self.bridgeEdge = bridgeEdge
        self.bridgeConnected = bridgeConnected
        self.shimmerTriggeredCount = shimmerTriggeredCount
    }
}

public enum DockMotionSimulator {
    public static let bridgeAttachGap: Double = 20.0
    public static let bridgeDetachGap: Double = 26.0

    public static func step(
        state: inout DockMotionSimulationState,
        dt: Double,
        isFreeDragging: Bool,
        snapToEdge: Bool,
        wallDistance: Double,
        reduceMotion: Bool
    ) {
        guard dt > 0, dt.isFinite else { return }

        if reduceMotion {
            state.x = state.targetX
            state.y = state.targetY
            state.collapse = state.collapseTarget
            state.adhesion = state.adhesionTarget
            state.wallAnchor = state.wallAnchorTarget
            state.wallTether = state.wallTetherTarget
            state.pullStretch = 0.0
            state.shadowElevation = state.shadowTarget
            state.bridgeAmount = state.bridgeTarget
        } else {
            let posAlpha = 1.0 - exp(-(isFreeDragging ? 36.0 : 18.0) * dt)
            state.x += (state.targetX - state.x) * posAlpha
            state.y += (state.targetY - state.y) * posAlpha

            let morphAlpha = 1.0 - exp(-15.0 * dt)
            state.adhesion += (state.adhesionTarget - state.adhesion) * morphAlpha
            state.wallAnchor += (state.wallAnchorTarget - state.wallAnchor) * morphAlpha
            state.wallTether += (state.wallTetherTarget - state.wallTether) * morphAlpha
            state.pullStretch += (state.pullTarget - state.pullStretch) * morphAlpha
            state.collapse += (state.collapseTarget - state.collapse) * morphAlpha
            state.shadowElevation += (state.shadowTarget - state.shadowElevation) * morphAlpha
            state.bridgeAmount += (state.bridgeTarget - state.bridgeAmount) * (1.0 - exp(-18.0 * dt))
        }

        if isFreeDragging {
            evaluateFreeDragProgressThresholds(
                state: &state,
                snapToEdge: snapToEdge,
                wallDistance: wallDistance,
                reduceMotion: reduceMotion
            )
        }
    }

    public static func evaluateFreeDragProgressThresholds(
        state: inout DockMotionSimulationState,
        snapToEdge: Bool,
        wallDistance: Double,
        reduceMotion: Bool
    ) {
        let wantHorizontal = WindowPlacementHelper.isHorizontalEdge(state.previewEdge)
        if wantHorizontal != state.isHorizontal && state.collapse >= 0.55 && state.wallAnchor < 0.15 {
            state.isHorizontal = wantHorizontal
        }

        guard snapToEdge && state.previewEdge != .none else {
            state.bridgeConnected = false
            state.bridgeTarget = 0.0
            return
        }

        if state.bridgeConnected && state.bridgeEdge == state.previewEdge {
            if wallDistance > bridgeDetachGap {
                state.bridgeConnected = false
                state.bridgeTarget = 0.0
                if !reduceMotion {
                    state.shimmerTriggeredCount += 1
                }
            }
        } else if state.collapse >= 0.80 && state.adhesion <= 0.10 && wallDistance <= bridgeAttachGap {
            state.bridgeEdge = state.previewEdge
            state.bridgeConnected = true
            state.bridgeTarget = 1.0
            if !reduceMotion {
                state.shimmerTriggeredCount += 1
            }
        }
    }

    public static func isIdleSettled(_ state: DockMotionSimulationState) -> Bool {
        abs(state.targetX - state.x) < 0.25
            && abs(state.targetY - state.y) < 0.25
            && abs(state.adhesionTarget - state.adhesion) < 0.004
            && abs(state.collapseTarget - state.collapse) < 0.004
            && abs(state.pullTarget - state.pullStretch) < 0.04
            && abs(state.bridgeTarget - state.bridgeAmount) < 0.004
    }
}

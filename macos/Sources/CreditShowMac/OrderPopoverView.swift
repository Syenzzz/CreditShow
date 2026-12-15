import CreditShowCore
import SwiftUI

@MainActor
final class OrderDragSession: ObservableObject {
    @Published private(set) var draggingService: ServiceId?
    @Published private(set) var originalOrder: [ServiceId] = []
    @Published private(set) var startIndex: Int = 0
    @Published private(set) var targetSlot: Int = 0
    @Published private(set) var draggedOffsetY: CGFloat = 0
    @Published private(set) var previewOrder: [ServiceId] = []
    private(set) var isCancelled: Bool = false

    func beginIfNeeded(service: ServiceId, currentOrder: [ServiceId]) {
        if draggingService == nil && !isCancelled {
            guard let idx = currentOrder.firstIndex(of: service) else { return }
            draggingService = service
            originalOrder = currentOrder
            previewOrder = currentOrder
            startIndex = idx
            targetSlot = idx
            draggedOffsetY = 0
        }
    }

    func update(translationY: CGFloat, rowHeight: CGFloat, rowSpacing: CGFloat) {
        guard !isCancelled, let service = draggingService else { return }
        let metrics = OrderDragCalculator.compute(
            originalOrder: originalOrder,
            draggingService: service,
            startIndex: startIndex,
            translationY: Double(translationY),
            rowHeight: Double(rowHeight),
            rowSpacing: Double(rowSpacing)
        )
        targetSlot = metrics.slot
        draggedOffsetY = CGFloat(metrics.draggedRowOffset)
        previewOrder = metrics.previewOrder
    }

    /// Returns the committed order only when the drag was not cancelled and actually changed order.
    func finish() -> [ServiceId]? {
        defer { reset(clearCancelled: true) }
        guard !isCancelled, draggingService != nil else {
            return nil
        }
        return previewOrder != originalOrder ? previewOrder : nil
    }

    func cancel() {
        guard draggingService != nil else { return }
        isCancelled = true
        draggingService = nil
        draggedOffsetY = 0
        previewOrder = originalOrder
        targetSlot = startIndex
    }

    func resetForNewPresentation() {
        reset(clearCancelled: true)
    }

    private func reset(clearCancelled: Bool) {
        draggingService = nil
        originalOrder = []
        previewOrder = []
        startIndex = 0
        targetSlot = 0
        draggedOffsetY = 0
        if clearCancelled {
            isCancelled = false
        }
    }
}

struct OrderCardView: View {
    @ObservedObject var viewModel: MainViewModel
    @ObservedObject var dragSession: OrderDragSession
    let onCommitOrder: ([ServiceId]) -> Void
    let onClose: () -> Void

    private let rowHeight: CGFloat = 34
    private let rowSpacing: CGFloat = 4
    private let listCoordinateSpace = "OrderListSpace"

    private var displayedItems: [ServiceOrderItem] {
        let baseOrder = dragSession.draggingService != nil && !dragSession.originalOrder.isEmpty
            ? dragSession.originalOrder
            : viewModel.serviceOrder
        let itemMap = Dictionary(uniqueKeysWithValues: viewModel.orderItems.map { ($0.service, $0) })
        return baseOrder.compactMap { itemMap[$0] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("自定义排序")
                    .font(MonoPalette.appFont(size: 12.0, weight: .semibold))
                    .foregroundColor(MonoPalette.textPrimary)
                Spacer()
                Button(action: {
                    dragSession.cancel()
                    onClose()
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(MonoPalette.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)

            VStack(spacing: rowSpacing) {
                ForEach(Array(displayedItems.enumerated()), id: \.element.id) { index, item in
                    let isDragging = dragSession.draggingService == item.service
                    let nonDraggedShift: CGFloat = {
                        guard dragSession.draggingService != nil, !isDragging else { return 0 }
                        return CGFloat(OrderDragCalculator.nonDraggedRowDisplacement(
                            rowIndex: index,
                            startIndex: dragSession.startIndex,
                            targetSlot: dragSession.targetSlot,
                            rowHeight: Double(rowHeight),
                            rowSpacing: Double(rowSpacing)
                        ))
                    }()
                    let rowOffsetY: CGFloat = isDragging ? dragSession.draggedOffsetY : nonDraggedShift

                    HStack(spacing: 9) {
                        DragHandleDots()
                        Text(item.displayName)
                            .font(MonoPalette.appFont(size: 11.8, weight: .regular))
                            .foregroundColor(MonoPalette.textPrimary)
                            .opacity(item.isVisible ? 1.0 : 0.45)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .frame(height: rowHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(isDragging ? 0.17 : 0.055))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.white.opacity(isDragging ? 0.30 : 0.10), lineWidth: 0.7)
                            )
                    )
                    .scaleEffect(isDragging ? 1.028 : 1.0)
                    .offset(y: rowOffsetY)
                    .animation((!isDragging && dragSession.draggingService != nil) ? .easeOut(duration: 0.16) : nil, value: dragSession.targetSlot)
                    .zIndex(isDragging ? 10 : 0)
                    .shadow(color: isDragging ? Color.black.opacity(0.45) : .clear, radius: 8, x: 0, y: 3)
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named(listCoordinateSpace))
                            .onChanged { value in
                                if dragSession.isCancelled {
                                    return
                                }
                                dragSession.beginIfNeeded(service: item.service, currentOrder: viewModel.serviceOrder)
                                dragSession.update(
                                    translationY: value.translation.height,
                                    rowHeight: rowHeight,
                                    rowSpacing: rowSpacing
                                )
                            }
                            .onEnded { _ in
                                if let committed = dragSession.finish() {
                                    onCommitOrder(committed)
                                }
                            }
                    )
                }
            }
            .coordinateSpace(name: listCoordinateSpace)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 174)
        .background(ObsidianGlassCardBackground(cornerRadius: 15))
        .padding(24)
    }
}

private struct DragHandleDots: View {
    var body: some View {
        VStack(spacing: 2.2) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 2.2) {
                    Circle().fill(MonoPalette.textMuted).frame(width: 2.1, height: 2.1)
                    Circle().fill(MonoPalette.textMuted).frame(width: 2.1, height: 2.1)
                }
            }
        }
        .opacity(0.75)
    }
}

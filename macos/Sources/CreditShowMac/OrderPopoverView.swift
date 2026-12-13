import CreditShowCore
import SwiftUI

struct OrderCardView: View {
    @ObservedObject var viewModel: MainViewModel
    let onReorder: ([ServiceId]) -> Void
    let onClose: () -> Void

    @State private var draggingService: ServiceId?
    @State private var dragOffsetY: CGFloat = 0

    private let rowHeight: CGFloat = 34
    private let rowSpacing: CGFloat = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("自定义排序")
                    .font(MonoPalette.appFont(size: 12.0, weight: .semibold))
                    .foregroundColor(MonoPalette.textPrimary)
                Spacer()
                Button(action: onClose) {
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
                ForEach(Array(viewModel.orderItems.enumerated()), id: \.element.id) { index, item in
                    let isDragging = draggingService == item.service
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
                    .offset(y: isDragging ? dragOffsetY : 0)
                    .zIndex(isDragging ? 10 : 0)
                    .shadow(color: isDragging ? Color.black.opacity(0.45) : .clear, radius: 8, x: 0, y: 3)
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                draggingService = item.service
                                dragOffsetY = value.translation.height
                                let stride = rowHeight + rowSpacing
                                let deltaSlots = Int((value.translation.height / stride).rounded())
                                let targetIndex = max(0, min(viewModel.orderItems.count - 1, index + deltaSlots))
                                if targetIndex != index {
                                    var updated = viewModel.serviceOrder
                                    if let currentIdx = updated.firstIndex(of: item.service) {
                                        updated.remove(at: currentIdx)
                                        updated.insert(item.service, at: targetIndex)
                                        withAnimation(.easeOut(duration: 0.15)) {
                                            onReorder(updated)
                                        }
                                        dragOffsetY -= CGFloat(targetIndex - currentIdx) * stride
                                    }
                                }
                            }
                            .onEnded { _ in
                                withAnimation(.easeOut(duration: 0.14)) {
                                    draggingService = nil
                                    dragOffsetY = 0
                                }
                            }
                    )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 174)
        .background(ObsidianGlassCardBackground(cornerRadius: 15))
        .padding(12)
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

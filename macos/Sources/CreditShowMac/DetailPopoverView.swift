import AppKit
import CreditShowCore
import SwiftUI

struct DetailCardView: View {
    @ObservedObject var viewModel: MainViewModel
    let onConnectClaude: () -> Void
    let onOpenClaudeUsage: () -> Void
    let onCopyAgyCommand: () -> Void
    let onOpenAgyDocs: () -> Void

    @State private var copiedAgy = false

    var body: some View {
        if let detail = viewModel.activeDetail {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 6) {
                    Text(detail.title)
                        .font(MonoPalette.appFont(size: 12.2, weight: .semibold))
                        .foregroundColor(MonoPalette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let plan = detail.planBadge, !plan.isEmpty {
                        Text(plan)
                            .font(MonoPalette.appFont(size: 9.5, weight: .medium))
                            .foregroundColor(MonoPalette.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(MonoPalette.planBadgeBg)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(MonoPalette.planBadgeBorder, lineWidth: 0.7)
                                    )
                            )
                    }

                    Spacer(minLength: 8)

                    if let badge = detail.statusBadge, !badge.isEmpty {
                        Text(badge)
                            .font(MonoPalette.appFont(size: 10.0, weight: .regular))
                            .foregroundColor(MonoPalette.textMuted)
                            .lineLimit(1)
                    }
                }
                .padding(.bottom, 10)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(detail.windows) { row in
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(alignment: .center, spacing: 12) {
                                Text(row.label)
                                    .font(MonoPalette.appFont(size: 11.4, weight: .regular))
                                    .foregroundColor(MonoPalette.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 4)

                                Text(row.valueText)
                                    .font(MonoPalette.appFont(size: 12.0, weight: .semibold).monospacedDigit())
                                    .foregroundColor(MonoPalette.swiftUIColor(row.valueColorHex))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .help(row.valueText)
                            }

                            if row.showsBar {
                                QuotaProgressBarView(layer: row.bar)
                                    .padding(.top, 5.5)
                            }

                            if let reset = row.resetText, !reset.isEmpty {
                                Text(reset)
                                    .font(MonoPalette.appFont(size: 10.0, weight: .regular))
                                    .foregroundColor(MonoPalette.textSecondary.opacity(0.80))
                                    .padding(.top, 4.5)
                            }
                        }
                    }
                }

                if let statusDetail = detail.statusDetail, !statusDetail.isEmpty {
                    Text(statusDetail)
                        .font(MonoPalette.appFont(size: 10.8, weight: .regular))
                        .foregroundColor(MonoPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }

                if detail.isClaude {
                    HStack(spacing: 12) {
                        if detail.canConnectClaude {
                            GlassLinkButton(title: "接入状态栏", action: onConnectClaude)
                        }
                        GlassLinkButton(title: "打开用量页", action: onOpenClaudeUsage)
                    }
                    .padding(.top, 8)
                }

                if detail.canInstallAntigravityCli {
                    HStack(spacing: 12) {
                        GlassLinkButton(title: copiedAgy ? "已复制" : "复制安装命令") {
                            onCopyAgyCommand()
                            copiedAgy = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                copiedAgy = false
                            }
                        }
                        GlassLinkButton(title: "安装说明", action: onOpenAgyDocs)
                    }
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minWidth: 232, maxWidth: 300, alignment: .leading)
            .background(ObsidianGlassCardBackground(cornerRadius: 15))
            .padding(24)
        }
    }
}

struct GlassLinkButton: View {
    let title: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(MonoPalette.appFont(size: 11.2, weight: .medium))
                .foregroundColor(hovering ? Color.white : MonoPalette.textPrimary)
                .underline(true, color: MonoPalette.textPrimary.opacity(hovering ? 0.9 : 0.45))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct ObsidianGlassCardBackground: View {
    let cornerRadius: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(MonoPalette.popupSurfaceGradient)
            RoundedRectangle(cornerRadius: cornerRadius - 0.8, style: .continuous)
                .fill(MonoPalette.popupAmbientSheen)
                .allowsHitTesting(false)
            RoundedRectangle(cornerRadius: cornerRadius - 0.8, style: .continuous)
                .strokeBorder(MonoPalette.popupFresnelGradient, lineWidth: 1.05)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(MonoPalette.outerHairline, lineWidth: 0.9)
        }
        .shadow(color: Color.black.opacity(0.50), radius: 14, x: 0, y: 4)
    }
}

final class FloatingGlassPopoverPanel: NSPanel {
    var onEscapeKey: (() -> Void)?
    var onResignKey: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscapeKey?()
            return
        }
        super.keyDown(with: event)
    }
}

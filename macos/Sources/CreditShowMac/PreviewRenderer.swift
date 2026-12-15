import AppKit
import CoreGraphics
import CreditShowCore
import Foundation
import SwiftUI

private final class PreviewFlippedView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
}

private final class PreviewSeparatorView: NSView {
    private let colorHex: UInt32

    init(colorHex: UInt32) {
        self.colorHex = colorHex
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(MonoPalette.cgColor(colorHex))
        ctx.fill(bounds)
    }
}

@MainActor
enum PreviewRenderer {
    private static let renderScale: CGFloat = 2.0
    private static let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
    private static let fixedTimeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current

    static func renderAll(to outputDir: URL) throws -> [String] {
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        var exported: [(name: String, title: String, image: CGImage)] = []

        func record(_ fileName: String, title: String, image: CGImage) throws {
            let url = outputDir.appendingPathComponent(fileName)
            try savePNG(image, to: url)
            exported.append((fileName, title, image))
            let ptW = Int(round(CGFloat(image.width) / renderScale))
            let ptH = Int(round(CGFloat(image.height) / renderScale))
            print("PREVIEW \(fileName) \(image.width)x\(image.height)px (\(ptW)x\(ptH)pt)")
        }

        let normalSnapshots = makeNormalSnapshots()
        let edgeCaseSnapshots = makeEdgeCaseSnapshots()

        // 1. Right-docked vertical floating bar (Light + Dark desktop comparison)
        let normalVM = makeViewModel(
            snapshots: normalSnapshots,
            visible: [.codex, .antigravity, .claude],
            order: [.codex, .antigravity, .claude],
            antigravityPlan: "Pro"
        )
        let dockRightImg = try requireImage(renderDockScene(
            discs: normalVM.discs,
            horizontal: false,
            surfaceState: LiquidSurfaceState(edge: .right, allowWallClip: true, wallAnchor: 1.0, wallTether: 1.0, adhesion: 1.0, shadowElevation: 0.0, specularIntensity: 0.35),
            dockAlignment: .right
        ), label: "dock-right")
        let card01 = try requireImage(composeDualBackdropCard(
            title: "01 · 贴右壁竖排悬浮条（浅色 / 深色桌面）",
            image: dockRightImg,
            canvasPadding: NSEdgeInsets(top: 24, left: 32, bottom: 24, right: 0),
            alignToRightWall: true,
            alignToTopWall: false
        ), label: "01")
        try record("01-dock-right-vertical.png", title: "贴右壁竖排悬浮条", image: card01)

        // 2. Top-docked horizontal floating bar
        let dockTopImg = try requireImage(renderDockScene(
            discs: normalVM.discs,
            horizontal: true,
            surfaceState: LiquidSurfaceState(edge: .top, allowWallClip: true, wallAnchor: 1.0, wallTether: 1.0, adhesion: 1.0, shadowElevation: 0.0, specularIntensity: 0.35),
            dockAlignment: .top
        ), label: "dock-top")
        let card02 = try requireImage(composeDualBackdropCard(
            title: "02 · 贴顶边横排悬浮条（浅色 / 深色桌面）",
            image: dockTopImg,
            canvasPadding: NSEdgeInsets(top: 0, left: 28, bottom: 28, right: 28),
            alignToRightWall: false,
            alignToTopWall: true
        ), label: "02")
        try record("02-dock-top-horizontal.png", title: "贴顶边横排悬浮条", image: card02)

        // 3. Dragging floating orb + metaball wall bridge + special ring states (stale/pending/missing)
        let orbImg = try requireImage(renderDockScene(
            discs: [],
            horizontal: false,
            surfaceState: LiquidSurfaceState(edge: .none, allowWallClip: false, wallAnchor: 0.0, wallTether: 0.0, adhesion: 0.0, collapse: 1.0, shadowElevation: 1.0),
            overrideSize: CGSize(width: 112, height: 112),
            dockAlignment: .center
        ), label: "orb")

        let bridgedOrbImg = try requireImage(renderDockScene(
            discs: [],
            horizontal: false,
            surfaceState: LiquidSurfaceState(
                edge: .right,
                allowWallClip: false,
                wallAnchor: 0.0,
                wallTether: 0.0,
                bridgeEdge: .right,
                bridgeAmount: 0.88,
                bridgeBulge: 1.0,
                bridgeShear: -2.2,
                wallGap: 14.0,
                adhesion: 0.0,
                collapse: 1.0,
                shadowElevation: 0.65
            ),
            overrideSize: CGSize(width: 112, height: 112),
            dockAlignment: .center
        ), label: "bridged-orb")

        let edgeCaseVM = makeViewModel(
            snapshots: edgeCaseSnapshots,
            visible: [.codex, .antigravity, .claude],
            order: [.codex, .antigravity, .claude],
            antigravityPlan: nil
        )
        let specialDockImg = try requireImage(renderDockScene(
            discs: edgeCaseVM.discs,
            horizontal: false,
            surfaceState: LiquidSurfaceState(edge: .right, allowWallClip: true, wallAnchor: 1.0, wallTether: 1.0, adhesion: 1.0, shadowElevation: 0.0),
            dockAlignment: .right
        ), label: "special-dock")

        let card03 = try requireImage(composeTripleStateCard(
            title: "03 · 液态拖拽球 / 靠近吸附桥接 / 过期·待重置·未配置状态",
            items: [
                ("自由拖拽球", orbImg, false),
                ("贴壁桥接态", bridgedOrbImg, true),
                ("过期 / 待重置 / 未接入", specialDockImg, true)
            ]
        ), label: "03")
        try record("03-dock-drag-and-edge-states.png", title: "液态形态与异常态", image: card03)

        // 4. Codex detail popover
        normalVM.selectDetail(normalVM.discs.first)
        let detailCodexRaw = try requireImage(renderSwiftUI(
            DetailCardView(
                viewModel: normalVM,
                onConnectClaude: {},
                onOpenClaudeUsage: {},
                onCopyAgyCommand: {},
                onOpenAgyDocs: {}
            )
        ), label: "detail-codex")
        let card04 = try requireImage(composeSingleCardPreview(
            title: "04 · Codex 详情浮窗",
            image: detailCodexRaw,
            darkBackdrop: false
        ), label: "04")
        try record("04-detail-codex.png", title: "Codex 详情浮窗", image: card04)

        // 5. Claude unconfigured detail popover
        let claudeUnconfVM = makeViewModel(
            snapshots: [makeClaudeUnconfiguredSnapshot()],
            visible: [.claude],
            order: [.codex, .antigravity, .claude],
            antigravityPlan: nil
        )
        claudeUnconfVM.selectDetail(claudeUnconfVM.discs.first)
        let detailClaudeRaw = try requireImage(renderSwiftUI(
            DetailCardView(
                viewModel: claudeUnconfVM,
                onConnectClaude: {},
                onOpenClaudeUsage: {},
                onCopyAgyCommand: {},
                onOpenAgyDocs: {}
            )
        ), label: "detail-claude")
        let card05 = try requireImage(composeSingleCardPreview(
            title: "05 · Claude 未接入状态详情",
            image: detailClaudeRaw,
            darkBackdrop: true
        ), label: "05")
        try record("05-detail-claude-unconfigured.png", title: "Claude 未接入详情", image: card05)

        // 6. Antigravity missing CLI detail popover
        let agyMissingVM = makeViewModel(
            snapshots: [makeAntigravityMissingSnapshot()],
            visible: [.antigravity],
            order: [.codex, .antigravity, .claude],
            antigravityPlan: nil
        )
        agyMissingVM.selectDetail(agyMissingVM.discs.first)
        let detailAgyRaw = try requireImage(renderSwiftUI(
            DetailCardView(
                viewModel: agyMissingVM,
                onConnectClaude: {},
                onOpenClaudeUsage: {},
                onCopyAgyCommand: {},
                onOpenAgyDocs: {}
            )
        ), label: "detail-agy")
        let card06 = try requireImage(composeSingleCardPreview(
            title: "06 · Antigravity 未安装 CLI 详情",
            image: detailAgyRaw,
            darkBackdrop: false
        ), label: "06")
        try record("06-detail-antigravity-missing.png", title: "Antigravity 未安装详情", image: card06)

        // 7. Order popover (with 2 visible + 1 hidden to inspect opacity)
        let orderVM = makeViewModel(
            snapshots: normalSnapshots,
            visible: [.codex, .antigravity],
            order: [.codex, .antigravity, .claude],
            antigravityPlan: "Pro"
        )
        let orderDragSession = OrderDragSession()
        let orderRaw = try requireImage(renderSwiftUI(
            OrderCardView(
                viewModel: orderVM,
                dragSession: orderDragSession,
                onCommitOrder: { _ in },
                onClose: {}
            )
        ), label: "order-popover")
        let card07 = try requireImage(composeSingleCardPreview(
            title: "07 · 自定义排序浮窗（含可见与隐藏态）",
            image: orderRaw,
            darkBackdrop: true
        ), label: "07")
        try record("07-order-popover.png", title: "自定义排序浮窗", image: card07)

        // 8. Update dialog (manual release-page download: Beta -> Stable & Light/Dark comparison)
        let sampleRelease = ReleaseUpdateInfo(
            tagName: "v1.1.0",
            version: "1.1.0",
            title: "v1.1.0",
            releaseNotes: "• 新增原生 macOS Universal（Apple Silicon + Intel）客户端与系统应用图标\n• 优化悬浮条贴边吸附、拖拽排序手感与多屏定位\n• macOS 端当前采用手动安装模式，请前往 GitHub 发布页下载替换",
            releasePageUrl: AppUpdater.latestReleaseWebUrl,
            downloadUrl: "https://github.com/Syenzzz/CreditShow/releases/download/v1.1.0/CreditShow-v1.1.0-macos-universal.zip",
            assetName: "CreditShow-v1.1.0-macos-universal.zip",
            assetSizeBytes: 2_845_696,
            expectedSha256: nil,
            publishedAtUtc: fixedNow
        )
        let updateBetaVM = UpdateWindowViewModel(currentVersion: "1.1.0-beta.1", release: sampleRelease)
        let updateBetaRaw = try requireImage(renderSwiftUI(
            UpdateDialogView(vm: updateBetaVM, onSkip: {}, onOpenRelease: {}, onClose: {}, embedsScrollView: false)
        ), label: "update-beta")

        let updateStableVM = UpdateWindowViewModel(currentVersion: "1.0.3", release: sampleRelease)
        let updateStableRaw = try requireImage(renderSwiftUI(
            UpdateDialogView(vm: updateStableVM, onSkip: {}, onOpenRelease: {}, onClose: {}, embedsScrollView: false)
        ), label: "update-stable")

        let card08 = try requireImage(composeSideBySideCards(
            title: "08 · 手动更新弹窗（前往发布页下载 · 浅色 / 深色背景）",
            left: updateBetaRaw,
            leftLabel: "浅色背景 · Beta → 正式版",
            right: updateStableRaw,
            rightLabel: "深色背景 · 正式版更新"
        ), label: "08")
        try record("08-update-dialog.png", title: "手动更新弹窗", image: card08)

        // 9. Menu bar icon matrix (Light & Dark menu bar, 1x & 4x)
        let card09 = try requireImage(composeMenuBarShowcase(), label: "09")
        try record("09-menubar-icons.png", title: "菜单栏双环图标对比", image: card09)

        // 0. Overview contact sheet combining key cards
        let sheet = try requireImage(composeOverviewSheet(cards: exported), label: "overview")
        let overviewURL = outputDir.appendingPathComponent("00-overview-sheet.png")
        try savePNG(sheet, to: overviewURL)
        print("PREVIEW 00-overview-sheet.png \(sheet.width)x\(sheet.height)px")

        return ["00-overview-sheet.png"] + exported.map { $0.name }
    }

    // MARK: - App Icon (.iconset) Generation (P1-5)

    @discardableResult
    static func renderAppIconSet(to iconsetDir: URL) throws -> [String] {
        try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

        let specs: [(fileName: String, pointSize: Int, pixelSize: Int)] = [
            ("icon_16x16.png", 16, 16),
            ("icon_16x16@2x.png", 16, 32),
            ("icon_32x32.png", 32, 32),
            ("icon_32x32@2x.png", 32, 64),
            ("icon_128x128.png", 128, 128),
            ("icon_128x128@2x.png", 128, 256),
            ("icon_256x256.png", 256, 256),
            ("icon_256x256@2x.png", 256, 512),
            ("icon_512x512.png", 512, 512),
            ("icon_512x512@2x.png", 512, 1024)
        ]

        var written: [String] = []
        for spec in specs {
            let image = try requireImage(
                renderAppIcon(pixelSize: spec.pixelSize),
                label: spec.fileName
            )
            let url = iconsetDir.appendingPathComponent(spec.fileName)
            try savePNG(image, to: url, pointSize: CGFloat(spec.pointSize))
            written.append(spec.fileName)
        }
        return written
    }

    private static func renderAppIcon(pixelSize: Int) -> CGImage? {
        guard pixelSize > 0,
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }

        let designSize: CGFloat = 1024.0
        let scale = CGFloat(pixelSize) / designSize

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(pixelSize))
        ctx.scaleBy(x: scale, y: -scale)

        // Standard macOS squircle proportion (~82% of canvas with safe margin for shadow)
        let isTiny = pixelSize <= 16
        let isSmall = pixelSize <= 32
        let tileSide: CGFloat = isSmall ? 856.0 : 836.0
        let centerY: CGFloat = isSmall ? 512.0 : 504.0
        let tileRect = CGRect(
            x: (designSize - tileSide) * 0.5,
            y: centerY - tileSide * 0.5,
            width: tileSide,
            height: tileSide
        )
        let squircle = makeSquirclePath(in: tileRect, exponent: 4.8)

        // 1. Soft exterior drop shadow (kept cleanly inside 1024x1024 bounds)
        if !isTiny {
            let shadowLayers: [(offsetY: CGFloat, lineWidth: CGFloat, alpha: CGFloat)] = [
                (22.0, 62.0, 0.035),
                (18.0, 44.0, 0.065),
                (14.0, 28.0, 0.105),
                (10.0, 14.0, 0.155),
                (6.0, 5.0, 0.210)
            ]
            ctx.saveGState()
            let outsideClip = CGMutablePath()
            outsideClip.addRect(CGRect(x: 0, y: 0, width: designSize, height: designSize))
            outsideClip.addPath(squircle)
            ctx.addPath(outsideClip)
            ctx.clip(using: .evenOdd)
            ctx.setLineJoin(.round)
            for layer in shadowLayers {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: layer.offsetY)
                ctx.addPath(squircle)
                ctx.setStrokeColor(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: layer.alpha).cgColor)
                ctx.setLineWidth(layer.lineWidth)
                ctx.strokePath()
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }

        // 2. Obsidian liquid glass squircle base
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()

        drawIconLinearGradient(
            ctx: ctx,
            colorSpace: cs,
            rect: tileRect,
            startNorm: CGPoint(x: 0.08, y: 0.02),
            endNorm: CGPoint(x: 0.92, y: 0.98),
            stops: [
                (0.00, MonoPalette.cgColor(0xFF1F232D)),
                (0.42, MonoPalette.cgColor(0xFF11141B)),
                (0.82, MonoPalette.cgColor(0xFF0A0C10)),
                (1.00, MonoPalette.cgColor(0xFF151923))
            ]
        )

        // Ambient crown highlight & soft bottom bounce matching LiquidGlassView
        drawIconRadialGradient(
            ctx: ctx,
            colorSpace: cs,
            center: CGPoint(x: tileRect.minX + tileRect.width * 0.28, y: tileRect.minY + tileRect.height * 0.10),
            radius: tileRect.width * 0.78,
            stops: [
                (0.00, MonoPalette.cgColor(0x32FFFFFF)),
                (0.48, MonoPalette.cgColor(0x10E8EDF5)),
                (1.00, MonoPalette.cgColor(0x00FFFFFF))
            ]
        )
        drawIconRadialGradient(
            ctx: ctx,
            colorSpace: cs,
            center: CGPoint(x: tileRect.minX + tileRect.width * 0.74, y: tileRect.minY + tileRect.height * 0.92),
            radius: tileRect.width * 0.68,
            stops: [
                (0.00, MonoPalette.cgColor(0x1AE2E8F2)),
                (0.55, MonoPalette.cgColor(0x06D8DFEB)),
                (1.00, MonoPalette.cgColor(0x00FFFFFF))
            ]
        )

        // Subtle inner refractive lip (skipped at 16px to preserve crisp edge)
        if !isTiny {
            strokeIconPathWithLinearGradient(
                ctx: ctx,
                colorSpace: cs,
                path: squircle,
                lineWidth: 22.0,
                lineCap: .round,
                lineJoin: .round,
                bounds: tileRect,
                startNorm: CGPoint(x: 0.12, y: 0.0),
                endNorm: CGPoint(x: 0.88, y: 1.0),
                stops: [
                    (0.00, MonoPalette.cgColor(0x22FFFFFF)),
                    (0.48, MonoPalette.cgColor(0x06E6ECF6)),
                    (1.00, MonoPalette.cgColor(0x14EEF2FA))
                ]
            )
        }

        // Crisp Fresnel rim
        let rimWidth = min(36.0, max(6.0, 0.65 / scale))
        strokeIconPathWithLinearGradient(
            ctx: ctx,
            colorSpace: cs,
            path: squircle,
            lineWidth: rimWidth,
            lineCap: .round,
            lineJoin: .round,
            bounds: tileRect,
            startNorm: CGPoint(x: 0.12, y: 0.0),
            endNorm: CGPoint(x: 0.88, y: 1.0),
            stops: [
                (0.00, MonoPalette.cgColor(0x78FFFFFF)),
                (0.45, MonoPalette.cgColor(0x22E2E8F2)),
                (0.88, MonoPalette.cgColor(0x46ECF0F8)),
                (1.00, MonoPalette.cgColor(0x5EFFFFFF))
            ]
        )

        // 3. Concentric dual-ring quota emblem (optical boost for 16px/32px legibility)
        let center = CGPoint(x: tileRect.midX, y: tileRect.midY)
        let strokeBoost: CGFloat = isTiny ? 1.44 : (isSmall ? 1.24 : (pixelSize <= 64 ? 1.08 : 1.0))
        let outerRadius: CGFloat = 264.0
        let innerRadius: CGFloat = 148.0
        let outerThickness: CGFloat = 54.0 * strokeBoost
        let innerThickness: CGFloat = 44.0 * strokeBoost
        let coreRadius: CGFloat = isTiny ? 44.0 : (isSmall ? 42.0 : 38.0)

        let outerTrackHex: UInt32 = isSmall ? 0x3AFFFFFF : 0x2AFFFFFF
        let innerTrackHex: UInt32 = isSmall ? 0x2CFFFFFF : 0x1EFFFFFF

        // Outer ring track + 78% bright silver-white arc
        drawAppIconRing(
            ctx: ctx,
            colorSpace: cs,
            center: center,
            radius: outerRadius,
            thickness: outerThickness,
            fraction: 0.78,
            trackColor: MonoPalette.cgColor(outerTrackHex),
            arcStops: [
                (0.00, MonoPalette.cgColor(0xFFF9FBFE)),
                (0.55, MonoPalette.cgColor(0xFFEAEEF5)),
                (1.00, MonoPalette.cgColor(0xFFD7DEE9))
            ],
            glowAlpha: isSmall ? 0.0 : 0.14
        )

        // Inner ring track + 62% cool steel-silver arc
        drawAppIconRing(
            ctx: ctx,
            colorSpace: cs,
            center: center,
            radius: innerRadius,
            thickness: innerThickness,
            fraction: 0.62,
            trackColor: MonoPalette.cgColor(innerTrackHex),
            arcStops: [
                (0.00, MonoPalette.cgColor(0xFFC2CAD8)),
                (0.55, MonoPalette.cgColor(0xFFA0AAB9)),
                (1.00, MonoPalette.cgColor(0xFF8A94A4))
            ],
            glowAlpha: isSmall ? 0.0 : 0.08
        )

        // Center concentric core dot
        let coreRect = CGRect(
            x: center.x - coreRadius,
            y: center.y - coreRadius,
            width: coreRadius * 2.0,
            height: coreRadius * 2.0
        )
        ctx.saveGState()
        ctx.addEllipse(in: coreRect)
        ctx.clip()
        drawIconRadialGradient(
            ctx: ctx,
            colorSpace: cs,
            center: CGPoint(x: center.x - coreRadius * 0.25, y: center.y - coreRadius * 0.28),
            radius: coreRadius * 1.45,
            stops: [
                (0.00, MonoPalette.cgColor(0xFFFFFFFF)),
                (0.62, MonoPalette.cgColor(0xFFE6EBF3)),
                (1.00, MonoPalette.cgColor(0xFFB8C1CF))
            ]
        )
        ctx.restoreGState()

        ctx.restoreGState()

        // 4. Crisp outer dark hairline for contrast on light Finder/Dock backgrounds
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.setStrokeColor(MonoPalette.cgColor(0xA0000000))
        ctx.setLineWidth(min(26.0, max(2.2, 0.45 / scale)))
        ctx.strokePath()
        ctx.restoreGState()

        return ctx.makeImage()
    }

    private static func drawAppIconRing(
        ctx: CGContext,
        colorSpace: CGColorSpace,
        center: CGPoint,
        radius: CGFloat,
        thickness: CGFloat,
        fraction: Double,
        trackColor: CGColor,
        arcStops: [(CGFloat, CGColor)],
        glowAlpha: CGFloat
    ) {
        let ringRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2.0, height: radius * 2.0)

        // Track circle
        ctx.saveGState()
        ctx.setStrokeColor(trackColor)
        ctx.setLineWidth(thickness)
        ctx.strokeEllipse(in: ringRect)
        ctx.restoreGState()

        let clamped = QuotaMath.clamp(fraction, min: 0.0, max: 1.0)
        guard clamped > 0.0 else { return }

        let startAngle = -CGFloat.pi * 0.5
        let sweep = CGFloat(clamped * 2.0 * Double.pi)
        let arcPath = CGMutablePath()
        arcPath.addArc(
            center: center,
            radius: radius,
            startAngle: startAngle,
            endAngle: startAngle + sweep,
            clockwise: false
        )

        if glowAlpha > 0.001 {
            ctx.saveGState()
            ctx.addPath(arcPath)
            ctx.setLineWidth(thickness * 1.42)
            ctx.setLineCap(.round)
            ctx.setStrokeColor(NSColor(srgbRed: 0.94, green: 0.96, blue: 1.0, alpha: glowAlpha).cgColor)
            ctx.strokePath()
            ctx.restoreGState()
        }

        strokeIconPathWithLinearGradient(
            ctx: ctx,
            colorSpace: colorSpace,
            path: arcPath,
            lineWidth: thickness,
            lineCap: .round,
            lineJoin: .round,
            bounds: ringRect.insetBy(dx: -thickness * 0.5, dy: -thickness * 0.5),
            startNorm: CGPoint(x: 0.15, y: 0.05),
            endNorm: CGPoint(x: 0.85, y: 0.95),
            stops: arcStops
        )
    }

    private static func makeSquirclePath(in rect: CGRect, exponent: Double = 4.8) -> CGPath {
        let path = CGMutablePath()
        let cx = Double(rect.midX)
        let cy = Double(rect.midY)
        let rx = Double(rect.width) * 0.5
        let ry = Double(rect.height) * 0.5
        let power = 2.0 / exponent
        let segments = 160

        for i in 0..<segments {
            let theta = (Double(i) / Double(segments)) * (2.0 * Double.pi)
            let c = cos(theta)
            let s = sin(theta)
            let x = cx + rx * (c < 0 ? -1.0 : 1.0) * pow(abs(c), power)
            let y = cy + ry * (s < 0 ? -1.0 : 1.0) * pow(abs(s), power)
            let pt = CGPoint(x: x, y: y)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.closeSubpath()
        return path
    }

    private static func drawIconLinearGradient(
        ctx: CGContext,
        colorSpace: CGColorSpace,
        rect: CGRect,
        startNorm: CGPoint,
        endNorm: CGPoint,
        stops: [(CGFloat, CGColor)]
    ) {
        let colors = stops.map { $0.1 } as CFArray
        let locations = stops.map { $0.0 }
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else { return }
        let start = CGPoint(x: rect.minX + rect.width * startNorm.x, y: rect.minY + rect.height * startNorm.y)
        let end = CGPoint(x: rect.minX + rect.width * endNorm.x, y: rect.minY + rect.height * endNorm.y)
        ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func drawIconRadialGradient(
        ctx: CGContext,
        colorSpace: CGColorSpace,
        center: CGPoint,
        radius: CGFloat,
        stops: [(CGFloat, CGColor)]
    ) {
        let colors = stops.map { $0.1 } as CFArray
        let locations = stops.map { $0.0 }
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else { return }
        ctx.drawRadialGradient(
            grad,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: max(1, radius),
            options: [.drawsAfterEndLocation]
        )
    }

    private static func strokeIconPathWithLinearGradient(
        ctx: CGContext,
        colorSpace: CGColorSpace,
        path: CGPath,
        lineWidth: CGFloat,
        lineCap: CGLineCap,
        lineJoin: CGLineJoin,
        bounds: CGRect,
        startNorm: CGPoint,
        endNorm: CGPoint,
        stops: [(CGFloat, CGColor)]
    ) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(lineCap)
        ctx.setLineJoin(lineJoin)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        drawIconLinearGradient(
            ctx: ctx,
            colorSpace: colorSpace,
            rect: bounds,
            startNorm: startNorm,
            endNorm: endNorm,
            stops: stops
        )
        ctx.restoreGState()
    }

    // MARK: - Sample Data

    private static func makeViewModel(
        snapshots: [ProviderSnapshot],
        visible: [ServiceId],
        order: [ServiceId],
        antigravityPlan: String?
    ) -> MainViewModel {
        let vm = MainViewModel(
            visibleServices: visible,
            antigravityPlanOverride: antigravityPlan,
            serviceOrder: order,
            clock: { fixedNow },
            timeZoneProvider: { fixedTimeZone }
        )
        vm.updateSnapshots(snapshots)
        return vm
    }

    private static func makeNormalSnapshots() -> [ProviderSnapshot] {
        let codex = ProviderSnapshot(
            service: .codex,
            displayName: "Codex",
            sourceLabel: "Codex App Server",
            state: .ok,
            planLabel: "plus",
            capturedAtUtc: fixedNow,
            lastAttemptAtUtc: fixedNow,
            groups: [
                QuotaGroupSnapshot(
                    id: "default",
                    windows: [
                        QuotaWindowSnapshot(windowKind: .fiveHour, durationMinutes: 300, remainingPercent: 78, resetsAtUtc: fixedNow.addingTimeInterval(2 * 3600 + 25 * 60)),
                        QuotaWindowSnapshot(windowKind: .sevenDay, durationMinutes: 10_080, remainingPercent: 62, resetsAtUtc: fixedNow.addingTimeInterval(3 * 86400 + 5 * 3600))
                    ]
                )
            ]
        )

        let agy = ProviderSnapshot(
            service: .antigravity,
            displayName: "Antigravity",
            sourceLabel: "Antigravity CLI",
            state: .ok,
            capturedAtUtc: fixedNow,
            lastAttemptAtUtc: fixedNow,
            groups: [
                QuotaGroupSnapshot(
                    id: "gemini",
                    name: "Gemini Models",
                    windows: [
                        QuotaWindowSnapshot(windowKind: .fiveHour, durationMinutes: 300, remainingPercent: 44, resetsAtUtc: fixedNow.addingTimeInterval(3 * 3600 + 10 * 60)),
                        QuotaWindowSnapshot(windowKind: .sevenDay, durationMinutes: 10_080, remainingPercent: 86, resetsAtUtc: fixedNow.addingTimeInterval(5 * 86400))
                    ]
                )
            ]
        )

        let claude = ProviderSnapshot(
            service: .claude,
            displayName: "Claude",
            sourceLabel: "Claude StatusLine",
            state: .ok,
            isPassiveEventSource: true,
            planLabel: "Max",
            capturedAtUtc: fixedNow.addingTimeInterval(-180),
            lastAttemptAtUtc: fixedNow,
            groups: [
                QuotaGroupSnapshot(
                    id: "default",
                    windows: [
                        QuotaWindowSnapshot(windowKind: .fiveHour, durationMinutes: 300, remainingPercent: 14, resetsAtUtc: fixedNow.addingTimeInterval(48 * 60)),
                        QuotaWindowSnapshot(windowKind: .sevenDay, durationMinutes: 10_080, remainingPercent: 0, resetsAtUtc: fixedNow.addingTimeInterval(18 * 3600), isExhausted: true)
                    ]
                )
            ]
        )

        return [codex, agy, claude]
    }

    private static func makeEdgeCaseSnapshots() -> [ProviderSnapshot] {
        let codexStale = ProviderSnapshot(
            service: .codex,
            displayName: "Codex",
            sourceLabel: "Codex App Server",
            state: .stale,
            isStale: true,
            planLabel: "plus",
            capturedAtUtc: fixedNow.addingTimeInterval(-3600),
            lastAttemptAtUtc: fixedNow,
            groups: [
                QuotaGroupSnapshot(
                    id: "default",
                    windows: [
                        QuotaWindowSnapshot(windowKind: .fiveHour, durationMinutes: 300, remainingPercent: 64, resetsAtUtc: fixedNow.addingTimeInterval(90 * 60)),
                        QuotaWindowSnapshot(windowKind: .sevenDay, durationMinutes: 10_080, remainingPercent: 48, resetsAtUtc: fixedNow.addingTimeInterval(2 * 86400))
                    ]
                )
            ]
        )

        let agyPending = ProviderSnapshot(
            service: .antigravity,
            displayName: "Antigravity",
            sourceLabel: "Antigravity CLI",
            state: .ok,
            capturedAtUtc: fixedNow.addingTimeInterval(-600),
            lastAttemptAtUtc: fixedNow,
            groups: [
                QuotaGroupSnapshot(
                    id: "gemini",
                    name: "Gemini Models",
                    windows: [
                        QuotaWindowSnapshot(windowKind: .fiveHour, durationMinutes: 300, remainingPercent: 12, resetsAtUtc: fixedNow.addingTimeInterval(-60)),
                        QuotaWindowSnapshot(windowKind: .sevenDay, durationMinutes: 10_080, remainingPercent: 52, resetsAtUtc: fixedNow.addingTimeInterval(4 * 86400))
                    ]
                )
            ]
        )

        return [codexStale, agyPending, makeClaudeUnconfiguredSnapshot()]
    }

    private static func makeClaudeUnconfiguredSnapshot() -> ProviderSnapshot {
        ProviderSnapshot(
            service: .claude,
            displayName: "Claude",
            sourceLabel: "Claude StatusLine",
            state: .notConfigured,
            isPassiveEventSource: true,
            statusBadge: "未接入",
            detailMessage: "点击下方“接入状态栏”自动写入 Claude Code 配置，发起一次对话后即可同步限额。"
        )
    }

    private static func makeAntigravityMissingSnapshot() -> ProviderSnapshot {
        ProviderSnapshot(
            service: .antigravity,
            displayName: "Antigravity",
            sourceLabel: "Antigravity CLI",
            state: .unavailable,
            statusBadge: "未安装",
            detailMessage: "未检测到 agy 命令，请先安装 Antigravity CLI 并登录 Google 账号。"
        )
    }

    // MARK: - Component Rendering

    private enum DockPreviewAlign {
        case right, top, center
    }

    private static func renderDockScene(
        discs: [RingDiscViewModel],
        horizontal: Bool,
        surfaceState: LiquidSurfaceState,
        overrideSize: CGSize? = nil,
        dockAlignment: DockPreviewAlign
    ) -> CGImage? {
        let size = overrideSize ?? computeDockSize(discs: discs, horizontal: horizontal)
        let root = PreviewFlippedView(frame: NSRect(origin: .zero, size: size))

        let glass = LiquidGlassView(frame: root.bounds)
        glass.updateState(surfaceState)
        root.addSubview(glass)

        if !discs.isEmpty {
            let margin = WindowPlacementHelper.shadowMargin
            let padX = horizontal ? 9.0 : 7.0
            let padY = horizontal ? 7.0 : 9.0
            let container = PreviewFlippedView(frame: NSRect(
                x: margin + padX,
                y: margin + padY,
                width: Double(size.width) - (margin + padX) * 2.0,
                height: Double(size.height) - (margin + padY) * 2.0
            ))
            root.addSubview(container)

            var cursor = 0.0
            for disc in discs {
                if disc.showsSeparator {
                    let sep = PreviewSeparatorView(colorHex: 0x24FFFFFF)
                    if horizontal {
                        sep.frame = NSRect(x: cursor + 6.0, y: (Double(container.bounds.height) - 18.0) * 0.5, width: 1.0, height: 18.0)
                    } else {
                        sep.frame = NSRect(x: (Double(container.bounds.width) - 18.0) * 0.5, y: cursor + 6.0, width: 18.0, height: 1.0)
                    }
                    container.addSubview(sep)
                    cursor += 7.0
                }
                cursor += disc.itemGap
                let rv = ConcentricQuotaRingView(disc: disc)
                if horizontal {
                    rv.frame = NSRect(x: cursor, y: (Double(container.bounds.height) - 46.0) * 0.5, width: 46.0, height: 46.0)
                } else {
                    rv.frame = NSRect(x: (Double(container.bounds.width) - 46.0) * 0.5, y: cursor, width: 46.0, height: 46.0)
                }
                container.addSubview(rv)
                cursor += 46.0
            }
        }

        _ = dockAlignment
        return renderAppKitView(root)
    }

    private static func computeDockSize(discs: [RingDiscViewModel], horizontal: Bool) -> CGSize {
        let margin2 = WindowPlacementHelper.shadowMargin * 2.0
        var span = 0.0
        for disc in discs {
            if disc.showsSeparator { span += 7.0 }
            span += disc.itemGap
            span += 46.0
        }
        let majorBody = span > 0 ? 18.0 + span : 64.0
        let minorBody = WindowPlacementHelper.dockCardWidth
        return horizontal
            ? CGSize(width: majorBody + margin2, height: minorBody + margin2)
            : CGSize(width: minorBody + margin2, height: majorBody + margin2)
    }

    private static func renderAppKitView(_ view: NSView) -> CGImage? {
        renderCanvas(size: view.bounds.size) { ctx, _ in
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            drawViewTree(view, in: nsCtx)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func drawViewTree(_ view: NSView, in nsCtx: NSGraphicsContext) {
        guard !view.isHidden else { return }
        let cg = nsCtx.cgContext
        cg.saveGState()
        cg.translateBy(x: view.frame.origin.x, y: view.frame.origin.y)
        view.draw(view.bounds)
        for sub in view.subviews {
            drawViewTree(sub, in: nsCtx)
        }
        cg.restoreGState()
    }

    private static func renderSwiftUI<V: View>(_ view: V) -> CGImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = renderScale
        return renderer.cgImage
    }

    // MARK: - Composition Helpers

    private static func composeDualBackdropCard(
        title: String,
        image: CGImage,
        canvasPadding: NSEdgeInsets,
        alignToRightWall: Bool,
        alignToTopWall: Bool
    ) -> CGImage? {
        let imgW = CGFloat(image.width) / renderScale
        let imgH = CGFloat(image.height) / renderScale
        let headerH: CGFloat = 38
        let gap: CGFloat = 14
        let outerPad: CGFloat = 16

        let paneW = max(210, imgW + canvasPadding.left + canvasPadding.right)
        let paneH = max(140, imgH + canvasPadding.top + canvasPadding.bottom)
        let totalW = outerPad * 2 + paneW * 2 + gap
        let totalH = outerPad * 2 + headerH + paneH

        return renderCanvas(size: CGSize(width: totalW, height: totalH)) { ctx, rect in
            drawCardFrameBackground(ctx: ctx, rect: rect, title: title)

            let leftPane = CGRect(x: outerPad, y: outerPad + headerH, width: paneW, height: paneH)
            let rightPane = CGRect(x: outerPad + paneW + gap, y: outerPad + headerH, width: paneW, height: paneH)

            drawWallpaperPane(ctx: ctx, rect: leftPane, dark: false, label: "浅色桌面", labelAtBottom: alignToTopWall)
            drawWallpaperPane(ctx: ctx, rect: rightPane, dark: true, label: "深色桌面", labelAtBottom: alignToTopWall)

            for pane in [leftPane, rightPane] {
                let x: CGFloat
                if alignToRightWall {
                    x = pane.maxX - imgW + CGFloat(WindowPlacementHelper.shadowMargin)
                } else {
                    x = pane.midX - imgW * 0.5
                }
                let y: CGFloat
                if alignToTopWall {
                    y = pane.minY - CGFloat(WindowPlacementHelper.shadowMargin)
                } else {
                    y = pane.midY - imgH * 0.5
                }
                ctx.saveGState()
                let clipPath = CGPath(roundedRect: pane, cornerWidth: 12, cornerHeight: 12, transform: nil)
                ctx.addPath(clipPath)
                ctx.clip()
                drawCGImageTopLeft(image, in: CGRect(x: x, y: y, width: imgW, height: imgH), ctx: ctx)
                ctx.restoreGState()
            }
        }
    }

    private static func composeTripleStateCard(
        title: String,
        items: [(label: String, image: CGImage, snapRight: Bool)]
    ) -> CGImage? {
        let headerH: CGFloat = 38
        let outerPad: CGFloat = 16
        let gap: CGFloat = 14
        let paneW: CGFloat = 186
        let paneH: CGFloat = 248
        let totalW = outerPad * 2 + paneW * CGFloat(items.count) + gap * CGFloat(items.count - 1)
        let totalH = outerPad * 2 + headerH + paneH

        return renderCanvas(size: CGSize(width: totalW, height: totalH)) { ctx, rect in
            drawCardFrameBackground(ctx: ctx, rect: rect, title: title)

            for (idx, item) in items.enumerated() {
                let pane = CGRect(
                    x: outerPad + CGFloat(idx) * (paneW + gap),
                    y: outerPad + headerH,
                    width: paneW,
                    height: paneH
                )
                drawWallpaperPane(ctx: ctx, rect: pane, dark: idx == 1, label: item.label)
                let imgW = CGFloat(item.image.width) / renderScale
                let imgH = CGFloat(item.image.height) / renderScale
                let drawX: CGFloat = item.snapRight
                    ? (pane.maxX - imgW + CGFloat(WindowPlacementHelper.shadowMargin))
                    : (pane.midX - imgW * 0.5)
                let drawY: CGFloat = pane.midY - imgH * 0.5 + 8

                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: pane, cornerWidth: 12, cornerHeight: 12, transform: nil))
                ctx.clip()
                drawCGImageTopLeft(item.image, in: CGRect(x: drawX, y: drawY, width: imgW, height: imgH), ctx: ctx)
                ctx.restoreGState()
            }
        }
    }

    private static func composeSingleCardPreview(
        title: String,
        image: CGImage,
        darkBackdrop: Bool
    ) -> CGImage? {
        let imgW = CGFloat(image.width) / renderScale
        let imgH = CGFloat(image.height) / renderScale
        let headerH: CGFloat = 38
        let outerPad: CGFloat = 16
        let panePad: CGFloat = 22
        let paneW = max(320, imgW + panePad * 2)
        let paneH = imgH + panePad * 2
        let totalW = outerPad * 2 + paneW
        let totalH = outerPad * 2 + headerH + paneH

        return renderCanvas(size: CGSize(width: totalW, height: totalH)) { ctx, rect in
            drawCardFrameBackground(ctx: ctx, rect: rect, title: title)
            let pane = CGRect(x: outerPad, y: outerPad + headerH, width: paneW, height: paneH)
            drawWallpaperPane(ctx: ctx, rect: pane, dark: darkBackdrop, label: darkBackdrop ? "深色背景" : "浅色背景")
            drawCGImageTopLeft(
                image,
                in: CGRect(x: pane.midX - imgW * 0.5, y: pane.midY - imgH * 0.5, width: imgW, height: imgH),
                ctx: ctx
            )
        }
    }

    private static func composeSideBySideCards(
        title: String,
        left: CGImage,
        leftLabel: String,
        right: CGImage,
        rightLabel: String
    ) -> CGImage? {
        let lw = CGFloat(left.width) / renderScale
        let lh = CGFloat(left.height) / renderScale
        let rw = CGFloat(right.width) / renderScale
        let rh = CGFloat(right.height) / renderScale

        let headerH: CGFloat = 38
        let outerPad: CGFloat = 16
        let gap: CGFloat = 14
        let panePad: CGFloat = 18
        let paneW = max(lw, rw) + panePad * 2
        let paneH = max(lh, rh) + panePad * 2 + 12
        let totalW = outerPad * 2 + paneW * 2 + gap
        let totalH = outerPad * 2 + headerH + paneH

        return renderCanvas(size: CGSize(width: totalW, height: totalH)) { ctx, rect in
            drawCardFrameBackground(ctx: ctx, rect: rect, title: title)
            let leftPane = CGRect(x: outerPad, y: outerPad + headerH, width: paneW, height: paneH)
            let rightPane = CGRect(x: outerPad + paneW + gap, y: outerPad + headerH, width: paneW, height: paneH)
            drawWallpaperPane(ctx: ctx, rect: leftPane, dark: false, label: leftLabel)
            drawWallpaperPane(ctx: ctx, rect: rightPane, dark: true, label: rightLabel)

            drawCGImageTopLeft(left, in: CGRect(x: leftPane.midX - lw * 0.5, y: leftPane.midY - lh * 0.5 + 8, width: lw, height: lh), ctx: ctx)
            drawCGImageTopLeft(right, in: CGRect(x: rightPane.midX - rw * 0.5, y: rightPane.midY - rh * 0.5 + 8, width: rw, height: rh), ctx: ctx)
        }
    }

    private static func composeMenuBarShowcase() -> CGImage? {
        let summaries: [(label: String, summary: TrayRingSummary)] = [
            ("充裕 82% / 64%", TrayRingSummary(minRemainingFraction: 0.64, minFiveHourFraction: 0.82, minSevenDayFraction: 0.64, severity: .value, tooltipText: "")),
            ("告警 14% / 0%", TrayRingSummary(minRemainingFraction: 0.0, minFiveHourFraction: 0.14, minSevenDayFraction: 0.0, severity: .value, tooltipText: "")),
            ("无数据态", TrayRingSummary(minRemainingFraction: nil, minFiveHourFraction: nil, minSevenDayFraction: nil, severity: .noData, tooltipText: ""))
        ]

        let headerH: CGFloat = 38
        let outerPad: CGFloat = 16
        let rowH: CGFloat = 112
        let gap: CGFloat = 12
        let totalW: CGFloat = 560
        let totalH = outerPad * 2 + headerH + rowH * 2 + gap

        return renderCanvas(size: CGSize(width: totalW, height: totalH)) { ctx, rect in
            drawCardFrameBackground(ctx: ctx, rect: rect, title: "09 · 菜单栏双环图标（浅色 / 深色菜单栏，1x 原尺寸 + 4x 放大）")

            let configs: [(isLight: Bool, title: String, y: CGFloat)] = [
                (true, "浅色菜单栏 (Aqua)", outerPad + headerH),
                (false, "深色菜单栏 (Dark Aqua)", outerPad + headerH + rowH + gap)
            ]

            for cfg in configs {
                let rowRect = CGRect(x: outerPad, y: cfg.y, width: totalW - outerPad * 2, height: rowH)
                let bgHex: UInt32 = cfg.isLight ? 0xFFE6EBF2 : 0xFF1A1D24
                let barHex: UInt32 = cfg.isLight ? 0xFFF4F6FA : 0xFF262A34
                let textHex: UInt32 = cfg.isLight ? 0xFF222730 : 0xFFE2E6EE

                let rPath = CGPath(roundedRect: rowRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
                ctx.saveGState()
                ctx.addPath(rPath)
                ctx.setFillColor(MonoPalette.cgColor(bgHex))
                ctx.fillPath()
                ctx.restoreGState()

                drawText(cfg.title, at: CGPoint(x: rowRect.minX + 14, y: rowRect.minY + 10), size: 11.5, weight: .semibold, colorHex: textHex, ctx: ctx)

                let colW = (rowRect.width - 28) / CGFloat(summaries.count)
                for (i, entry) in summaries.enumerated() {
                    let colX = rowRect.minX + 14 + CGFloat(i) * colW
                    let img = StatusBarController.renderStatusBarImage(summary: entry.summary, isLightMenuBar: cfg.isLight)
                    guard let cg = rasterizeNSImage(img, scale: 4.0) else { continue }

                    // Simulated 24pt menu bar strip showing 1x real size
                    let strip = CGRect(x: colX, y: rowRect.minY + 34, width: 46, height: 24)
                    ctx.saveGState()
                    ctx.addPath(CGPath(roundedRect: strip, cornerWidth: 6, cornerHeight: 6, transform: nil))
                    ctx.setFillColor(MonoPalette.cgColor(barHex))
                    ctx.fillPath()
                    ctx.restoreGState()
                    drawCGImageTopLeft(cg, in: CGRect(x: strip.midX - 9, y: strip.midY - 9, width: 18, height: 18), ctx: ctx)

                    // 4x magnified view beside it
                    let magBox = CGRect(x: colX + 56, y: rowRect.minY + 26, width: 64, height: 64)
                    ctx.saveGState()
                    ctx.addPath(CGPath(roundedRect: magBox, cornerWidth: 10, cornerHeight: 10, transform: nil))
                    ctx.setFillColor(MonoPalette.cgColor(barHex))
                    ctx.fillPath()
                    ctx.restoreGState()
                    drawCGImageTopLeft(cg, in: CGRect(x: magBox.midX - 27, y: magBox.midY - 27, width: 54, height: 54), ctx: ctx)

                    drawText(entry.label, at: CGPoint(x: colX, y: rowRect.minY + 92), size: 10.2, weight: .regular, colorHex: textHex, ctx: ctx)
                }
            }
        }
    }

    private static func composeOverviewSheet(cards: [(name: String, title: String, image: CGImage)]) -> CGImage? {
        let pad: CGFloat = 24
        let gap: CGFloat = 18
        let titleH: CGFloat = 42
        let colCount = 2
        let targetColW: CGFloat = 560

        var colHeights: [CGFloat] = Array(repeating: pad + titleH, count: colCount)
        var placements: [(rect: CGRect, image: CGImage)] = []

        for card in cards {
            let iw = CGFloat(card.image.width) / renderScale
            let ih = CGFloat(card.image.height) / renderScale
            let scale = min(1.0, targetColW / max(1, iw))
            let dw = iw * scale
            let dh = ih * scale

            let colIdx = colHeights[0] <= colHeights[1] ? 0 : 1
            let x = pad + CGFloat(colIdx) * (targetColW + gap) + (targetColW - dw) * 0.5
            let y = colHeights[colIdx]
            placements.append((CGRect(x: x, y: y, width: dw, height: dh), card.image))
            colHeights[colIdx] = y + dh + gap
        }

        let totalW = pad * 2 + targetColW * CGFloat(colCount) + gap
        let totalH = max(colHeights[0], colHeights[1]) + pad - gap

        return renderCanvas(size: CGSize(width: totalW, height: totalH)) { ctx, rect in
            ctx.setFillColor(MonoPalette.cgColor(0xFF0D0F14))
            ctx.fill(rect)
            drawText(
                "CreditShow · macOS 原生界面自动渲染验收总览（2x Retina）",
                at: CGPoint(x: pad, y: pad + 4),
                size: 16,
                weight: .semibold,
                colorHex: 0xFFF0F3F8,
                ctx: ctx
            )
            for item in placements {
                drawCGImageTopLeft(item.image, in: item.rect, ctx: ctx)
            }
        }
    }

    // MARK: - Low-level Drawing & Export

    private static func renderCanvas(size: CGSize, draw: (CGContext, CGRect) -> Void) -> CGImage? {
        let pxW = max(1, Int(round(size.width * renderScale)))
        let pxH = max(1, Int(round(size.height * renderScale)))
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: renderScale, y: renderScale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)

        draw(ctx, CGRect(origin: .zero, size: size))
        return ctx.makeImage()
    }

    private static func drawCardFrameBackground(ctx: CGContext, rect: CGRect, title: String) {
        let outer = CGPath(roundedRect: rect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        ctx.saveGState()
        ctx.addPath(outer)
        ctx.setFillColor(MonoPalette.cgColor(0xFF151820))
        ctx.fillPath()
        ctx.addPath(outer)
        ctx.setStrokeColor(MonoPalette.cgColor(0x1EFFFFFF))
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        drawText(title, at: CGPoint(x: 18, y: 17), size: 12.5, weight: .semibold, colorHex: 0xFFE8ECF4, ctx: ctx)
    }

    private static func drawWallpaperPane(ctx: CGContext, rect: CGRect, dark: Bool, label: String, labelAtBottom: Bool = false) {
        let path = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let colors: [CGColor] = dark
            ? [MonoPalette.cgColor(0xFF202736), MonoPalette.cgColor(0xFF121620), MonoPalette.cgColor(0xFF0B0E15)]
            : [MonoPalette.cgColor(0xFFDCE5F2), MonoPalette.cgColor(0xFFC5D3E6), MonoPalette.cgColor(0xFFB5C4DA)]
        if let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: [0.0, 0.55, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.minX, y: rect.minY),
                end: CGPoint(x: rect.maxX, y: rect.maxY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Subtle wallpaper glow so glass refraction is visible
        let glowColors: [CGColor] = dark
            ? [MonoPalette.cgColor(0x2A7EA6E8), MonoPalette.cgColor(0x007EA6E8)]
            : [MonoPalette.cgColor(0x58FFFFFF), MonoPalette.cgColor(0x00FFFFFF)]
        if let glow = CGGradient(colorsSpace: cs, colors: glowColors as CFArray, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                glow,
                startCenter: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.2),
                startRadius: 0,
                endCenter: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.2),
                endRadius: max(rect.width, rect.height) * 0.72,
                options: [.drawsAfterEndLocation]
            )
        }

        let labelY = labelAtBottom ? (rect.maxY - 22) : (rect.minY + 8)
        drawText(
            label,
            at: CGPoint(x: rect.minX + 10, y: labelY),
            size: 10.0,
            weight: .medium,
            colorHex: dark ? 0x99DCE4F2 : 0xB8253042,
            ctx: ctx
        )
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(MonoPalette.cgColor(dark ? 0x18FFFFFF : 0x26000000))
        ctx.setLineWidth(0.8)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawText(
        _ text: String,
        at point: CGPoint,
        size: CGFloat,
        weight: NSFont.Weight,
        colorHex: UInt32,
        ctx: CGContext
    ) {
        let fontName: String
        switch weight {
        case .semibold, .bold, .heavy, .black:
            fontName = "PingFangSC-Semibold"
        case .medium:
            fontName = "PingFangSC-Medium"
        default:
            fontName = "PingFangSC-Regular"
        }
        let font = NSFont(name: fontName, size: size) ?? NSFont.systemFont(ofSize: size, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: MonoPalette.nsColor(colorHex)
        ]

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        (text as NSString).draw(at: point, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawCGImageTopLeft(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    private static func rasterizeNSImage(_ image: NSImage, scale: CGFloat) -> CGImage? {
        let size = image.size
        let pxW = max(1, Int(round(size.width * scale)))
        let pxH = max(1, Int(round(size.height * scale)))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = size
        guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    private static func savePNG(_ image: CGImage, to url: URL, pointSize: CGFloat? = nil) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        if let pointSize {
            rep.size = NSSize(width: pointSize, height: pointSize)
        }
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CreditShow.PreviewRenderer", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Failed to encode PNG for \(url.lastPathComponent)"
            ])
        }
        try data.write(to: url, options: .atomic)
    }

    private static func requireImage(_ image: CGImage?, label: String) throws -> CGImage {
        guard let image else {
            throw NSError(domain: "CreditShow.PreviewRenderer", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to render preview image: \(label)"
            ])
        }
        return image
    }
}

import AppKit
import CoreGraphics
import CreditShowCore

struct LiquidSurfaceState: Equatable {
    var edge: DockEdge = .right
    var allowWallClip: Bool = true
    var wallAnchor: Double = 1.0
    var wallTether: Double = 1.0
    var bridgeEdge: DockEdge = .none
    var bridgeAmount: Double = 0.0
    var bridgeBulge: Double = 0.0
    var bridgeShear: Double = 0.0
    var wallGap: Double = 200.0
    var adhesion: Double = 1.0
    var pullStretch: Double = 0.0
    var collapse: Double = 0.0
    var flowAngleDeg: Double = 0.0
    var flowStretch: Double = 1.0
    var flowPhase: Double = 0.0
    var breathAmount: Double = 0.0
    var shadowElevation: Double = 0.0
    var specularNormalized: CGPoint = CGPoint(x: 0.28, y: 0.22)
    var specularIntensity: Double = 0.0
    var shimmerProgress: Double = -1.0
}

final class LiquidGlassView: NSView {
    static let orbDiameter: Double = 44.0
    static let orbRadius: Double = 22.0
    private static let circleKappa: Double = 0.5522847498
    private static let baseMeniscusFlare: Double = 10.5

    private static let shadowRings: [(thickness: CGFloat, baseAlpha: CGFloat, liftAlpha: CGFloat)] = [
        (1.2, 0x16 / 255.0, 0x05 / 255.0),
        (2.6, 0x12 / 255.0, 0x04 / 255.0),
        (4.2, 0x0E / 255.0, 0x04 / 255.0),
        (6.0, 0x0B / 255.0, 0x03 / 255.0),
        (8.0, 0x08 / 255.0, 0x03 / 255.0),
        (10.2, 0x06 / 255.0, 0x03 / 255.0),
        (12.6, 0x05 / 255.0, 0x02 / 255.0),
        (15.2, 0x03 / 255.0, 0x02 / 255.0),
        (18.0, 0x02 / 255.0, 0x01 / 255.0),
        (21.0, 0x01 / 255.0, 0x01 / 255.0)
    ]

    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var state = LiquidSurfaceState()

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func updateState(_ next: LiquidSurfaceState) {
        if next != state {
            state = next
            needsDisplay = true
        }
    }

    func interactiveBodyPath() -> CGPath {
        let w = Double(bounds.width)
        let h = Double(bounds.height)
        let body = Self.computeMorphBodyRect(
            totalWidth: w,
            totalHeight: h,
            edge: state.edge,
            collapse: state.collapse,
            wallAnchor: state.wallAnchor
        )
        let effectiveAdhesion = state.edge != .none ? QuotaMath.clamp(state.adhesion, min: 0.0, max: 1.04) : 0.0
        if !state.allowWallClip && effectiveAdhesion <= 0.002 && state.wallTether <= 0.002 && state.collapse >= 0.90 {
            let center = CGPoint(x: body.midX, y: body.midY)
            let radius = Double(min(body.width, body.height)) * 0.5
            let orbRect = CGRect(x: Double(center.x) - radius, y: Double(center.y) - radius, width: radius * 2.0, height: radius * 2.0)
            return CGPath(ellipseIn: orbRect, transform: nil)
        }
        return buildLiquidShape(
            body: body,
            edge: state.edge,
            adhesion: effectiveAdhesion,
            pull: state.pullStretch,
            wallTether: state.wallTether
        )
    }

    func containsInteractivePoint(_ pointInSurface: CGPoint) -> Bool {
        interactiveBodyPath().contains(pointInSurface)
    }

    static func computeMorphBodyRect(
        totalWidth: Double,
        totalHeight: Double,
        edge: DockEdge,
        collapse: Double,
        wallAnchor: Double
    ) -> CGRect {
        let margin = WindowPlacementHelper.shadowMargin
        let fullW = max(orbDiameter, totalWidth - margin * 2.0)
        let fullH = max(orbDiameter, totalHeight - margin * 2.0)
        let c = QuotaMath.clamp(collapse, min: -0.04, max: 1.04)
        let curW = max(32.0, lerp(fullW, orbDiameter, c))
        let curH = max(32.0, lerp(fullH, orbDiameter, c))

        let centerLeft = margin + (fullW - curW) / 2.0
        let centerTop = margin + (fullH - curH) / 2.0
        let anchor = edge == .none ? 0.0 : QuotaMath.clamp(wallAnchor, min: 0.0, max: 1.0)

        let left: Double
        switch edge {
        case .left: left = lerp(centerLeft, margin, anchor)
        case .right: left = lerp(centerLeft, margin + fullW - curW, anchor)
        default: left = centerLeft
        }

        let top: Double
        switch edge {
        case .top: top = lerp(centerTop, margin, anchor)
        case .bottom: top = lerp(centerTop, margin + fullH - curH, anchor)
        default: top = centerTop
        }

        return CGRect(x: left, y: top, width: curW, height: curH)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let margin = WindowPlacementHelper.shadowMargin
        let w = Double(bounds.width)
        let h = Double(bounds.height)
        guard w - margin * 2.0 > 8.0, h - margin * 2.0 > 8.0 else { return }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let body = Self.computeMorphBodyRect(
            totalWidth: w,
            totalHeight: h,
            edge: state.edge,
            collapse: state.collapse,
            wallAnchor: state.wallAnchor
        )
        let effectiveAdhesion = state.edge != .none ? QuotaMath.clamp(state.adhesion, min: 0.0, max: 1.04) : 0.0

        if !state.allowWallClip && effectiveAdhesion <= 0.002 && state.wallTether <= 0.002 && state.collapse >= 0.90 {
            let center = CGPoint(x: body.midX, y: body.midY)
            let radius = Double(min(body.width, body.height)) * 0.5
            let maxReach = computeMaxReach(center: center, r: radius, edge: state.bridgeEdge)
            let safeShear = clampShear(center: center, r: radius, edge: state.bridgeEdge, shear: state.bridgeShear)
            if state.bridgeEdge != .none && state.bridgeAmount > 0.02 && state.wallGap <= maxReach {
                renderBridgedOrb(ctx: ctx, center: center, r: radius, edge: state.bridgeEdge, wallGap: state.wallGap, bridgeAmount: state.bridgeAmount, shear: safeShear)
                return
            }
            renderFloatingOrb(ctx: ctx, body: body, nearEdge: state.bridgeEdge, bulge: state.bridgeBulge, shear: safeShear, wallGap: state.wallGap, maxReach: maxReach)
            return
        }

        let fullBody = CGRect(x: margin, y: margin, width: w - margin * 2.0, height: h - margin * 2.0)
        let shape = buildLiquidShape(body: body, edge: state.edge, adhesion: effectiveAdhesion, pull: state.pullStretch, wallTether: state.wallTether)
        let clampedAdhesion = QuotaMath.clamp(effectiveAdhesion, min: 0.0, max: 1.0)
        let tetherSmooth = Self.smoothStep(state.wallTether)
        let dockShade = state.edge != .none ? clampedAdhesion * tetherSmooth : 0.0
        let clipWall = state.allowWallClip && state.edge != .none && clampedAdhesion > 0.02
        let wallClipRect = buildOuterWallClipRect(body: fullBody, edge: clipWall ? state.edge : .none, pull: state.pullStretch)

        let shadowOffsetY = 1.0 + state.shadowElevation * 2.4
        drawVectorOuterShadow(ctx: ctx, shape: shape, wallClipRect: wallClipRect, offsetY: shadowOffsetY, elevation: state.shadowElevation)

        // Core obsidian smoked glass fill
        let shapeBounds = shape.boundingBoxOfPath
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        drawLinearGradient(
            ctx: ctx,
            rect: shapeBounds,
            startNorm: CGPoint(x: 0.06, y: 0.0),
            endNorm: CGPoint(x: 0.94, y: 1.0),
            stops: [
                (0.0, MonoPalette.cgColor(0xC6111317)),
                (0.46, MonoPalette.cgColor(0xD808090C)),
                (0.84, MonoPalette.cgColor(0xE2050608)),
                (1.0, MonoPalette.cgColor(0xDA0B0D11))
            ]
        )

        // Ambient crown & bottom bounce
        drawRadialGradient(
            ctx: ctx,
            center: CGPoint(x: shapeBounds.minX + shapeBounds.width * 0.26, y: shapeBounds.minY + shapeBounds.height * 0.08),
            radius: max(shapeBounds.width * 0.88, shapeBounds.height * 0.54),
            stops: [
                (0.0, MonoPalette.cgColor(0x22FFFFFF)),
                (0.52, MonoPalette.cgColor(0x0AE8EDF5)),
                (1.0, MonoPalette.cgColor(0x00FFFFFF))
            ]
        )
        drawRadialGradient(
            ctx: ctx,
            center: CGPoint(x: shapeBounds.minX + shapeBounds.width * 0.76, y: shapeBounds.minY + shapeBounds.height * 0.95),
            radius: max(shapeBounds.width * 0.84, shapeBounds.height * 0.46),
            stops: [
                (0.0, MonoPalette.cgColor(0x16E2E8F2)),
                (0.55, MonoPalette.cgColor(0x05D8DFEB)),
                (1.0, MonoPalette.cgColor(0x00FFFFFF))
            ]
        )

        // Inner refractive lip
        if clipWall {
            ctx.saveGState()
            ctx.clip(to: buildInnerWallInsetRect(body: fullBody, edge: state.edge, pull: state.pullStretch))
            drawInnerLip(ctx: ctx, shape: shape, edge: state.edge, dockShade: dockShade)
            ctx.restoreGState()
        } else {
            drawInnerLip(ctx: ctx, shape: shape, edge: state.edge, dockShade: dockShade)
        }

        // Edge adhesion wet glow
        if dockShade > 0.02 {
            drawEdgeAdhesionGlow(ctx: ctx, bounds: shapeBounds, body: body, edge: state.edge, adhesion: dockShade)
        }

        // Pointer specular lens
        if state.specularIntensity > 0.01 {
            let pt = CGPoint(
                x: body.minX + state.specularNormalized.x * body.width,
                y: body.minY + state.specularNormalized.y * body.height
            )
            let radius = max(34.0, min(body.width, body.height) * 0.88)
            let a0 = CGFloat(36.0 * state.specularIntensity / 255.0)
            let a1 = CGFloat(11.0 * state.specularIntensity / 255.0)
            drawRadialGradient(
                ctx: ctx,
                center: pt,
                radius: radius,
                stops: [
                    (0.0, NSColor(srgbRed: 1, green: 1, blue: 1, alpha: a0).cgColor),
                    (0.48, NSColor(srgbRed: 0.90, green: 0.93, blue: 0.97, alpha: a1).cgColor),
                    (1.0, NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0).cgColor)
                ]
            )
        }

        // Shimmer sweep
        if state.shimmerProgress >= 0.0 && state.shimmerProgress <= 1.0 {
            drawShimmerSweep(ctx: ctx, rect: shapeBounds, progress: state.shimmerProgress)
        }

        // Crisp Fresnel rim
        let rimBoost = 1.0 + state.specularIntensity * 0.22
        ctx.saveGState()
        if clipWall {
            ctx.clip(to: buildInnerWallInsetRect(body: fullBody, edge: state.edge, pull: state.pullStretch))
        }
        strokePathWithLinearGradient(
            ctx: ctx,
            path: shape,
            lineWidth: 1.45,
            bounds: shapeBounds,
            startNorm: rimGradientPoints(edge: state.edge, dockShade: dockShade).start,
            endNorm: rimGradientPoints(edge: state.edge, dockShade: dockShade).end,
            stops: [
                (0.0, alphaScaledColor(0x64, r: 0xFF, g: 0xFF, b: 0xFF, boost: rimBoost)),
                (0.46, alphaScaledColor(0x1C, r: 0xE2, g: 0xE8, b: 0xF2, boost: rimBoost)),
                (CGFloat(Self.lerp(0.90, 0.78, dockShade)), alphaScaledColor(0x38, r: 0xEC, g: 0xF0, b: 0xF8, boost: rimBoost)),
                (1.0, alphaScaledColor(dockShade > 0.5 ? 0x05 : 0x58, r: 0xE2, g: 0xE8, b: 0xF2, boost: rimBoost))
            ]
        )
        ctx.restoreGState()

        ctx.restoreGState()

        // Outer subtle hairline
        ctx.saveGState()
        if clipWall {
            ctx.clip(to: wallClipRect)
        }
        ctx.addPath(shape)
        ctx.setStrokeColor(MonoPalette.cgColor(0x9E000000))
        ctx.setLineWidth(0.8)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func renderFloatingOrb(
        ctx: CGContext,
        body: CGRect,
        nearEdge: DockEdge,
        bulge: Double,
        shear: Double,
        wallGap: Double,
        maxReach: Double
    ) {
        let center = CGPoint(x: body.midX, y: body.midY)
        let r = Double(min(body.width, body.height)) * 0.5

        let orbRect = CGRect(x: Double(center.x) - r, y: Double(center.y) - r, width: r * 2.0, height: r * 2.0)
        let orbPath = CGPath(ellipseIn: orbRect, transform: nil)

        // Gaussian-style radial shadow outside orb
        ctx.saveGState()
        let shadowR = r + 15.0 + state.shadowElevation * 3.0
        let shadowCenter = CGPoint(x: Double(center.x), y: Double(center.y) + 3.0 + state.shadowElevation * 1.4)
        let clipPath = CGMutablePath()
        clipPath.addRect(bounds.insetBy(dx: -10, dy: -10))
        clipPath.addPath(orbPath)
        ctx.addPath(clipPath)
        ctx.clip(using: .evenOdd)
        drawRadialGradient(
            ctx: ctx,
            center: shadowCenter,
            radius: CGFloat(shadowR),
            stops: [
                (0.0, MonoPalette.cgColor(0x6E000000)),
                (0.48, MonoPalette.cgColor(0x5A000000)),
                (0.64, MonoPalette.cgColor(0x34000000)),
                (0.78, MonoPalette.cgColor(0x17000000)),
                (0.90, MonoPalette.cgColor(0x06000000)),
                (1.0, MonoPalette.cgColor(0x00000000))
            ]
        )
        ctx.restoreGState()

        // Orb fill & caustics
        ctx.saveGState()
        ctx.addPath(orbPath)
        ctx.clip()
        drawOrbShading(ctx: ctx, center: center, r: r)

        // Inner refraction & rim
        strokePathWithLinearGradient(
            ctx: ctx,
            path: orbPath,
            lineWidth: 3.0,
            bounds: orbRect,
            startNorm: CGPoint(x: 0.14, y: 0.04),
            endNorm: CGPoint(x: 0.86, y: 0.96),
            stops: [
                (0.0, MonoPalette.cgColor(0x46FFFFFF)),
                (0.44, MonoPalette.cgColor(0x0BE2E8F4)),
                (1.0, MonoPalette.cgColor(0x2EECF2FC))
            ]
        )
        strokePathWithLinearGradient(
            ctx: ctx,
            path: orbPath,
            lineWidth: 1.25,
            bounds: orbRect,
            startNorm: CGPoint(x: 0.16, y: 0.02),
            endNorm: CGPoint(x: 0.84, y: 0.98),
            stops: [
                (0.0, MonoPalette.cgColor(0xB4FFFFFF)),
                (0.42, MonoPalette.cgColor(0x1CE2E8F4)),
                (0.94, MonoPalette.cgColor(0x66F0F5FF)),
                (1.0, MonoPalette.cgColor(0x82FFFFFF))
            ]
        )
        ctx.restoreGState()

        ctx.addPath(orbPath)
        ctx.setStrokeColor(MonoPalette.cgColor(0x9E000000))
        ctx.setLineWidth(0.8)
        ctx.strokePath()
    }

    private func renderBridgedOrb(
        ctx: CGContext,
        center: CGPoint,
        r: Double,
        edge: DockEdge,
        wallGap: Double,
        bridgeAmount: Double,
        shear: Double
    ) {
        let wallCoord = computeLocalWallCoord(center: center, r: r, edge: edge, wallGap: wallGap)
        let shape = buildOrbMetaballPath(center: center, r: r, edge: edge, wallGap: wallGap, bridgeAmount: bridgeAmount, shear: shear)
        let physicalWallRect = buildPhysicalWallClipRect(edge: edge, wallCoord: wallCoord, inset: 0.0)
        let physicalWallInset = buildPhysicalWallClipRect(edge: edge, wallCoord: wallCoord, inset: 0.25)

        drawVectorOuterShadow(ctx: ctx, shape: shape, wallClipRect: physicalWallRect, offsetY: 1.5, elevation: 0.4)

        ctx.saveGState()
        ctx.clip(to: physicalWallRect)

        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        let shapeBounds = shape.boundingBoxOfPath
        drawLinearGradient(
            ctx: ctx,
            rect: shapeBounds,
            startNorm: CGPoint(x: 0.06, y: 0.0),
            endNorm: CGPoint(x: 0.94, y: 1.0),
            stops: [
                (0.0, MonoPalette.cgColor(0xC6111317)),
                (0.5, MonoPalette.cgColor(0xD808090C)),
                (1.0, MonoPalette.cgColor(0xE00B0D11))
            ]
        )
        drawOrbShading(ctx: ctx, center: center, r: r)

        ctx.saveGState()
        ctx.clip(to: physicalWallInset)
        strokePathWithLinearGradient(
            ctx: ctx,
            path: shape,
            lineWidth: 1.35,
            bounds: shapeBounds,
            startNorm: CGPoint(x: 0.0, y: 0.1),
            endNorm: CGPoint(x: 1.0, y: 0.9),
            stops: [
                (0.0, MonoPalette.cgColor(0xAAFFFFFF)),
                (0.5, MonoPalette.cgColor(0x26E6ECF6)),
                (1.0, MonoPalette.cgColor(0x6AEEF2FA))
            ]
        )
        ctx.restoreGState()
        ctx.restoreGState()

        ctx.addPath(shape)
        ctx.setStrokeColor(MonoPalette.cgColor(0x9E000000))
        ctx.setLineWidth(0.8)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawOrbShading(ctx: CGContext, center: CGPoint, r: Double) {
        let d = r * 2.0
        drawRadialGradient(
            ctx: ctx,
            center: CGPoint(x: Double(center.x) - d * 0.06, y: Double(center.y) - d * 0.10),
            radius: CGFloat(d * 0.56),
            stops: [
                (0.0, MonoPalette.cgColor(0xB4050608)),
                (0.56, MonoPalette.cgColor(0xCE080A0E)),
                (0.84, MonoPalette.cgColor(0xE211141B)),
                (1.0, MonoPalette.cgColor(0xEA262B36))
            ]
        )
        drawRadialGradient(
            ctx: ctx,
            center: CGPoint(x: Double(center.x) - d * 0.15, y: Double(center.y) - d * 0.38),
            radius: CGFloat(d * 0.50),
            stops: [
                (0.0, MonoPalette.cgColor(0x74FFFFFF)),
                (0.42, MonoPalette.cgColor(0x28ECF1FA)),
                (1.0, MonoPalette.cgColor(0x00FFFFFF))
            ]
        )
        drawRadialGradient(
            ctx: ctx,
            center: CGPoint(x: Double(center.x) + d * 0.17, y: Double(center.y) + d * 0.42),
            radius: CGFloat(d * 0.46),
            stops: [
                (0.0, MonoPalette.cgColor(0x4CE8EFFA)),
                (0.52, MonoPalette.cgColor(0x16DCE4F2)),
                (1.0, MonoPalette.cgColor(0x00FFFFFF))
            ]
        )
    }

    private func drawInnerLip(ctx: CGContext, shape: CGPath, edge: DockEdge, dockShade: Double) {
        let bounds = shape.boundingBoxOfPath
        let pts = rimGradientPoints(edge: edge, dockShade: dockShade)
        strokePathWithLinearGradient(
            ctx: ctx,
            path: shape,
            lineWidth: 5.8,
            bounds: bounds,
            startNorm: pts.start,
            endNorm: pts.end,
            stops: [
                (0.0, MonoPalette.cgColor(0x16FFFFFF)),
                (0.48, MonoPalette.cgColor(0x05E6ECF6)),
                (1.0, MonoPalette.cgColor(dockShade > 0.5 ? 0x00E6ECF6 : 0x10EEF2FA))
            ]
        )
        strokePathWithLinearGradient(
            ctx: ctx,
            path: shape,
            lineWidth: 2.8,
            bounds: bounds,
            startNorm: pts.start,
            endNorm: pts.end,
            stops: [
                (0.0, MonoPalette.cgColor(0x28FFFFFF)),
                (0.48, MonoPalette.cgColor(0x0AE6ECF6)),
                (1.0, MonoPalette.cgColor(dockShade > 0.5 ? 0x00E6ECF6 : 0x1AEEF2FA))
            ]
        )
    }

    private func drawEdgeAdhesionGlow(ctx: CGContext, bounds: CGRect, body: CGRect, edge: DockEdge, adhesion: Double) {
        let alpha = CGFloat((15.0 + 14.0 * state.breathAmount * (0.5 + 0.5 * sin(state.flowPhase * 1.25))) * adhesion / 255.0)
        let center: CGPoint
        let radius: CGFloat
        switch edge {
        case .right:
            center = CGPoint(x: bounds.maxX, y: body.midY)
            radius = max(16, body.height * 0.52)
        case .left:
            center = CGPoint(x: bounds.minX, y: body.midY)
            radius = max(16, body.height * 0.52)
        case .top:
            center = CGPoint(x: body.midX, y: bounds.minY)
            radius = max(16, body.width * 0.52)
        case .bottom:
            center = CGPoint(x: body.midX, y: bounds.maxY)
            radius = max(16, body.width * 0.52)
        case .none:
            return
        }
        drawRadialGradient(
            ctx: ctx,
            center: center,
            radius: radius,
            stops: [
                (0.0, NSColor(srgbRed: 0.93, green: 0.94, blue: 0.97, alpha: alpha).cgColor),
                (0.55, NSColor(srgbRed: 0.83, green: 0.86, blue: 0.92, alpha: alpha * 0.34).cgColor),
                (1.0, NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0).cgColor)
            ]
        )
    }

    private func drawShimmerSweep(ctx: CGContext, rect: CGRect, progress: Double) {
        let envelope = sin(progress * .pi)
        let center = -0.38 + progress * 1.76
        let peak = CGFloat(42.0 * envelope / 255.0)
        let edge = CGFloat(12.0 * envelope / 255.0)
        let stops: [(CGFloat, CGColor)] = [
            (CGFloat(max(0.0, center - 0.34)), NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0).cgColor),
            (CGFloat(QuotaMath.clamp(center - 0.13, min: 0.0, max: 1.0)), NSColor(srgbRed: 0.91, green: 0.93, blue: 0.97, alpha: edge).cgColor),
            (CGFloat(QuotaMath.clamp(center, min: 0.0, max: 1.0)), NSColor(srgbRed: 1, green: 1, blue: 1, alpha: peak).cgColor),
            (CGFloat(QuotaMath.clamp(center + 0.13, min: 0.0, max: 1.0)), NSColor(srgbRed: 0.91, green: 0.93, blue: 0.97, alpha: edge).cgColor),
            (CGFloat(min(1.0, center + 0.34)), NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0).cgColor)
        ]
        drawLinearGradient(ctx: ctx, rect: rect, startNorm: CGPoint(x: 0.0, y: 0.0), endNorm: CGPoint(x: 0.85, y: 1.0), stops: stops)
    }

    private func drawVectorOuterShadow(ctx: CGContext, shape: CGPath, wallClipRect: CGRect, offsetY: Double, elevation: Double) {
        ctx.saveGState()
        let clipPath = CGMutablePath()
        clipPath.addRect(wallClipRect)
        clipPath.addPath(shape)
        ctx.addPath(clipPath)
        ctx.clip(using: .evenOdd)
        ctx.translateBy(x: 0, y: CGFloat(offsetY))
        let t = CGFloat(QuotaMath.clamp(elevation, min: 0.0, max: 1.0))
        ctx.setLineJoin(.round)
        for ring in Self.shadowRings.reversed() {
            ctx.addPath(shape)
            ctx.setStrokeColor(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: ring.baseAlpha + ring.liftAlpha * t).cgColor)
            ctx.setLineWidth(ring.thickness + t * 1.8)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func buildLiquidShape(body: CGRect, edge: DockEdge, adhesion: Double, pull: Double, wallTether: Double) -> CGPath {
        if edge == .none || adhesion <= 0.002 {
            let r = min(body.width, body.height) * 0.5
            return CGPath(roundedRect: body, cornerWidth: r, cornerHeight: r, transform: nil)
        }
        let isHorizontal = WindowPlacementHelper.isHorizontalEdge(edge)
        let w = Double(isHorizontal ? body.height : body.width)
        let h = Double(isHorizontal ? body.width : body.height)
        let rightPath = buildRightAnchoredLobe(width: w, height: h, adhesion: adhesion, pull: pull, wallTether: wallTether)
        return orientFromRight(rightPath, origin: CGPoint(x: body.midX, y: body.midY), edge: edge)
    }

    private func buildRightAnchoredLobe(width: Double, height: Double, adhesion: Double, pull: Double, wallTether: Double) -> CGPath {
        let hw = width * 0.5
        let hh = height * 0.5
        let aClamped = QuotaMath.clamp(adhesion, min: 0.0, max: 1.0)
        let aSmooth = Self.smoothStep(aClamped)
        let tLinear = QuotaMath.clamp(wallTether, min: 0.0, max: 1.0)
        let tShape = pow(tLinear, 2.2)
        let overshoot = max(0.0, adhesion - 1.0)

        let rCapsule = min(hw, hh)
        let rFree = Self.lerp(rCapsule, min(25.0, rCapsule), aSmooth)
        let rWallBase = min(rCapsule, min(24.0, width * 0.44))
        let freeJoinX = hw - rWallBase
        let topStart = CGPoint(x: freeJoinX, y: -hh)

        let tailX = hw + (pull * 0.72 + 2.6 * aSmooth) * aSmooth
        let rTail = tailX - freeJoinX
        let pinchY = pull * 0.09 * aSmooth
        let midSpanY = max(4.0, hh - pinchY)
        let sideJoinY = max(0.0, hh - rWallBase)
        let recCtrlX = freeJoinX + rTail * (Self.circleKappa + 0.06 * aSmooth)
        let recCtrlY = Self.lerp(sideJoinY + rWallBase * Self.circleKappa, midSpanY * Self.circleKappa, aSmooth)
        let recEndY = sideJoinY * (1.0 - aSmooth)

        let recTopC1 = CGPoint(x: recCtrlX, y: -hh)
        let recTopC2 = CGPoint(x: tailX, y: -recCtrlY)
        let recTopEnd = CGPoint(x: tailX, y: -recEndY)
        let recBotStart = CGPoint(x: tailX, y: recEndY)
        let recBotC1 = CGPoint(x: tailX, y: recCtrlY)
        let recBotC2 = CGPoint(x: recCtrlX, y: hh)

        let topC1, topC2, topEnd, botStart, botC1, botC2: CGPoint
        if tShape <= 0.0005 {
            (topC1, topC2, topEnd, botStart, botC1, botC2) = (recTopC1, recTopC2, recTopEnd, recBotStart, recBotC1, recBotC2)
        } else {
            let baseFlare = (Self.baseMeniscusFlare - min(2.4, pull * 0.28) + overshoot * 4.5) * aSmooth * tShape * tShape
            let flare = max(0.0, baseFlare)
            let wallX = hw + pull + 0.85 * aClamped
            let pinch = pull * 0.16 * aClamped

            let capTopC1 = CGPoint(x: freeJoinX + rWallBase * Self.circleKappa, y: -hh)
            let capTopC2 = CGPoint(x: hw, y: -hh + rWallBase * (1.0 - Self.circleKappa))
            let capTopEnd = CGPoint(x: hw, y: -hh + rWallBase)
            let menTopC1 = CGPoint(x: Self.lerp(freeJoinX, wallX, 0.62), y: -hh + pinch)
            let menTopC2 = CGPoint(x: wallX, y: -hh + pinch - flare * 0.34)
            let menTopEnd = CGPoint(x: wallX, y: -hh - flare)

            let ancTopC1 = Self.lerpPoint(capTopC1, menTopC1, aSmooth)
            let ancTopC2 = Self.lerpPoint(capTopC2, menTopC2, aSmooth)
            let ancTopEnd = Self.lerpPoint(capTopEnd, menTopEnd, aSmooth)

            let capBotStart = CGPoint(x: hw, y: hh - rWallBase)
            let capBotC1 = CGPoint(x: hw, y: hh - rWallBase * (1.0 - Self.circleKappa))
            let capBotC2 = CGPoint(x: freeJoinX + rWallBase * Self.circleKappa, y: hh)
            let menBotStart = CGPoint(x: wallX, y: hh + flare)
            let menBotC1 = CGPoint(x: wallX, y: hh - pinch + flare * 0.34)
            let menBotC2 = CGPoint(x: Self.lerp(freeJoinX, wallX, 0.62), y: hh - pinch)

            let ancBotStart = Self.lerpPoint(capBotStart, menBotStart, aSmooth)
            let ancBotC1 = Self.lerpPoint(capBotC1, menBotC1, aSmooth)
            let ancBotC2 = Self.lerpPoint(capBotC2, menBotC2, aSmooth)

            topC1 = tShape >= 0.9995 ? ancTopC1 : Self.lerpPoint(recTopC1, ancTopC1, tShape)
            topC2 = tShape >= 0.9995 ? ancTopC2 : Self.lerpPoint(recTopC2, ancTopC2, tShape)
            topEnd = tShape >= 0.9995 ? ancTopEnd : Self.lerpPoint(recTopEnd, ancTopEnd, tShape)
            botStart = tShape >= 0.9995 ? ancBotStart : Self.lerpPoint(recBotStart, ancBotStart, tShape)
            botC1 = tShape >= 0.9995 ? ancBotC1 : Self.lerpPoint(recBotC1, ancBotC1, tShape)
            botC2 = tShape >= 0.9995 ? ancBotC2 : Self.lerpPoint(recBotC2, ancBotC2, tShape)
        }

        let path = CGMutablePath()
        path.move(to: topStart)
        path.addCurve(to: topEnd, control1: topC1, control2: topC2)
        if botStart.y - topEnd.y > 0.1 {
            path.addLine(to: botStart)
        }
        path.addCurve(to: CGPoint(x: freeJoinX, y: hh), control1: botC1, control2: botC2)
        path.addLine(to: CGPoint(x: -hw + rFree, y: hh))
        path.addArc(center: CGPoint(x: -hw + rFree, y: hh - rFree), radius: CGFloat(rFree), startAngle: .pi * 0.5, endAngle: .pi, clockwise: false)
        path.addLine(to: CGPoint(x: -hw, y: -hh + rFree))
        path.addArc(center: CGPoint(x: -hw + rFree, y: -hh + rFree), radius: CGFloat(rFree), startAngle: .pi, endAngle: .pi * 1.5, clockwise: false)
        path.closeSubpath()
        return path
    }

    private func buildOrbMetaballPath(center: CGPoint, r: Double, edge: DockEdge, wallGap: Double, bridgeAmount: Double, shear: Double) -> CGPath {
        let bSmooth = Self.smoothStep(QuotaMath.clamp(bridgeAmount, min: 0.0, max: 1.0))
        let overshoot = max(0.0, bridgeAmount - 1.0)
        let gap = max(0.0, wallGap)
        let closeness = 1.0 - QuotaMath.clamp(gap / 25.0, min: 0.0, max: 1.0)
        let footShear = shear * bSmooth * (0.28 + 0.72 * Self.smoothStep(QuotaMath.clamp((gap - 0.8) / 5.2, min: 0.0, max: 1.0)))

        let stretchX = 1.0 + 0.045 * (1.0 - closeness) * bSmooth
        let rX = r * stretchX
        let rY = r / sqrt(stretchX)
        let wallX = r + gap + 0.9

        let theta = Self.lerp(48.0, 82.0, closeness * 0.85 + 0.15 * bSmooth) * .pi / 180.0
        let ax = rX * cos(theta)
        let ay = -rY * sin(theta)

        let txRaw = rX * sin(theta)
        let tyRaw = rY * cos(theta)
        let tLen = max(1e-6, hypot(txRaw, tyRaw))
        let tx = txRaw / tLen
        let ty = tyRaw / tLen

        let footHalfH = Self.lerp(r * 0.86, r * (0.96 + 0.50 * closeness) + overshoot * 4.5, bSmooth)
        let neckHalfH = min(-ay - 0.6, Self.lerp(1.9, r * (0.31 + 0.65 * pow(closeness, 1.35)) + overshoot * 3.0, bSmooth))

        let topShoulder = CGPoint(x: ax, y: ay)
        let botShoulder = CGPoint(x: ax, y: -ay)
        let topFoot = CGPoint(x: wallX, y: -footHalfH + footShear)
        let botFoot = CGPoint(x: wallX, y: footHalfH + footShear)

        let path = CGMutablePath()
        path.move(to: topShoulder)

        let spanX = wallX - ax
        if gap >= 2.2 && spanX > 7.5 && neckHalfH < -ay - 1.2 {
            let midX = ax + spanX * (0.48 + 0.08 * closeness)
            let clampedMidShear = QuotaMath.clamp(footShear * 0.38, min: -max(0, (-ay - neckHalfH) * 0.72), max: max(0, (-ay - neckHalfH) * 0.72))
            let topNeckY = -neckHalfH + clampedMidShear
            let botNeckY = neckHalfH + clampedMidShear
            let maxHandleA = max(1.8, (midX - ax) * 0.48)
            let handleATop = QuotaMath.clamp((max(0.4, topNeckY - ay) / max(0.24, ty)) * 0.55, min: 1.8, max: maxHandleA)
            let handleABot = QuotaMath.clamp((max(0.4, -ay - botNeckY) / max(0.24, ty)) * 0.55, min: 1.8, max: maxHandleA)

            path.addCurve(
                to: CGPoint(x: midX, y: topNeckY),
                control1: CGPoint(x: ax + tx * handleATop, y: ay + ty * handleATop),
                control2: CGPoint(x: Self.lerp(ax, midX, 0.72), y: topNeckY)
            )
            path.addCurve(
                to: topFoot,
                control1: CGPoint(x: Self.lerp(midX, wallX, 0.64), y: topNeckY),
                control2: CGPoint(x: wallX, y: Self.lerp(topNeckY, Double(topFoot.y), 0.36))
            )
            path.addLine(to: botFoot)
            path.addCurve(
                to: CGPoint(x: midX, y: botNeckY),
                control1: CGPoint(x: wallX, y: Self.lerp(botNeckY, Double(botFoot.y), 0.36)),
                control2: CGPoint(x: Self.lerp(midX, wallX, 0.64), y: botNeckY)
            )
            path.addCurve(
                to: botShoulder,
                control1: CGPoint(x: Self.lerp(ax, midX, 0.72), y: botNeckY),
                control2: CGPoint(x: ax + tx * handleABot, y: -ay - ty * handleABot)
            )
        } else {
            let hLen = spanX * 0.58
            path.addCurve(
                to: topFoot,
                control1: CGPoint(x: ax + tx * hLen, y: Self.lerp(ay + ty * hLen, ay, 0.55)),
                control2: CGPoint(x: wallX, y: Self.lerp(ay, Double(topFoot.y), 0.38))
            )
            path.addLine(to: botFoot)
            path.addCurve(
                to: botShoulder,
                control1: CGPoint(x: wallX, y: Self.lerp(-ay, Double(botFoot.y), 0.38)),
                control2: CGPoint(x: ax + tx * hLen, y: Self.lerp(-ay - ty * hLen, -ay, 0.55))
            )
        }

        // Wrap around the free back side of the orb from +theta to 2π - theta
        let startA = atan2(Double(botShoulder.y), Double(botShoulder.x))
        let endA = 2.0 * .pi - startA
        let segs = 16
        for i in 1...segs {
            let a = startA + (endA - startA) * Double(i) / Double(segs)
            path.addLine(to: CGPoint(x: rX * cos(a), y: rY * sin(a)))
        }
        path.closeSubpath()

        return orientFromRight(path, origin: center, edge: edge)
    }

    private func orientFromRight(_ rightPath: CGPath, origin: CGPoint, edge: DockEdge) -> CGPath {
        var transform = CGAffineTransform(translationX: origin.x, y: origin.y)
        switch edge {
        case .right, .none:
            break
        case .left:
            transform = transform.scaledBy(x: -1.0, y: 1.0)
        case .bottom:
            transform = transform.rotated(by: .pi * 0.5)
        case .top:
            transform = transform.rotated(by: -.pi * 0.5)
        }
        return rightPath.copy(using: &transform) ?? rightPath
    }

    private func computeMaxReach(center: CGPoint, r: Double, edge: DockEdge) -> Double {
        switch edge {
        case .left: return max(0.0, Double(center.x) - r - 0.5)
        case .right: return max(0.0, Double(bounds.width) - (Double(center.x) + r) - 0.5)
        case .top: return max(0.0, Double(center.y) - r - 0.5)
        case .bottom: return max(0.0, Double(bounds.height) - (Double(center.y) + r) - 0.5)
        case .none: return 0.0
        }
    }

    private func computeLocalWallCoord(center: CGPoint, r: Double, edge: DockEdge, wallGap: Double) -> Double {
        switch edge {
        case .left: return Double(center.x) - r - wallGap
        case .right: return Double(center.x) + r + wallGap
        case .top: return Double(center.y) - r - wallGap
        case .bottom: return Double(center.y) + r + wallGap
        case .none: return 0.0
        }
    }

    private func clampShear(center: CGPoint, r: Double, edge: DockEdge, shear: Double) -> Double {
        let halfExtent = WindowPlacementHelper.isHorizontalEdge(edge)
            ? min(Double(center.x), Double(bounds.width - center.x))
            : min(Double(center.y), Double(bounds.height - center.y))
        let maxShear = QuotaMath.clamp(halfExtent - r * 1.48 - 4.0, min: 0.0, max: 6.8)
        return QuotaMath.clamp(shear, min: -maxShear, max: maxShear)
    }

    private func buildOuterWallClipRect(body: CGRect, edge: DockEdge, pull: Double) -> CGRect {
        let pad: CGFloat = 28.0
        let p = CGFloat(pull)
        switch edge {
        case .right: return CGRect(x: body.minX - pad, y: body.minY - pad, width: body.width + pad + p, height: body.height + pad * 2)
        case .left: return CGRect(x: body.minX - p, y: body.minY - pad, width: body.width + pad + p, height: body.height + pad * 2)
        case .top: return CGRect(x: body.minX - pad, y: body.minY - p, width: body.width + pad * 2, height: body.height + pad + p)
        case .bottom: return CGRect(x: body.minX - pad, y: body.minY - pad, width: body.width + pad * 2, height: body.height + pad + p)
        case .none: return body.insetBy(dx: -pad, dy: -pad)
        }
    }

    private func buildInnerWallInsetRect(body: CGRect, edge: DockEdge, pull: Double) -> CGRect {
        let pad: CGFloat = 28.0
        let trim: CGFloat = 0.25
        let p = CGFloat(pull)
        switch edge {
        case .right: return CGRect(x: body.minX - pad, y: body.minY - pad, width: body.width + pad + p - trim, height: body.height + pad * 2)
        case .left: return CGRect(x: body.minX - p + trim, y: body.minY - pad, width: body.width + pad + p - trim, height: body.height + pad * 2)
        case .top: return CGRect(x: body.minX - pad, y: body.minY - p + trim, width: body.width + pad * 2, height: body.height + pad + p - trim)
        case .bottom: return CGRect(x: body.minX - pad, y: body.minY - pad, width: body.width + pad * 2, height: body.height + pad + p - trim)
        case .none: return body.insetBy(dx: -pad, dy: -pad)
        }
    }

    private func buildPhysicalWallClipRect(edge: DockEdge, wallCoord: Double, inset: Double) -> CGRect {
        let pad = 40.0
        let w = max(Double(bounds.width), 120.0)
        let h = max(Double(bounds.height), 120.0)
        switch edge {
        case .left: return CGRect(x: wallCoord + inset, y: -pad, width: w + pad - wallCoord, height: h + pad * 2)
        case .right: return CGRect(x: -pad, y: -pad, width: wallCoord - inset + pad, height: h + pad * 2)
        case .top: return CGRect(x: -pad, y: wallCoord + inset, width: w + pad * 2, height: h + pad - wallCoord)
        case .bottom: return CGRect(x: -pad, y: -pad, width: w + pad * 2, height: wallCoord - inset + pad)
        case .none: return CGRect(x: -pad, y: -pad, width: w + pad * 2, height: h + pad * 2)
        }
    }

    private func rimGradientPoints(edge: DockEdge, dockShade: Double) -> (start: CGPoint, end: CGPoint) {
        let freeStart = CGPoint(x: 0.14, y: 0.0)
        let freeEnd = CGPoint(x: 0.86, y: 1.0)
        let dockStart: CGPoint
        let dockEnd: CGPoint
        switch edge {
        case .right: (dockStart, dockEnd) = (CGPoint(x: 0.0, y: 0.08), CGPoint(x: 1.0, y: 0.90))
        case .left: (dockStart, dockEnd) = (CGPoint(x: 1.0, y: 0.08), CGPoint(x: 0.0, y: 0.90))
        case .top: (dockStart, dockEnd) = (CGPoint(x: 0.08, y: 1.0), CGPoint(x: 0.90, y: 0.0))
        case .bottom: (dockStart, dockEnd) = (CGPoint(x: 0.08, y: 0.0), CGPoint(x: 0.90, y: 1.0))
        case .none: (dockStart, dockEnd) = (freeStart, freeEnd)
        }
        return (Self.lerpPoint(freeStart, dockStart, dockShade), Self.lerpPoint(freeEnd, dockEnd, dockShade))
    }

    private func alphaScaledColor(_ baseAlpha: Int, r: Int, g: Int, b: Int, boost: Double) -> CGColor {
        let a = min(212.0, max(0.0, Double(baseAlpha) * boost)) / 255.0
        return NSColor(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: CGFloat(a)).cgColor
    }

    private func drawLinearGradient(ctx: CGContext, rect: CGRect, startNorm: CGPoint, endNorm: CGPoint, stops: [(CGFloat, CGColor)]) {
        let colors = stops.map { $0.1 } as CFArray
        let locs = stops.map { $0.0 }
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locs) else { return }
        let start = CGPoint(x: rect.minX + rect.width * startNorm.x, y: rect.minY + rect.height * startNorm.y)
        let end = CGPoint(x: rect.minX + rect.width * endNorm.x, y: rect.minY + rect.height * endNorm.y)
        ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private func drawRadialGradient(ctx: CGContext, center: CGPoint, radius: CGFloat, stops: [(CGFloat, CGColor)]) {
        let colors = stops.map { $0.1 } as CFArray
        let locs = stops.map { $0.0 }
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locs) else { return }
        ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: max(1, radius), options: [.drawsAfterEndLocation])
    }

    private func strokePathWithLinearGradient(
        ctx: CGContext,
        path: CGPath,
        lineWidth: CGFloat,
        bounds: CGRect,
        startNorm: CGPoint,
        endNorm: CGPoint,
        stops: [(CGFloat, CGColor)]
    ) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setLineWidth(lineWidth)
        ctx.setLineJoin(.round)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        drawLinearGradient(ctx: ctx, rect: bounds, startNorm: startNorm, endNorm: endNorm, stops: stops)
        ctx.restoreGState()
    }

    private static func smoothStep(_ t: Double) -> Double {
        let c = QuotaMath.clamp(t, min: 0.0, max: 1.0)
        return c * c * (3.0 - 2.0 * c)
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private static func lerpPoint(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: lerp(Double(a.x), Double(b.x), t), y: lerp(Double(a.y), Double(b.y), t))
    }
}

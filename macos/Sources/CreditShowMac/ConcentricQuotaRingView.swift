import AppKit
import CoreGraphics
import CreditShowCore
import SwiftUI

final class ConcentricQuotaRingView: NSView {
    private var disc: RingDiscViewModel
    private var displayOuter: Double = 0.0
    private var displayInner: Double = 0.0
    private var targetOuter: Double = 0.0
    private var targetInner: Double = 0.0
    private var hasRendered = false
    private var isHovered = false
    private var isPressed = false
    private var animationTimer: Timer?
    private var lastFrameTime: CFAbsoluteTime = 0
    private var trackingArea: NSTrackingArea?

    var onClick: ((RingDiscViewModel, NSView) -> Void)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(disc: RingDiscViewModel) {
        self.disc = disc
        super.init(frame: NSRect(x: 0, y: 0, width: 46, height: 46))
        self.toolTip = disc.tooltipText
        self.targetOuter = disc.outerRing.mode == .value ? QuotaMath.clamp(disc.outerRing.fraction, min: 0, max: 1) : 0
        self.targetInner = disc.innerRing.mode == .value ? QuotaMath.clamp(disc.innerRing.fraction, min: 0, max: 1) : 0
        self.displayOuter = targetOuter
        self.displayInner = targetInner
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopAnimation()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func update(disc next: RingDiscViewModel) {
        let oldOuterMode = disc.outerRing.mode
        let oldInnerMode = disc.innerRing.mode
        disc = next
        toolTip = next.tooltipText

        let nextOuter = next.outerRing.mode == .value ? QuotaMath.clamp(next.outerRing.fraction, min: 0, max: 1) : 0
        let nextInner = next.innerRing.mode == .value ? QuotaMath.clamp(next.innerRing.fraction, min: 0, max: 1) : 0
        targetOuter = nextOuter
        targetInner = nextInner

        if !hasRendered || next.outerRing.mode != .value {
            displayOuter = nextOuter
        } else if oldOuterMode != .value {
            displayOuter = 0
        }

        if !hasRendered || next.innerRing.mode != .value {
            displayInner = nextInner
        } else if oldInnerMode != .value {
            displayInner = 0
        }

        let changed = abs(targetOuter - displayOuter) >= 0.0008 || abs(targetInner - displayInner) >= 0.0008
        if changed && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            startAnimation()
        } else {
            displayOuter = targetOuter
            displayInner = targetInner
            stopAnimation()
        }
        needsDisplay = true
    }

    func setPressed(_ pressed: Bool) {
        if isPressed != pressed {
            isPressed = pressed
            needsDisplay = true
        }
    }

    func triggerClick() {
        onClick?(disc, self)
    }

    var currentDisc: RingDiscViewModel { disc }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
    }

    private func startAnimation() {
        guard animationTimer == nil else { return }
        lastFrameTime = CFAbsoluteTimeGetCurrent()
        animationTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.stepAnimation()
            }
        }
        if let animationTimer {
            RunLoop.main.add(animationTimer, forMode: .common)
        }
    }

    private func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    private func stepAnimation() {
        let now = CFAbsoluteTimeGetCurrent()
        let dt = QuotaMath.clamp(now - lastFrameTime, min: 1.0 / 240.0, max: 1.0 / 30.0)
        lastFrameTime = now

        let alpha = 1.0 - exp(-10.5 * dt)
        displayOuter += (targetOuter - displayOuter) * alpha
        displayInner += (targetInner - displayInner) * alpha

        if abs(targetOuter - displayOuter) < 0.0008 && abs(targetInner - displayInner) < 0.0008 {
            displayOuter = targetOuter
            displayInner = targetInner
            stopAnimation()
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        hasRendered = true

        let w = bounds.width
        let h = bounds.height
        let center = CGPoint(x: w * 0.5, y: h * 0.5)
        let scale: CGFloat = isPressed ? 0.92 : (isHovered ? 1.045 : 1.0)

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -center.x, y: -center.y)

        // Hover / Press soft glass lens halo
        if isHovered || isPressed {
            let haloRect = bounds.insetBy(dx: 1.5, dy: 1.5)
            ctx.saveGState()
            ctx.addEllipse(in: haloRect)
            ctx.clip()
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let colors = (isPressed
                ? [MonoPalette.cgColor(0x3CFFFFFF), MonoPalette.cgColor(0x1AE8EEF8), MonoPalette.cgColor(0x0CFFFFFF)]
                : [MonoPalette.cgColor(0x30FFFFFF), MonoPalette.cgColor(0x12E8EEF8), MonoPalette.cgColor(0x08FFFFFF)]) as CFArray
            if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 0.62, 1.0]) {
                ctx.drawRadialGradient(
                    grad,
                    startCenter: CGPoint(x: w * 0.36, y: h * 0.28),
                    startRadius: 0,
                    endCenter: center,
                    endRadius: min(w, h) * 0.52,
                    options: [.drawsAfterEndLocation]
                )
            }
            ctx.restoreGState()

            ctx.addEllipse(in: haloRect)
            ctx.setStrokeColor(MonoPalette.cgColor(0x42FFFFFF))
            ctx.setLineWidth(0.8)
            ctx.strokePath()
        }

        // Draw concentric quota rings inside 42x42 core
        let ringSize = min(w, h) - 4.0
        guard ringSize > 6 else {
            ctx.restoreGState()
            return
        }

        let outerThickness: CGFloat = 2.6
        let innerThickness: CGFloat = 2.1
        let ringGap: CGFloat = 2.7

        let outerRadius = (ringSize - outerThickness) * 0.5 - 0.4
        let innerRadius = outerRadius - (outerThickness + innerThickness) * 0.5 - ringGap

        if disc.outerRing.mode != .hidden && outerRadius > 1 {
            drawRing(ctx: ctx, center: center, radius: outerRadius, thickness: outerThickness, layer: disc.outerRing, animatedFraction: displayOuter)
        }
        if disc.innerRing.mode != .hidden && innerRadius > 1 {
            drawRing(ctx: ctx, center: center, radius: innerRadius, thickness: innerThickness, layer: disc.innerRing, animatedFraction: displayInner)
        }

        // Center brand glyph
        if let glyphPath = BrandGlyphPaths.path(for: disc.glyph) {
            let iconSize: CGFloat
            switch disc.glyph {
            case .openAi: iconSize = ringSize * 0.37
            case .gemini: iconSize = ringSize * 0.38
            case .anthropic: iconSize = ringSize * 0.40
            case .none: iconSize = ringSize * 0.36
            }
            let gb = glyphPath.boundingBoxOfPath
            let maxDim = max(gb.width, gb.height)
            if maxDim > 0 {
                let s = iconSize / maxDim
                ctx.saveGState()
                ctx.translateBy(x: center.x, y: center.y)
                ctx.scaleBy(x: s, y: s)
                ctx.translateBy(x: -(gb.minX + gb.width * 0.5), y: -(gb.minY + gb.height * 0.5))
                ctx.addPath(glyphPath)
                ctx.setFillColor(MonoPalette.cgColor(disc.glyphColorHex))
                ctx.fillPath(using: .winding)
                ctx.restoreGState()
            }
        }

        ctx.restoreGState()
    }

    private func drawRing(
        ctx: CGContext,
        center: CGPoint,
        radius: CGFloat,
        thickness: CGFloat,
        layer: RingLayerState,
        animatedFraction: Double
    ) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.saveGState()
        ctx.setLineCap(.round)

        switch layer.mode {
        case .hidden:
            break
        case .missing:
            ctx.setStrokeColor(MonoPalette.cgColor(layer.trackColorHex))
            ctx.setLineWidth(max(1.3, thickness - 0.9))
            ctx.strokeEllipse(in: rect)
        case .pendingReset:
            ctx.setStrokeColor(MonoPalette.cgColor(layer.trackColorHex))
            let lw = max(1.5, thickness - 0.5)
            ctx.setLineWidth(lw)
            ctx.setLineDash(phase: 0, lengths: [2.4 * lw, 2.8 * lw])
            ctx.strokeEllipse(in: rect)
        case .exhausted:
            ctx.setStrokeColor(MonoPalette.cgColor(layer.trackColorHex))
            ctx.setLineWidth(thickness)
            ctx.strokeEllipse(in: rect)
        case .value:
            ctx.setStrokeColor(MonoPalette.cgColor(layer.trackColorHex))
            ctx.setLineWidth(thickness)
            ctx.strokeEllipse(in: rect)

            let frac = QuotaMath.clamp(animatedFraction, min: 0.0, max: 1.0)
            if frac > 0.0 {
                ctx.setStrokeColor(MonoPalette.cgColor(layer.arcColorHex))
                ctx.setLineWidth(thickness)
                if frac >= 0.999 {
                    ctx.strokeEllipse(in: rect)
                } else {
                    let sweepRad = max(7.0, frac * 360.0) * .pi / 180.0
                    let startRad = -CGFloat.pi * 0.5
                    let endRad = startRad + CGFloat(sweepRad)
                    ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: endRad, clockwise: false)
                    ctx.strokePath()
                }
            }
        }
        ctx.restoreGState()
    }
}

struct QuotaProgressBarView: View {
    let layer: RingLayerState

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            guard w > 1, h > 1, layer.mode != .hidden else { return }
            let radius = min(w, h) * 0.5
            let trackRect = CGRect(x: 0, y: 0, width: w, height: h)

            switch layer.mode {
            case .hidden:
                break
            case .missing:
                let stroke: CGFloat = 1.0
                let insetRect = trackRect.insetBy(dx: stroke * 0.5, dy: stroke * 0.5)
                let path = Path(roundedRect: insetRect, cornerRadius: min(insetRect.width, insetRect.height) * 0.5)
                context.stroke(path, with: .color(MonoPalette.swiftUIColor(layer.trackColorHex)), lineWidth: stroke)
            case .pendingReset:
                let stroke = max(1.6, h * 0.34)
                let half = stroke * 0.5
                guard w > stroke else { return }
                var line = Path()
                line.move(to: CGPoint(x: half, y: h * 0.5))
                line.addLine(to: CGPoint(x: w - half, y: h * 0.5))
                context.stroke(
                    line,
                    with: .color(MonoPalette.swiftUIColor(layer.trackColorHex)),
                    style: StrokeStyle(lineWidth: stroke, lineCap: .round, dash: [2.4 * stroke, 2.8 * stroke])
                )
            case .exhausted:
                context.fill(Path(roundedRect: trackRect, cornerRadius: radius), with: .color(MonoPalette.swiftUIColor(layer.trackColorHex)))
            case .value:
                context.fill(Path(roundedRect: trackRect, cornerRadius: radius), with: .color(MonoPalette.swiftUIColor(layer.trackColorHex)))
                let frac = QuotaMath.clamp(layer.fraction, min: 0.0, max: 1.0)
                guard frac > 0 else { return }
                let fillW = frac >= 0.999 ? w : min(w, max(h, w * CGFloat(frac)))
                let fillRect = CGRect(x: 0, y: 0, width: fillW, height: h)
                context.fill(Path(roundedRect: fillRect, cornerRadius: min(fillW, h) * 0.5), with: .color(MonoPalette.swiftUIColor(layer.arcColorHex)))
            }
        }
        .frame(height: 6)
    }
}

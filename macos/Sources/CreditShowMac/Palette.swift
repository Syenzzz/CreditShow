import AppKit
import CoreGraphics
import CreditShowCore
import SwiftUI

enum BrandGlyph: Equatable, Hashable {
    case none
    case openAi
    case gemini
    case anthropic
}

enum MonoPalette {
    static func nsColor(_ hexARGB: UInt32) -> NSColor {
        let a = CGFloat((hexARGB >> 24) & 0xFF) / 255.0
        let r = CGFloat((hexARGB >> 16) & 0xFF) / 255.0
        let g = CGFloat((hexARGB >> 8) & 0xFF) / 255.0
        let b = CGFloat(hexARGB & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    static func cgColor(_ hexARGB: UInt32) -> CGColor {
        nsColor(hexARGB).cgColor
    }

    static func swiftUIColor(_ hexARGB: UInt32) -> Color {
        let a = Double((hexARGB >> 24) & 0xFF) / 255.0
        let r = Double((hexARGB >> 16) & 0xFF) / 255.0
        let g = Double((hexARGB >> 8) & 0xFF) / 255.0
        let b = Double(hexARGB & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    static func appFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let fontName: String
        switch weight {
        case .semibold, .bold, .heavy, .black:
            fontName = "PingFangSC-Semibold"
        case .medium:
            fontName = "PingFangSC-Medium"
        default:
            fontName = "PingFangSC-Regular"
        }
        if NSFont(name: fontName, size: size) != nil {
            return Font.custom(fontName, size: size)
        }
        return Font.system(size: size, weight: weight)
    }

    static let textPrimaryHex: UInt32 = 0xFFECEFF4
    static let textSecondaryHex: UInt32 = 0xFFA0A6B1
    static let textMutedHex: UInt32 = 0xFF727883

    static let glyphActiveHex: UInt32 = 0xE8E2E6EC
    static let glyphMutedHex: UInt32 = 0xA49BA2AE
    static let glyphDimHex: UInt32 = 0x529BA2AE

    static let arcOuterHex: UInt32 = 0xF5E6EAF0
    static let arcInnerHex: UInt32 = 0xE2868E9B
    static let arcOuterStaleHex: UInt32 = 0xA49CA4B0
    static let arcInnerStaleHex: UInt32 = 0x88676E7A

    static let arcOuterWarnHex: UInt32 = 0xF5EAB95E
    static let arcInnerWarnHex: UInt32 = 0xE2AD8748
    static let arcOuterWarnStaleHex: UInt32 = 0x9EB4945B
    static let arcInnerWarnStaleHex: UInt32 = 0x82846E4A

    static let arcOuterLowHex: UInt32 = 0xF5EE6B6B
    static let arcInnerLowHex: UInt32 = 0xE2C45C5E
    static let arcOuterLowStaleHex: UInt32 = 0xA3C46E6F
    static let arcInnerLowStaleHex: UInt32 = 0x8A9B5658

    static let trackOuterHex: UInt32 = 0x26FFFFFF
    static let trackInnerHex: UInt32 = 0x1BFFFFFF
    static let exhaustedOuterHex: UInt32 = 0x59E85E5E
    static let exhaustedInnerHex: UInt32 = 0x47D85656
    static let exhaustedStaleHex: UInt32 = 0x3DB85A5A
    static let exhaustedDetailHex: UInt32 = 0x47E85E5E
    static let exhaustedDetailStaleHex: UInt32 = 0x34B85A5A
    static let missingOuterHex: UInt32 = 0x2AFFFFFF
    static let missingInnerHex: UInt32 = 0x1CFFFFFF
    static let pendingRingHex: UInt32 = 0x78ACB4C0

    static func resolveArcColorHex(band: QuotaColorBand, isOuterFiveHour: Bool, isStale: Bool) -> UInt32 {
        switch (band, isStale, isOuterFiveHour) {
        case (.normal, false, true): return arcOuterHex
        case (.normal, false, false): return arcInnerHex
        case (.normal, true, true): return arcOuterStaleHex
        case (.normal, true, false): return arcInnerStaleHex
        case (.warning, false, true): return arcOuterWarnHex
        case (.warning, false, false): return arcInnerWarnHex
        case (.warning, true, true): return arcOuterWarnStaleHex
        case (.warning, true, false): return arcInnerWarnStaleHex
        case (.low, false, true): return arcOuterLowHex
        case (.low, false, false): return arcInnerLowHex
        case (.low, true, true): return arcOuterLowStaleHex
        case (.low, true, false): return arcInnerLowStaleHex
        }
    }

    static func resolveExhaustedTrackHex(isOuterFiveHour: Bool, isStale: Bool, forDetailBar: Bool) -> UInt32 {
        if forDetailBar {
            return isStale ? exhaustedDetailStaleHex : exhaustedDetailHex
        }
        if isStale {
            return exhaustedStaleHex
        }
        return isOuterFiveHour ? exhaustedOuterHex : exhaustedInnerHex
    }

    static let textPrimary = swiftUIColor(0xFFF0F3F8)
    static let textSecondary = swiftUIColor(0xFFA3AAB6)
    static let textMuted = swiftUIColor(0xFF777E8A)
    static let divider = swiftUIColor(0x24FFFFFF)
    static let planBadgeBg = swiftUIColor(0x16FFFFFF)
    static let planBadgeBorder = swiftUIColor(0x2AFFFFFF)
    static let outerHairline = swiftUIColor(0x88000000)

    static let popupSurfaceGradient = LinearGradient(
        stops: [
            .init(color: swiftUIColor(0xCE111318), location: 0.0),
            .init(color: swiftUIColor(0xDF08090C), location: 0.46),
            .init(color: swiftUIColor(0xE8050608), location: 0.86),
            .init(color: swiftUIColor(0xE00C0E12), location: 1.0)
        ],
        startPoint: UnitPoint(x: 0.06, y: 0.0),
        endPoint: UnitPoint(x: 0.94, y: 1.0)
    )

    static let popupFresnelGradient = LinearGradient(
        stops: [
            .init(color: swiftUIColor(0x66FFFFFF), location: 0.0),
            .init(color: swiftUIColor(0x19E4EAF4), location: 0.46),
            .init(color: swiftUIColor(0x38ECF0F8), location: 1.0)
        ],
        startPoint: UnitPoint(x: 0.06, y: 0.0),
        endPoint: UnitPoint(x: 0.94, y: 1.0)
    )

    static let popupAmbientSheen = RadialGradient(
        stops: [
            .init(color: swiftUIColor(0x20FFFFFF), location: 0.0),
            .init(color: swiftUIColor(0x0AE8EDF5), location: 0.48),
            .init(color: swiftUIColor(0x00FFFFFF), location: 1.0)
        ],
        center: UnitPoint(x: 0.22, y: 0.02),
        startRadius: 0,
        endRadius: 210
    )
}

enum BrandGlyphPaths {
    static let openAi: CGPath = SvgPathParser.parse(
        "M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z"
    )

    static let gemini: CGPath = SvgPathParser.parse(
        "M12 0 C12 6.6274 6.6274 12 0 12 C6.6274 12 12 17.3726 12 24 C12 17.3726 17.3726 12 24 12 C17.3726 12 12 6.6274 12 0 Z"
    )

    static let anthropic: CGPath = SvgPathParser.parse(
        "M4.709 15.955l4.72-2.647.08-.23-.08-.128H9.2l-.79-.048-2.698-.073-2.339-.097-2.266-.122-.571-.121L0 11.784l.055-.352.48-.321.686.06 1.52.103 2.278.158 1.652.097 2.449.255h.389l.055-.157-.134-.098-.103-.097-2.358-1.596-2.552-1.688-1.336-.972-.724-.491-.364-.462-.158-1.008.656-.722.881.06.225.061.893.686 1.908 1.476 2.491 1.833.365.304.145-.103.019-.073-.164-.274-1.355-2.446-1.446-2.49-.644-1.032-.17-.619a2.97 2.97 0 0 1 -.104-.729L6.283.134 6.696 0l.996.134.42.364.62 1.414 1.002 2.229 1.555 3.03.456.898.243.832.091.255h.158V9.01l.128-1.706.237-2.095.23-2.695.08-.76.376-.91.747-.492.584.28.48.685-.067.444-.286 1.851-.559 2.903-.364 1.942h.212l.243-.242.985-1.306 1.652-2.064.73-.82.85-.904.547-.431h1.033l.76 1.129-.34 1.166-1.064 1.347-.881 1.142-1.264 1.7-.79 1.36.073.11.188-.02 2.856-.606 1.543-.28 1.841-.315.833.388.091.395-.328.807-1.969.486-2.309.462-3.439.813-.042.03.049.061 1.549.146.662.036h1.622l3.02.225.79.522.474.638-.079.485-1.215.62-1.64-.389-3.829-.91-1.312-.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33.127.578-.322.455-.34-.049-2.205-1.657-.851-.747-1.926-1.62h-.128v.17l.444.649 2.345 3.521.122 1.08-.17.353-.608.213-.668-.122-1.374-1.925-1.415-2.167-1.143-1.943-.14.08-.674 7.254-.316.37-.729.28-.607-.461-.322-.747.322-1.476.389-1.924.315-1.53.286-1.9.17-.632-.012-.042-.14.018-1.434 1.967-2.18 2.945-1.726 1.845-.414.164-.717-.37.067-.662.401-.589 2.388-3.036 1.44-1.882.93-1.086-.006-.158h-.055L4.132 18.56l-1.13.146-.487-.456.061-.746.231-.243 1.908-1.312-.006.006z"
    )

    static func path(for glyph: BrandGlyph) -> CGPath? {
        switch glyph {
        case .openAi: return openAi
        case .gemini: return gemini
        case .anthropic: return anthropic
        case .none: return nil
        }
    }
}

private enum SvgPathParser {
    static func parse(_ data: String) -> CGPath {
        let path = CGMutablePath()
        let chars = Array(data)
        var i = 0
        let n = chars.count
        var cmd: Character = " "
        var cur = CGPoint.zero
        var start = CGPoint.zero

        func skipSep() {
            while i < n && (chars[i] == " " || chars[i] == "," || chars[i] == "\t" || chars[i] == "\n" || chars[i] == "\r") {
                i += 1
            }
        }

        func readFlag() -> Bool? {
            skipSep()
            guard i < n else { return nil }
            if chars[i] == "0" { i += 1; return false }
            if chars[i] == "1" { i += 1; return true }
            return nil
        }

        func readNumber() -> CGFloat? {
            skipSep()
            guard i < n else { return nil }
            let startIdx = i
            if chars[i] == "+" || chars[i] == "-" {
                i += 1
            }
            var hasDigits = false
            while i < n && chars[i].isNumber {
                hasDigits = true
                i += 1
            }
            if i < n && chars[i] == "." {
                i += 1
                while i < n && chars[i].isNumber {
                    hasDigits = true
                    i += 1
                }
            }
            if hasDigits && i < n && (chars[i] == "e" || chars[i] == "E") {
                i += 1
                if i < n && (chars[i] == "+" || chars[i] == "-") {
                    i += 1
                }
                while i < n && chars[i].isNumber {
                    i += 1
                }
            }
            guard hasDigits else {
                i = startIdx
                return nil
            }
            let token = String(chars[startIdx..<i])
            return Double(token).map { CGFloat($0) }
        }

        func hasNextNumber() -> Bool {
            let saved = i
            skipSep()
            guard i < n else { i = saved; return false }
            let ch = chars[i]
            let result = ch.isNumber || ch == "." || ch == "-" || ch == "+"
            i = saved
            return result
        }

        while i < n {
            skipSep()
            guard i < n else { break }
            if chars[i].isLetter {
                cmd = chars[i]
                i += 1
            }

            switch cmd {
            case "M", "m":
                guard let x = readNumber(), let y = readNumber() else { break }
                let pt = cmd == "m" ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.move(to: pt)
                cur = pt
                start = pt
                cmd = cmd == "m" ? "l" : "L"

            case "L", "l":
                while hasNextNumber(), let x = readNumber(), let y = readNumber() {
                    let pt = cmd == "l" ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                    path.addLine(to: pt)
                    cur = pt
                }

            case "H", "h":
                while hasNextNumber(), let x = readNumber() {
                    let nx = cmd == "h" ? cur.x + x : x
                    let pt = CGPoint(x: nx, y: cur.y)
                    path.addLine(to: pt)
                    cur = pt
                }

            case "V", "v":
                while hasNextNumber(), let y = readNumber() {
                    let ny = cmd == "v" ? cur.y + y : y
                    let pt = CGPoint(x: cur.x, y: ny)
                    path.addLine(to: pt)
                    cur = pt
                }

            case "C", "c":
                while hasNextNumber(),
                      let x1 = readNumber(), let y1 = readNumber(),
                      let x2 = readNumber(), let y2 = readNumber(),
                      let x = readNumber(), let y = readNumber()
                {
                    let rel = cmd == "c"
                    let c1 = rel ? CGPoint(x: cur.x + x1, y: cur.y + y1) : CGPoint(x: x1, y: y1)
                    let c2 = rel ? CGPoint(x: cur.x + x2, y: cur.y + y2) : CGPoint(x: x2, y: y2)
                    let end = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                    path.addCurve(to: end, control1: c1, control2: c2)
                    cur = end
                }

            case "A", "a":
                while hasNextNumber(),
                      let rx = readNumber(), let ry = readNumber(),
                      let xAxisRot = readNumber(),
                      let largeArc = readFlag(), let sweep = readFlag(),
                      let x = readNumber(), let y = readNumber()
                {
                    let end = cmd == "a" ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                    addSvgArc(to: path, from: cur, to: end, rx: rx, ry: ry, xAxisRotationDeg: xAxisRot, largeArc: largeArc, sweep: sweep)
                    cur = end
                }

            case "Z", "z":
                path.closeSubpath()
                cur = start

            default:
                i += 1
            }
        }

        return path
    }

    private static func addSvgArc(
        to path: CGMutablePath,
        from p1: CGPoint,
        to p2: CGPoint,
        rx rawRx: CGFloat,
        ry rawRy: CGFloat,
        xAxisRotationDeg: CGFloat,
        largeArc: Bool,
        sweep: Bool
    ) {
        if p1 == p2 { return }
        var rx = abs(rawRx)
        var ry = abs(rawRy)
        if rx < 1e-6 || ry < 1e-6 {
            path.addLine(to: p2)
            return
        }

        let phi = xAxisRotationDeg * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        let dx2 = (p1.x - p2.x) * 0.5
        let dy2 = (p1.y - p2.y) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1.0 {
            let s = sqrt(lambda)
            rx *= s
            ry *= s
        }

        let rx2 = rx * rx
        let ry2 = ry * ry
        let x1p2 = x1p * x1p
        let y1p2 = y1p * y1p
        let num = max(0, rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2)
        let den = rx2 * y1p2 + ry2 * x1p2
        let factor = (largeArc == sweep ? -1.0 : 1.0) * (den > 1e-9 ? sqrt(num / den) : 0.0)

        let cxp = factor * (rx * y1p) / ry
        let cyp = factor * -(ry * x1p) / rx

        let cx = cosPhi * cxp - sinPhi * cyp + (p1.x + p2.x) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (p1.y + p2.y) * 0.5

        func vecAngle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            let ratio = max(-1.0, min(1.0, len > 1e-9 ? dot / len : 1.0))
            let sign: CGFloat = (ux * vy - uy * vx) < 0 ? -1.0 : 1.0
            return sign * acos(ratio)
        }

        let theta1 = vecAngle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var dTheta = vecAngle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && dTheta > 0 {
            dTheta -= 2.0 * .pi
        } else if sweep && dTheta < 0 {
            dTheta += 2.0 * .pi
        }

        let segments = max(1, Int(ceil(abs(dTheta) / (.pi * 0.5))))
        let delta = dTheta / CGFloat(segments)
        let alpha = (4.0 / 3.0) * tan(delta * 0.25)

        var angle = theta1
        for _ in 0..<segments {
            let nextAngle = angle + delta
            let cosA = cos(angle), sinA = sin(angle)
            let cosB = cos(nextAngle), sinB = sin(nextAngle)

            let e1x = cosA - alpha * sinA
            let e1y = sinA + alpha * cosA
            let e2x = cosB + alpha * sinB
            let e2y = sinB - alpha * cosB

            func mapPoint(_ ex: CGFloat, _ ey: CGFloat) -> CGPoint {
                CGPoint(
                    x: cx + cosPhi * (rx * ex) - sinPhi * (ry * ey),
                    y: cy + sinPhi * (rx * ex) + cosPhi * (ry * ey)
                )
            }

            path.addCurve(to: mapPoint(cosB, sinB), control1: mapPoint(e1x, e1y), control2: mapPoint(e2x, e2y))
            angle = nextAngle
        }
    }
}

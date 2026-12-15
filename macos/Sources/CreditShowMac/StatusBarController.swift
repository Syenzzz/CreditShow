import AppKit
import CoreGraphics
import CreditShowCore

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var appearanceObservation: NSKeyValueObservation?
    private var lastSummary = TrayRingSummary(minRemainingFraction: nil, minFiveHourFraction: nil, minSevenDayFraction: nil, severity: .noData, tooltipText: "CreditShow")

    private let isSnapToEdge: () -> Bool
    private let isLaunchAtStartup: () -> Bool
    private let getLaunchAtStartupMenuLabel: (() -> String)?
    private let getServiceOrder: () -> [ServiceId]
    private let getVisibleServices: () -> [ServiceId]
    private let onSetServiceVisibility: (ServiceId, Bool) -> Void
    private let getAntigravityPlan: () -> String?
    private let onSetAntigravityPlan: (String?) -> Void
    private let onShowWindow: () -> Void
    private let onRefresh: () -> Void
    private let onOpenCustomOrder: () -> Void
    private let onToggleSnapToEdge: () -> Void
    private let onToggleLaunchAtStartup: () -> Void
    private let getUpdateMenuLabel: () -> String
    private let onCheckUpdates: () -> Void
    private let onExit: () -> Void
    private let onMenuWillOpen: () -> Void

    init(
        isSnapToEdge: @escaping () -> Bool,
        isLaunchAtStartup: @escaping () -> Bool,
        getLaunchAtStartupMenuLabel: (() -> String)? = nil,
        getServiceOrder: @escaping () -> [ServiceId],
        getVisibleServices: @escaping () -> [ServiceId],
        onSetServiceVisibility: @escaping (ServiceId, Bool) -> Void,
        getAntigravityPlan: @escaping () -> String?,
        onSetAntigravityPlan: @escaping (String?) -> Void,
        onShowWindow: @escaping () -> Void,
        onRefresh: @escaping () -> Void,
        onOpenCustomOrder: @escaping () -> Void,
        onToggleSnapToEdge: @escaping () -> Void,
        onToggleLaunchAtStartup: @escaping () -> Void,
        getUpdateMenuLabel: @escaping () -> String,
        onCheckUpdates: @escaping () -> Void,
        onExit: @escaping () -> Void,
        onMenuWillOpen: @escaping () -> Void = {}
    ) {
        self.isSnapToEdge = isSnapToEdge
        self.isLaunchAtStartup = isLaunchAtStartup
        self.getLaunchAtStartupMenuLabel = getLaunchAtStartupMenuLabel
        self.getServiceOrder = getServiceOrder
        self.getVisibleServices = getVisibleServices
        self.onSetServiceVisibility = onSetServiceVisibility
        self.getAntigravityPlan = getAntigravityPlan
        self.onSetAntigravityPlan = onSetAntigravityPlan
        self.onShowWindow = onShowWindow
        self.onRefresh = onRefresh
        self.onOpenCustomOrder = onOpenCustomOrder
        self.onToggleSnapToEdge = onToggleSnapToEdge
        self.onToggleLaunchAtStartup = onToggleLaunchAtStartup
        self.getUpdateMenuLabel = getUpdateMenuLabel
        self.onCheckUpdates = onCheckUpdates
        self.onExit = onExit
        self.onMenuWillOpen = onMenuWillOpen

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        menu.delegate = self
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusButtonClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    self?.refreshIcon()
                }
            }
        }
        refreshIcon()
    }

    var isReady: Bool { statusItem.button != nil }

    func updateRing(_ summary: TrayRingSummary) {
        lastSummary = summary
        refreshIcon()
    }

    @objc private func statusButtonClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            onShowWindow()
            return
        }
        let isRightClick = event.type == .rightMouseUp || event.modifierFlags.contains(.control)
        if isRightClick {
            onMenuWillOpen()
            rebuildMenu()
            let anchor = NSPoint(x: 0, y: sender.bounds.height + 4)
            menu.popUp(positioning: nil, at: anchor, in: sender)
        } else {
            onShowWindow()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        onMenuWillOpen()
    }

    func buildContextMenu() -> NSMenu {
        let contextMenu = NSMenu()
        populateMenu(contextMenu)
        return contextMenu
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        populateMenu(menu)
    }

    private func populateMenu(_ targetMenu: NSMenu) {
        targetMenu.autoenablesItems = false
        let order = getServiceOrder()
        let visible = getVisibleServices()
        for service in order {
            let isShown = visible.contains(service)
            let item = NSMenuItem(title: QuotaMath.defaultDisplayName(service), action: #selector(toggleServiceAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = service.rawValue
            item.state = isShown ? .on : .off
            item.isEnabled = !isShown || visible.count > 1
            targetMenu.addItem(item)
        }

        targetMenu.addItem(.separator())

        let planMenu = NSMenu(title: "Google 订阅")
        let currentPlan = getAntigravityPlan()
        let noneItem = NSMenuItem(title: "不显示", action: #selector(selectPlanAction(_:)), keyEquivalent: "")
        noneItem.target = self
        noneItem.representedObject = ""
        noneItem.state = (currentPlan == nil || currentPlan!.isEmpty) ? .on : .off
        planMenu.addItem(noneItem)
        planMenu.addItem(.separator())

        for option in AppSettings.antigravityPlanOptions {
            let optItem = NSMenuItem(title: option, action: #selector(selectPlanAction(_:)), keyEquivalent: "")
            optItem.target = self
            optItem.representedObject = option
            optItem.state = currentPlan?.caseInsensitiveCompare(option) == .orderedSame ? .on : .off
            planMenu.addItem(optItem)
        }
        let planParent = NSMenuItem(title: "Google 订阅", action: nil, keyEquivalent: "")
        planParent.submenu = planMenu
        targetMenu.addItem(planParent)

        targetMenu.addItem(.separator())

        let showItem = NSMenuItem(title: "显示悬浮条", action: #selector(showWindowAction), keyEquivalent: "")
        showItem.target = self
        targetMenu.addItem(showItem)

        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(refreshAction), keyEquivalent: "r")
        refreshItem.target = self
        targetMenu.addItem(refreshItem)

        let orderItem = NSMenuItem(title: "自定义排序", action: #selector(openCustomOrderAction), keyEquivalent: "")
        orderItem.target = self
        targetMenu.addItem(orderItem)

        let snapItem = NSMenuItem(title: "贴边吸附", action: #selector(toggleSnapAction), keyEquivalent: "")
        snapItem.target = self
        snapItem.state = isSnapToEdge() ? .on : .off
        targetMenu.addItem(snapItem)

        let startupConfigured = isLaunchAtStartup()
        let startupTitle = getLaunchAtStartupMenuLabel?() ?? (startupConfigured ? "开机自启（已写入登录项）" : "开机自启")
        let startupItem = NSMenuItem(title: startupTitle, action: #selector(toggleStartupAction), keyEquivalent: "")
        startupItem.target = self
        startupItem.state = startupConfigured ? .on : .off
        startupItem.toolTip = "仅写入用户 LaunchAgent 登录项；实际生效受“系统设置 › 通用 › 登录项”授权控制。"
        targetMenu.addItem(startupItem)

        let updateItem = NSMenuItem(title: getUpdateMenuLabel(), action: #selector(checkUpdatesAction), keyEquivalent: "")
        updateItem.target = self
        targetMenu.addItem(updateItem)

        targetMenu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出", action: #selector(exitAction), keyEquivalent: "q")
        quitItem.target = self
        targetMenu.addItem(quitItem)
    }

    @objc private func toggleServiceAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let service = ServiceId(rawValue: raw) else { return }
        onSetServiceVisibility(service, sender.state != .on)
    }

    @objc private func selectPlanAction(_ sender: NSMenuItem) {
        let raw = sender.representedObject as? String
        onSetAntigravityPlan((raw == nil || raw!.isEmpty) ? nil : raw)
    }

    @objc private func showWindowAction() { onShowWindow() }
    @objc private func refreshAction() { onRefresh() }
    @objc private func openCustomOrderAction() { onOpenCustomOrder() }
    @objc private func toggleSnapAction() { onToggleSnapToEdge() }
    @objc private func toggleStartupAction() { onToggleLaunchAtStartup() }
    @objc private func checkUpdatesAction() { onCheckUpdates() }
    @objc private func exitAction() { onExit() }

    private func refreshIcon() {
        guard let button = statusItem.button else { return }
        let isLightMenuBar = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        let image = Self.renderStatusBarImage(summary: lastSummary, isLightMenuBar: isLightMenuBar)
        image.isTemplate = false
        button.image = image
        button.toolTip = lastSummary.tooltipText
    }

    static func renderStatusBarImage(summary: TrayRingSummary, isLightMenuBar: Bool) -> NSImage {
        let ptSize: CGFloat = 18
        let image = NSImage(size: NSSize(width: ptSize, height: ptSize), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.scaleBy(x: rect.width / 128.0, y: rect.height / 128.0)

            let hasData = summary.severity == .value
            let outerRatio: Double? = hasData
                ? (summary.minFiveHourFraction ?? (summary.minSevenDayFraction != nil ? nil : summary.minRemainingFraction))
                : nil
            let innerRatio: Double? = hasData ? summary.minSevenDayFraction : nil

            let fgOuter = isLightMenuBar
                ? NSColor(srgbRed: 22.0 / 255.0, green: 25.0 / 255.0, blue: 32.0 / 255.0, alpha: 245.0 / 255.0).cgColor
                : NSColor(srgbRed: 240.0 / 255.0, green: 244.0 / 255.0, blue: 250.0 / 255.0, alpha: 248.0 / 255.0).cgColor
            let fgInner = isLightMenuBar
                ? NSColor(srgbRed: 76.0 / 255.0, green: 84.0 / 255.0, blue: 98.0 / 255.0, alpha: 196.0 / 255.0).cgColor
                : NSColor(srgbRed: 154.0 / 255.0, green: 162.0 / 255.0, blue: 176.0 / 255.0, alpha: 204.0 / 255.0).cgColor
            let trackNormal = isLightMenuBar
                ? NSColor(srgbRed: 22.0 / 255.0, green: 25.0 / 255.0, blue: 32.0 / 255.0, alpha: 64.0 / 255.0).cgColor
                : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 72.0 / 255.0).cgColor
            let trackExhausted = isLightMenuBar
                ? NSColor(srgbRed: 52.0 / 255.0, green: 58.0 / 255.0, blue: 68.0 / 255.0, alpha: 100.0 / 255.0).cgColor
                : NSColor(srgbRed: 200.0 / 255.0, green: 208.0 / 255.0, blue: 220.0 / 255.0, alpha: 104.0 / 255.0).cgColor
            let coreColor = hasData
                ? fgOuter
                : (isLightMenuBar
                    ? NSColor(srgbRed: 48.0 / 255.0, green: 54.0 / 255.0, blue: 66.0 / 255.0, alpha: 164.0 / 255.0).cgColor
                    : NSColor(srgbRed: 210.0 / 255.0, green: 218.0 / 255.0, blue: 230.0 / 255.0, alpha: 174.0 / 255.0).cgColor)

            drawGaugeRing(ctx: ctx, rect: CGRect(x: 13, y: 13, width: 102, height: 102), thickness: 12.8, fraction: outerRatio, arcColor: fgOuter, trackColor: trackNormal, exhaustedColor: trackExhausted)
            drawGaugeRing(ctx: ctx, rect: CGRect(x: 38.5, y: 38.5, width: 51, height: 51), thickness: 10.8, fraction: innerRatio, arcColor: fgInner, trackColor: trackNormal, exhaustedColor: trackExhausted)

            ctx.setFillColor(coreColor)
            ctx.fillEllipse(in: CGRect(x: 54.5, y: 54.5, width: 19, height: 19))
            return true
        }
        return image
    }

    private static func drawGaugeRing(
        ctx: CGContext,
        rect: CGRect,
        thickness: CGFloat,
        fraction: Double?,
        arcColor: CGColor,
        trackColor: CGColor,
        exhaustedColor: CGColor
    ) {
        let isExhausted = fraction != nil && fraction! <= 0.0
        ctx.saveGState()
        ctx.setStrokeColor(isExhausted ? exhaustedColor : trackColor)
        ctx.setLineWidth(thickness)
        ctx.strokeEllipse(in: rect)

        if let ratio = fraction, ratio > 0.0 {
            let clamped = QuotaMath.clamp(ratio, min: 0.0, max: 1.0)
            ctx.setStrokeColor(arcColor)
            ctx.setLineWidth(thickness + 0.2)
            ctx.setLineCap(.round)
            if clamped >= 0.999 {
                ctx.strokeEllipse(in: rect)
            } else {
                let sweep = max(18.0, clamped * 360.0) * .pi / 180.0
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let radius = rect.width * 0.5
                ctx.addArc(center: center, radius: radius, startAngle: -.pi * 0.5, endAngle: -.pi * 0.5 + CGFloat(sweep), clockwise: false)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }
}

import AppKit
import CreditShowCore
import SwiftUI

private final class DockBorderlessPanel: NSPanel {
    var onKeyAction: ((NSEvent) -> Bool)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyAction?(event) == true {
            return
        }
        super.keyDown(with: event)
    }
}

private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
}

private final class DockInteractionView: NSView {
    var onMouseEntered: ((CGPoint) -> Void)?
    var onMouseMoved: ((CGPoint) -> Void)?
    var onMouseExited: (() -> Void)?
    var onMouseDown: ((NSEvent) -> Void)?
    var onMouseDragged: ((NSEvent) -> Void)?
    var onMouseUp: ((NSEvent) -> Void)?
    var onRightMouseDown: ((NSEvent) -> Void)?

    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onMouseEntered?(convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        onMouseMoved?(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExited?()
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(event)
    }

    override func mouseDragged(with event: NSEvent) {
        onMouseDragged?(event)
    }

    override func mouseUp(with event: NSEvent) {
        onMouseUp?(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightMouseDown?(event)
    }
}

@MainActor
final class FloatingDockController {
    private enum MotionMode {
        case idle
        case peeling
        case freeDrag
        case settling
    }

    private static let dragThreshold: Double = 5.0
    private static let detachDistance: Double = 24.0
    private static let maxPullStretch: Double = 6.5
    private static let bulgeStartGap: Double = 32.0
    private static let bridgeAttachGap: Double = 20.0
    private static let bridgeDetachGap: Double = 26.0
    private static let discSize: Double = 46.0
    private static let dividerSpan: Double = 7.0
    private static let majorPaddingTotal: Double = 18.0

    private let viewModel: MainViewModel
    private let panel: DockBorderlessPanel
    private let rootView: DockInteractionView
    private let glassView = LiquidGlassView()
    private let discContainer = FlippedContainerView()
    private var discViews: [ConcentricQuotaRingView] = []
    private var separatorViews: [NSView] = []

    private let detailPanel = FloatingGlassPopoverPanel()
    private let orderPanel = FloatingGlassPopoverPanel()
    private var detailHosting: NSHostingView<DetailCardView>?
    private var orderHosting: NSHostingView<OrderCardView>?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?

    private let saveSettings: (AppSettings) -> Void
    private let refreshAction: () -> Void
    private let setServiceOrderAction: ([ServiceId]) -> Void
    private let setClaudeConnection: (Bool) -> Void
    private let contextMenuProvider: () -> NSMenu

    private(set) var currentSettings: AppSettings
    private var currentEdge: DockEdge
    private var surfaceEdge: DockEdge
    private var previewEdge: DockEdge
    private var bridgeEdge: DockEdge = .none
    private var bridgeConnected = false
    private var bridgeAmount = 0.0
    private var bridgeTarget = 0.0
    private var bridgeBulge = 0.0
    private var bridgeBulgeTarget = 0.0
    private var bridgeShear = 0.0
    private var wallGap = 200.0
    private var allowWallClip: Bool
    private var isHorizontal = false

    private var motionMode: MotionMode = .idle
    private var dragPending = false
    private var didDrag = false
    private weak var pressedDiscView: ConcentricQuotaRingView?
    private var pressCursorTopLeft = CGPoint.zero
    private var anchorEdge: DockEdge = .right
    private var anchorLeft = 0.0
    private var anchorTop = 0.0
    private var anchorWorkArea = RectBounds(left: 0, top: 0, width: 1440, height: 900)

    private var winX = 0.0
    private var winY = 0.0
    private var winW = WindowPlacementHelper.dockWindowWidth
    private var winH = 158.0
    private var targetX = 0.0
    private var targetY = 0.0
    private var smoothVelX = 0.0
    private var smoothVelY = 0.0

    private var adhesion = 1.0
    private var adhesionTarget = 1.0
    private var wallAnchor = 1.0
    private var wallAnchorTarget = 1.0
    private var wallTether = 1.0
    private var wallTetherTarget = 1.0
    private var pullStretch = 0.0
    private var pullTarget = 0.0
    private var collapse = 0.0
    private var collapseTarget = 0.0
    private var shadowElevation = 0.0
    private var shadowTarget = 0.0
    private var isHovered = false
    private var specPos = CGPoint(x: 0.28, y: 0.24)
    private var specTarget = CGPoint(x: 0.28, y: 0.24)
    private var specIntensity = 0.0
    private var shimmerProgress = -1.0
    private var flowPhase = 0.0
    private var breath = 0.0

    private var renderTimer: Timer?
    private var lastFrameTime: CFAbsoluteTime = 0

    init(
        viewModel: MainViewModel,
        initialSettings: AppSettings,
        saveSettings: @escaping (AppSettings) -> Void,
        refreshAction: @escaping () -> Void,
        setServiceOrderAction: @escaping ([ServiceId]) -> Void,
        setClaudeConnection: @escaping (Bool) -> Void,
        contextMenuProvider: @escaping () -> NSMenu
    ) {
        self.viewModel = viewModel
        self.currentSettings = initialSettings
        self.saveSettings = saveSettings
        self.refreshAction = refreshAction
        self.setServiceOrderAction = setServiceOrderAction
        self.setClaudeConnection = setClaudeConnection
        self.contextMenuProvider = contextMenuProvider

        let initEdge = initialSettings.snapToEdge ? initialSettings.dockedEdge : .none
        self.currentEdge = initEdge
        self.surfaceEdge = initEdge
        self.previewEdge = initEdge
        self.allowWallClip = initEdge != .none
        self.adhesion = initEdge == .none ? 0.0 : 1.0
        self.adhesionTarget = self.adhesion
        self.wallAnchor = self.allowWallClip ? 1.0 : 0.0
        self.wallAnchorTarget = self.wallAnchor
        self.wallTether = self.allowWallClip ? 1.0 : 0.0
        self.wallTetherTarget = self.wallTether
        self.shadowElevation = initEdge == .none ? 0.65 : 0.0
        self.shadowTarget = self.shadowElevation

        self.rootView = DockInteractionView(frame: NSRect(x: 0, y: 0, width: 100, height: 158))
        self.panel = DockBorderlessPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 158))
        self.panel.contentView = rootView

        glassView.autoresizingMask = [.width, .height]
        glassView.frame = rootView.bounds
        rootView.addSubview(glassView)

        discContainer.wantsLayer = true
        rootView.addSubview(discContainer)

        setupInteractions()
        setupPopovers()

        viewModel.onDiscsChanged = { [weak self] discs in
            self?.rebuildDiscViews(discs)
        }

        rebuildDiscViews(viewModel.discs)
        applyResolvedPlacement(animate: false)

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reanchorPreservingEdge()
            }
        }
    }

    func shutdown() {
        renderTimer?.invalidate()
        renderTimer = nil
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
    }

    func show() {
        panel.orderFrontRegardless()
        applyResolvedPlacement(animate: false)
    }

    func showAndBringToFront() {
        panel.orderFrontRegardless()
        applyResolvedPlacement(animate: false)
        panel.makeKeyAndOrderFront(nil)
    }

    func applyVisibilitySettings(_ updated: AppSettings) {
        currentSettings.visibleServices = updated.visibleServices
        persistPlacement()
    }

    func applyServiceOrderSettings(_ updated: AppSettings) {
        currentSettings.serviceOrder = updated.serviceOrder
        currentSettings.visibleServices = updated.visibleServices
        persistPlacement()
    }

    func applyAntigravityPlan(_ planLabel: String?) {
        currentSettings.antigravityPlanLabel = planLabel
    }

    func applyLaunchAtStartup(_ launchAtStartup: Bool) {
        currentSettings.launchAtStartup = launchAtStartup
    }

    func applyIgnoredUpdateVersion(_ version: String?) {
        currentSettings.ignoredUpdateVersion = version
    }

    func setSnapToEdge(_ snapToEdge: Bool) {
        currentSettings.snapToEdge = snapToEdge
        if snapToEdge {
            beginSnapSettle(persistAfter: true, animate: true)
        } else {
            currentEdge = .none
            allowWallClip = false
            adhesionTarget = 0.0
            pullTarget = 0.0
            wallAnchorTarget = 0.0
            wallTetherTarget = 0.0
            shadowTarget = 0.72
            currentSettings.dockedEdge = .none
            triggerShimmer()
            ensureRenderLoop()
            persistPlacement()
        }
    }

    func openOrderPopup() {
        closeDetailPopover()
        positionAndShowPopover(orderPanel, anchorView: nil)
    }

    func closeAllPopovers() {
        closeDetailPopover()
        closeOrderPopover()
    }

    func persistPlacement() {
        guard winX.isFinite, winY.isFinite else { return }
        currentSettings.windowLeft = (winX * 10).rounded() / 10
        currentSettings.windowTop = (winY * 10).rounded() / 10
        currentSettings.windowWidth = (winW * 10).rounded() / 10
        currentSettings.dockedEdge = currentEdge
        currentSettings.visibleServices = viewModel.visibleServices
        currentSettings.serviceOrder = viewModel.serviceOrder
        currentSettings.antigravityPlanLabel = viewModel.antigravityPlanOverride
        saveSettings(currentSettings)
    }

    // MARK: - Setup

    private func setupInteractions() {
        panel.onKeyAction = { [weak self] event in
            guard let self else { return false }
            if event.keyCode == 53 { // Esc
                if self.detailPanel.isVisible || self.orderPanel.isVisible {
                    self.closeAllPopovers()
                    return true
                }
            }
            // F5 (96) or Cmd+R (15)
            let isCmdR = event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "r"
            if event.keyCode == 96 || isCmdR {
                self.refreshAction()
                return true
            }
            return false
        }

        rootView.onMouseEntered = { [weak self] pt in
            guard let self else { return }
            self.isHovered = true
            self.updateSpecular(from: pt)
            self.ensureRenderLoop()
        }

        rootView.onMouseMoved = { [weak self] pt in
            guard let self else { return }
            self.isHovered = true
            self.updateSpecular(from: pt)
            self.ensureRenderLoop()
        }

        rootView.onMouseExited = { [weak self] in
            guard let self else { return }
            self.isHovered = false
            if self.motionMode == .idle {
                self.ensureRenderLoop()
            }
        }

        rootView.onMouseDown = { [weak self] event in
            self?.handleMouseDown(event)
        }

        rootView.onMouseDragged = { [weak self] event in
            self?.handleMouseDragged(event)
        }

        rootView.onMouseUp = { [weak self] event in
            self?.handleMouseUp(event)
        }

        rootView.onRightMouseDown = { [weak self] event in
            guard let self else { return }
            self.closeAllPopovers()
            let menu = self.contextMenuProvider()
            NSMenu.popUpContextMenu(menu, with: event, for: self.rootView)
        }
    }

    private func setupPopovers() {
        let detailView = DetailCardView(
            viewModel: viewModel,
            onConnectClaude: { [weak self] in self?.setClaudeConnection(true) },
            onOpenClaudeUsage: {
                if let url = URL(string: ClaudeStatusLineBridge.officialUsageUrl) {
                    NSWorkspace.shared.open(url)
                }
            },
            onCopyAgyCommand: {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(AntigravityProvider.macOsInstallCommand, forType: .string)
            },
            onOpenAgyDocs: {
                if let url = URL(string: AntigravityProvider.officialInstallDocsUrl) {
                    NSWorkspace.shared.open(url)
                }
            }
        )
        let dHost = NSHostingView(rootView: detailView)
        detailHosting = dHost
        detailPanel.contentView = dHost
        detailPanel.onEscapeKey = { [weak self] in self?.closeDetailPopover() }

        let orderView = OrderCardView(
            viewModel: viewModel,
            onReorder: { [weak self] nextOrder in
                self?.setServiceOrderAction(nextOrder)
            },
            onClose: { [weak self] in
                self?.closeOrderPopover()
            }
        )
        let oHost = NSHostingView(rootView: orderView)
        orderHosting = oHost
        orderPanel.contentView = oHost
        orderPanel.onEscapeKey = { [weak self] in self?.closeOrderPopover() }
    }

    // MARK: - Discs Layout

    private func rebuildDiscViews(_ discs: [RingDiscViewModel]) {
        for v in discViews { v.removeFromSuperview() }
        for s in separatorViews { s.removeFromSuperview() }
        discViews.removeAll()
        separatorViews.removeAll()

        for disc in discs {
            if disc.showsSeparator {
                let sep = NSView()
                sep.wantsLayer = true
                sep.layer?.backgroundColor = MonoPalette.cgColor(0x24FFFFFF)
                discContainer.addSubview(sep)
                separatorViews.append(sep)
            }

            let ringView = ConcentricQuotaRingView(disc: disc)
            ringView.onClick = { [weak self] clickedDisc, anchor in
                self?.handleDiscClicked(clickedDisc, anchorView: anchor)
            }
            discContainer.addSubview(ringView)
            discViews.append(ringView)
        }

        layoutDiscsAndResizeWindow()
    }

    private func computeWindowSize(horizontal: Bool) -> CGSize {
        let margin2 = WindowPlacementHelper.shadowMargin * 2.0
        var span = 0.0
        for disc in viewModel.discs {
            if disc.showsSeparator { span += Self.dividerSpan }
            span += disc.itemGap
            span += Self.discSize
        }
        let majorBody = span > 0 ? Self.majorPaddingTotal + span : 64.0
        let minorBody = WindowPlacementHelper.dockCardWidth
        return horizontal
            ? CGSize(width: majorBody + margin2, height: minorBody + margin2)
            : CGSize(width: minorBody + margin2, height: majorBody + margin2)
    }

    private func layoutDiscsAndResizeWindow() {
        let nextSize = computeWindowSize(horizontal: isHorizontal)
        let sizeChanged = abs(Double(nextSize.width) - winW) > 0.1 || abs(Double(nextSize.height) - winH) > 0.1
        winW = Double(nextSize.width)
        winH = Double(nextSize.height)

        let margin = WindowPlacementHelper.shadowMargin
        let padX = isHorizontal ? 9.0 : 7.0
        let padY = isHorizontal ? 7.0 : 9.0
        discContainer.frame = NSRect(
            x: margin + padX,
            y: margin + padY,
            width: winW - (margin + padX) * 2.0,
            height: winH - (margin + padY) * 2.0
        )

        var cursor = 0.0
        var sepIdx = 0
        for (idx, disc) in viewModel.discs.enumerated() where idx < discViews.count {
            if disc.showsSeparator && sepIdx < separatorViews.count {
                let sep = separatorViews[sepIdx]
                sepIdx += 1
                if isHorizontal {
                    sep.frame = NSRect(x: cursor + 6.0, y: (Double(discContainer.bounds.height) - 18.0) * 0.5, width: 1.0, height: 18.0)
                } else {
                    sep.frame = NSRect(x: (Double(discContainer.bounds.width) - 18.0) * 0.5, y: cursor + 6.0, width: 18.0, height: 1.0)
                }
                cursor += Self.dividerSpan
            }

            cursor += disc.itemGap
            let rv = discViews[idx]
            if isHorizontal {
                rv.frame = NSRect(x: cursor, y: (Double(discContainer.bounds.height) - Self.discSize) * 0.5, width: Self.discSize, height: Self.discSize)
            } else {
                rv.frame = NSRect(x: (Double(discContainer.bounds.width) - Self.discSize) * 0.5, y: cursor, width: Self.discSize, height: Self.discSize)
            }
            cursor += Self.discSize
        }

        if sizeChanged && motionMode == .idle {
            reanchorPreservingEdge()
        } else {
            applyPanelFrame(x: winX, y: winY, w: winW, h: winH)
            pushSurfaceVisuals()
        }
    }

    // MARK: - Click & Popover Positioning

    private func handleDiscClicked(_ disc: RingDiscViewModel, anchorView: NSView) {
        closeOrderPopover()
        if detailPanel.isVisible && viewModel.activeDiscKey == disc.key {
            closeDetailPopover()
            return
        }
        viewModel.selectDetail(disc)
        positionAndShowPopover(detailPanel, anchorView: anchorView)
    }

    private func positionAndShowPopover(_ popover: FloatingGlassPopoverPanel, anchorView: NSView?) {
        let hosting: NSView? = (popover === detailPanel) ? detailHosting : orderHosting
        hosting?.layoutSubtreeIfNeeded()
        let contentSize = hosting?.fittingSize ?? NSSize(width: 260, height: 180)
        let popW = max(180.0, Double(contentSize.width))
        let popH = max(100.0, Double(contentSize.height))

        let (areas, primary) = getWorkAreasTopLeft()
        let centerX = winX + winW * 0.5
        let centerY = winY + winH * 0.5
        let host = WindowPlacementHelper.findBestWorkArea(left: winX, top: winY, width: winW, height: winH, workAreas: areas, primary: primary)

        let bodyLeft = winX + WindowPlacementHelper.shadowMargin
        let bodyRight = winX + winW - WindowPlacementHelper.shadowMargin
        let bodyTop = winY + WindowPlacementHelper.shadowMargin
        let bodyBottom = winY + winH - WindowPlacementHelper.shadowMargin

        let anchorCenterX: Double
        let anchorCenterY: Double
        if let anchorView {
            let rectInWin = anchorView.convert(anchorView.bounds, to: rootView)
            anchorCenterX = winX + Double(rectInWin.midX)
            anchorCenterY = winY + Double(rectInWin.midY)
        } else {
            anchorCenterX = centerX
            anchorCenterY = centerY
        }

        let gap = -4.0
        var popX: Double
        var popY: Double

        let side: DockEdge
        if currentEdge != .none {
            side = currentEdge
        } else if isHorizontal {
            side = centerY < host.top + host.height * 0.5 ? .top : .bottom
        } else {
            side = centerX < host.left + host.width * 0.5 ? .left : .right
        }

        switch side {
        case .right, .none:
            popX = bodyLeft - popW - gap
            popY = anchorCenterY - popH * 0.5
        case .left:
            popX = bodyRight + gap
            popY = anchorCenterY - popH * 0.5
        case .top:
            popX = anchorCenterX - popW * 0.5
            popY = bodyBottom + gap
        case .bottom:
            popX = anchorCenterX - popW * 0.5
            popY = bodyTop - popH - gap
        }

        popX = QuotaMath.clamp(popX, min: host.left + 4, max: max(host.left + 4, host.right - popW - 4))
        popY = QuotaMath.clamp(popY, min: host.top + 4, max: max(host.top + 4, host.bottom - popH - 4))

        let cocoaRect = topLeftToCocoaRect(left: popX, top: popY, width: popW, height: popH)
        popover.setFrame(cocoaRect, display: true)
        popover.orderFrontRegardless()
        popover.makeKey()
        installOutsideClickMonitors()
    }

    private func closeDetailPopover() {
        detailPanel.orderOut(nil)
        viewModel.selectDetail(nil)
        removeOutsideClickMonitorsIfNoneOpen()
    }

    private func closeOrderPopover() {
        orderPanel.orderOut(nil)
        removeOutsideClickMonitorsIfNoneOpen()
    }

    private func installOutsideClickMonitors() {
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in
                    self?.closeAllPopovers()
                }
            }
        }
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return event }
                    let win = event.window
                    if win !== self.detailPanel && win !== self.orderPanel && win !== self.panel {
                        self.closeAllPopovers()
                    }
                    return event
                }
            }
        }
    }

    private func removeOutsideClickMonitorsIfNoneOpen() {
        guard !detailPanel.isVisible && !orderPanel.isVisible else { return }
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
    }

    // MARK: - Drag & Liquid Physics

    private func handleMouseDown(_ event: NSEvent) {
        let localPt = rootView.convert(event.locationInWindow, from: nil)
        let bodyRect = CGRect(
            x: WindowPlacementHelper.shadowMargin,
            y: WindowPlacementHelper.shadowMargin,
            width: winW - WindowPlacementHelper.shadowMargin * 2,
            height: winH - WindowPlacementHelper.shadowMargin * 2
        )
        guard bodyRect.contains(localPt) else { return }

        dragPending = true
        didDrag = false
        pressCursorTopLeft = currentCursorTopLeft()
        pressedDiscView = discViewAt(localPt)
        pressedDiscView?.setPressed(true)
        updateSpecular(from: localPt)
        ensureRenderLoop()
    }

    private func handleMouseDragged(_ event: NSEvent) {
        let cursor = currentCursorTopLeft()
        if motionMode == .peeling || motionMode == .freeDrag {
            updateDragTargets(cursor)
            return
        }

        guard dragPending else { return }
        let dx = Double(cursor.x - pressCursorTopLeft.x)
        let dy = Double(cursor.y - pressCursorTopLeft.y)
        if dx * dx + dy * dy < Self.dragThreshold * Self.dragThreshold {
            return
        }

        pressedDiscView?.setPressed(false)
        pressedDiscView = nil
        beginInteractiveDrag(cursor)
    }

    private func handleMouseUp(_ event: NSEvent) {
        let clickedDisc = (dragPending && !didDrag) ? pressedDiscView : nil
        pressedDiscView?.setPressed(false)
        pressedDiscView = nil
        dragPending = false

        if motionMode == .peeling || motionMode == .freeDrag {
            updateDragTargets(currentCursorTopLeft())
            endInteractiveDrag()
        } else if let clickedDisc {
            clickedDisc.triggerClick()
        }
    }

    private func discViewAt(_ pointInRoot: CGPoint) -> ConcentricQuotaRingView? {
        let ptInContainer = discContainer.convert(pointInRoot, from: rootView)
        return discViews.first { $0.frame.contains(ptInContainer) }
    }

    private func beginInteractiveDrag(_ cursor: CGPoint) {
        dragPending = false
        didDrag = true
        closeAllPopovers()
        smoothVelX = 0
        smoothVelY = 0

        let (areas, primary) = getWorkAreasTopLeft()
        if currentEdge != .none && currentSettings.snapToEdge {
            motionMode = .peeling
            anchorEdge = currentEdge
            surfaceEdge = currentEdge
            previewEdge = currentEdge
            allowWallClip = true
            wallAnchor = 1.0
            wallAnchorTarget = 1.0
            wallTether = 1.0
            wallTetherTarget = 1.0
            clearBridgeState(immediate: true)
            anchorLeft = winX
            anchorTop = winY
            anchorWorkArea = WindowPlacementHelper.findBestWorkArea(left: winX, top: winY, width: winW, height: winH, workAreas: areas, primary: primary)
        } else {
            motionMode = .freeDrag
            previewEdge = .none
            allowWallClip = false
            adhesion = 0.0; adhesionTarget = 0.0
            wallAnchor = 0.0; wallAnchorTarget = 0.0
            wallTether = 0.0; wallTetherTarget = 0.0
            pullTarget = 0.0
            collapseTarget = 1.0
            shadowTarget = 1.0
            triggerShimmer()
        }

        updateDragTargets(cursor)
        ensureRenderLoop()
    }

    private func updateDragTargets(_ cursor: CGPoint) {
        let inset = WindowPlacementHelper.edgeGap - WindowPlacementHelper.shadowMargin

        if motionMode == .peeling {
            let dx = Double(cursor.x - pressCursorTopLeft.x)
            let dy = Double(cursor.y - pressCursorTopLeft.y)
            let outward: Double
            switch anchorEdge {
            case .right: outward = -dx
            case .left: outward = dx
            case .top: outward = dy
            case .bottom: outward = -dy
            case .none: outward = hypot(dx, dy)
            }

            if outward >= Self.detachDistance {
                motionMode = .freeDrag
                currentEdge = .none
                previewEdge = .none
                allowWallClip = false
                adhesionTarget = 0.0
                pullTarget = 0.0
                collapseTarget = 1.0
                wallAnchorTarget = 0.0
                wallTetherTarget = 0.0
                shadowTarget = 1.0
                triggerShimmer()
                updateDragTargets(cursor)
                return
            }

            let ratio = QuotaMath.clamp(max(0.0, outward) / Self.detachDistance, min: 0.0, max: 1.0)
            let eased = 1.0 - pow(1.0 - ratio, 1.85)
            let stretch = eased * Self.maxPullStretch
            pullTarget = stretch
            adhesionTarget = 1.0 - 0.16 * ratio
            collapseTarget = 0.15 * ratio
            shadowTarget = ratio * 0.35

            if WindowPlacementHelper.isHorizontalEdge(anchorEdge) {
                let minX = anchorWorkArea.left + inset
                let maxX = max(minX, anchorWorkArea.right - winW - inset)
                targetX = QuotaMath.clamp(anchorLeft + dx, min: minX, max: maxX)
                targetY = anchorEdge == .top ? anchorTop + stretch : anchorTop - stretch
            } else {
                let minY = anchorWorkArea.top + inset
                let maxY = max(minY, anchorWorkArea.bottom - winH - inset)
                targetX = anchorEdge == .left ? anchorLeft + stretch : anchorLeft - stretch
                targetY = QuotaMath.clamp(anchorTop + dy, min: minY, max: maxY)
            }
            return
        }

        let (areas, primary) = getWorkAreasTopLeft()
        let host = WindowPlacementHelper.findBestWorkArea(left: Double(cursor.x), top: Double(cursor.y), width: 1, height: 1, workAreas: areas, primary: primary)
        let orbHalf = LiquidGlassView.orbDiameter * 0.5
        let centerX = QuotaMath.clamp(Double(cursor.x), min: host.left + orbHalf, max: max(host.left + orbHalf, host.right - orbHalf))
        let centerY = QuotaMath.clamp(Double(cursor.y), min: host.top + orbHalf, max: max(host.top + orbHalf, host.bottom - orbHalf))

        let (preview, distance) = WindowPlacementHelper.detectPreviewEdge(
            centerX: centerX,
            centerY: centerY,
            bodyThickness: LiquidGlassView.orbDiameter,
            currentPreview: previewEdge,
            workAreas: areas,
            primaryWorkArea: primary
        )

        previewEdge = preview
        let wantHorizontal = WindowPlacementHelper.isHorizontalEdge(preview)
        if wantHorizontal != isHorizontal && collapse >= 0.55 && wallAnchor < 0.15 {
            isHorizontal = wantHorizontal
            viewModel.isHorizontal = wantHorizontal
            let prevCX = winX + winW * 0.5
            let prevCY = winY + winH * 0.5
            let nextSize = computeWindowSize(horizontal: wantHorizontal)
            winW = Double(nextSize.width)
            winH = Double(nextSize.height)
            winX = prevCX - winW * 0.5
            winY = prevCY - winH * 0.5
            layoutDiscsAndResizeWindow()
        }

        targetX = centerX - winW * 0.5
        targetY = centerY - winH * 0.5
        pullTarget = 0.0
        collapseTarget = 1.0
        shadowTarget = 1.0
        adhesionTarget = 0.0
        allowWallClip = false
        wallGap = distance

        if currentSettings.snapToEdge && preview != .none {
            if bridgeConnected && bridgeEdge == preview {
                if distance > Self.bridgeDetachGap {
                    bridgeConnected = false
                    bridgeTarget = 0.0
                    triggerShimmer()
                }
            } else if collapse >= 0.80 && adhesion <= 0.10 && distance <= Self.bridgeAttachGap {
                bridgeEdge = preview
                bridgeConnected = true
                bridgeTarget = 1.0
                triggerShimmer()
            }

            if bridgeConnected && bridgeEdge == preview {
                bridgeBulgeTarget = 1.0
                let closeness = 1.0 - QuotaMath.clamp(distance / Self.bridgeDetachGap, min: 0.0, max: 1.0)
                let pullIn = min(distance, 3.8 * (0.35 + 0.65 * closeness))
                switch preview {
                case .left: targetX -= pullIn
                case .right: targetX += pullIn
                case .top: targetY -= pullIn
                case .bottom: targetY += pullIn
                case .none: break
                }
                shadowTarget = 1.0 - 0.35 * closeness
            } else if distance <= Self.bulgeStartGap {
                if bridgeAmount < 0.04 { bridgeEdge = preview }
                bridgeTarget = 0.0
                let approach = 1.0 - QuotaMath.clamp((distance - Self.bridgeAttachGap) / (Self.bulgeStartGap - Self.bridgeAttachGap), min: 0.0, max: 1.0)
                bridgeBulgeTarget = approach
            } else {
                clearBridgeState(immediate: false)
            }
        } else {
            clearBridgeState(immediate: false)
        }
    }

    private func endInteractiveDrag() {
        dragPending = false
        if motionMode == .peeling {
            motionMode = .settling
            currentEdge = anchorEdge
            surfaceEdge = anchorEdge
            let inset = WindowPlacementHelper.edgeGap - WindowPlacementHelper.shadowMargin
            if WindowPlacementHelper.isHorizontalEdge(anchorEdge) {
                targetX = QuotaMath.clamp(targetX, min: anchorWorkArea.left + inset, max: max(anchorWorkArea.left + inset, anchorWorkArea.right - winW - inset))
                targetY = anchorTop
            } else {
                targetX = anchorLeft
                targetY = QuotaMath.clamp(targetY, min: anchorWorkArea.top + inset, max: max(anchorWorkArea.top + inset, anchorWorkArea.bottom - winH - inset))
            }
            adhesionTarget = 1.0
            wallAnchorTarget = 1.0
            wallTetherTarget = 1.0
            pullTarget = 0.0
            collapseTarget = 0.0
            shadowTarget = 0.0
            persistTargetPlacement(left: targetX, top: targetY, width: winW, edge: anchorEdge)
            ensureRenderLoop()
        } else {
            beginSnapSettle(persistAfter: true, animate: true)
        }
    }

    private func beginSnapSettle(persistAfter: Bool, animate: Bool) {
        let (areas, primary) = getWorkAreasTopLeft()
        let vertSize = computeWindowSize(horizontal: false)
        let horizSize = computeWindowSize(horizontal: true)
        let centerX = winX + winW * 0.5
        let centerY = winY + winH * 0.5

        let snapped = WindowPlacementHelper.snapAfterDragOriented(
            centerX: centerX,
            centerY: centerY,
            verticalWindowWidth: Double(vertSize.width),
            verticalWindowHeight: Double(vertSize.height),
            horizontalWindowWidth: Double(horizSize.width),
            horizontalWindowHeight: Double(horizSize.height),
            snapToEdge: currentSettings.snapToEdge,
            currentlyHorizontal: isHorizontal,
            workAreas: areas,
            primaryWorkArea: primary
        )

        if snapped.isHorizontal != isHorizontal {
            isHorizontal = snapped.isHorizontal
            viewModel.isHorizontal = snapped.isHorizontal
            let nextSize = computeWindowSize(horizontal: snapped.isHorizontal)
            winW = Double(nextSize.width)
            winH = Double(nextSize.height)
            winX = centerX - winW * 0.5
            winY = centerY - winH * 0.5
            layoutDiscsAndResizeWindow()
        }

        currentEdge = snapped.edge
        if snapped.edge != .none {
            surfaceEdge = snapped.edge
        }
        previewEdge = snapped.edge
        targetX = snapped.left
        targetY = snapped.top
        pullTarget = 0.0
        collapseTarget = 0.0
        adhesionTarget = snapped.edge == .none ? 0.0 : 1.0
        allowWallClip = snapped.edge != .none
        wallAnchorTarget = snapped.edge == .none ? 0.0 : 1.0
        wallTetherTarget = snapped.edge == .none ? 0.0 : 1.0
        shadowTarget = snapped.edge == .none ? 0.70 : 0.0
        clearBridgeState(immediate: true)
        triggerShimmer()

        if !animate {
            motionMode = .idle
            winX = snapped.left
            winY = snapped.top
            adhesion = adhesionTarget
            wallAnchor = wallAnchorTarget
            wallTether = wallTetherTarget
            pullStretch = 0
            collapse = 0
            shadowElevation = shadowTarget
            applyPanelFrame(x: winX, y: winY, w: winW, h: winH)
            pushSurfaceVisuals()
        } else {
            motionMode = .settling
            ensureRenderLoop()
        }

        if persistAfter {
            persistTargetPlacement(left: snapped.left, top: snapped.top, width: winW, edge: snapped.edge)
        }
    }

    private func persistTargetPlacement(left: Double, top: Double, width: Double, edge: DockEdge) {
        currentSettings.windowLeft = (left * 10).rounded() / 10
        currentSettings.windowTop = (top * 10).rounded() / 10
        currentSettings.windowWidth = (width * 10).rounded() / 10
        currentSettings.dockedEdge = edge
        currentSettings.visibleServices = viewModel.visibleServices
        currentSettings.serviceOrder = viewModel.serviceOrder
        currentSettings.antigravityPlanLabel = viewModel.antigravityPlanOverride
        saveSettings(currentSettings)
    }

    private func applyResolvedPlacement(animate: Bool) {
        let desiredEdge = currentSettings.snapToEdge ? currentSettings.dockedEdge : .none
        isHorizontal = WindowPlacementHelper.isHorizontalEdge(desiredEdge)
        viewModel.isHorizontal = isHorizontal
        let size = computeWindowSize(horizontal: isHorizontal)
        winW = Double(size.width)
        winH = Double(size.height)

        let (areas, primary) = getWorkAreasTopLeft()
        var resolved = WindowPlacementHelper.resolvePlacement(
            savedLeft: currentSettings.windowLeft,
            savedTop: currentSettings.windowTop,
            windowWidth: winW,
            windowHeight: winH,
            snapToEdge: currentSettings.snapToEdge,
            preferredEdge: currentSettings.dockedEdge,
            workAreas: areas,
            primaryWorkArea: primary
        )

        let edgeHorizontal = WindowPlacementHelper.isHorizontalEdge(resolved.edge)
        if edgeHorizontal != isHorizontal {
            isHorizontal = edgeHorizontal
            viewModel.isHorizontal = edgeHorizontal
            let nextSize = computeWindowSize(horizontal: edgeHorizontal)
            winW = Double(nextSize.width)
            winH = Double(nextSize.height)
            resolved = WindowPlacementHelper.resolvePlacement(
                savedLeft: currentSettings.windowLeft,
                savedTop: currentSettings.windowTop,
                windowWidth: winW,
                windowHeight: winH,
                snapToEdge: currentSettings.snapToEdge,
                preferredEdge: resolved.edge,
                workAreas: areas,
                primaryWorkArea: primary
            )
        }

        currentEdge = resolved.edge
        surfaceEdge = resolved.edge
        previewEdge = resolved.edge
        allowWallClip = resolved.edge != .none
        clearBridgeState(immediate: true)
        winX = resolved.left; targetX = resolved.left
        winY = resolved.top; targetY = resolved.top
        adhesion = resolved.edge == .none ? 0.0 : 1.0; adhesionTarget = adhesion
        wallAnchor = allowWallClip ? 1.0 : 0.0; wallAnchorTarget = wallAnchor
        wallTether = allowWallClip ? 1.0 : 0.0; wallTetherTarget = wallTether
        pullStretch = 0; pullTarget = 0
        collapse = 0; collapseTarget = 0
        shadowElevation = resolved.edge == .none ? 0.70 : 0.0; shadowTarget = shadowElevation

        layoutDiscsAndResizeWindow()
        applyPanelFrame(x: winX, y: winY, w: winW, h: winH)
        pushSurfaceVisuals()
    }

    private func reanchorPreservingEdge() {
        let (areas, primary) = getWorkAreasTopLeft()
        let resolved = WindowPlacementHelper.resolvePlacement(
            savedLeft: winX,
            savedTop: winY,
            windowWidth: winW,
            windowHeight: winH,
            snapToEdge: currentSettings.snapToEdge,
            preferredEdge: currentEdge,
            workAreas: areas,
            primaryWorkArea: primary
        )
        winX = resolved.left; targetX = resolved.left
        winY = resolved.top; targetY = resolved.top
        currentEdge = resolved.edge
        applyPanelFrame(x: winX, y: winY, w: winW, h: winH)
        pushSurfaceVisuals()
    }

    private func clearBridgeState(immediate: Bool) {
        bridgeConnected = false
        bridgeTarget = 0.0
        bridgeBulgeTarget = 0.0
        if immediate {
            bridgeEdge = .none
            bridgeAmount = 0.0
            bridgeBulge = 0.0
            bridgeShear = 0.0
            wallGap = 200.0
        }
    }

    private func triggerShimmer() {
        shimmerProgress = 0.0
    }

    private func updateSpecular(from pt: CGPoint) {
        let margin = WindowPlacementHelper.shadowMargin
        let bw = max(1.0, winW - margin * 2.0)
        let bh = max(1.0, winH - margin * 2.0)
        specTarget = CGPoint(
            x: QuotaMath.clamp((Double(pt.x) - margin) / bw, min: 0.0, max: 1.0),
            y: QuotaMath.clamp((Double(pt.y) - margin) / bh, min: 0.0, max: 1.0)
        )
    }

    private func ensureRenderLoop() {
        guard renderTimer == nil else { return }
        lastFrameTime = CFAbsoluteTimeGetCurrent()
        renderTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.stepRenderFrame()
            }
        }
        if let renderTimer {
            RunLoop.main.add(renderTimer, forMode: .common)
        }
    }

    private func stopRenderLoop() {
        renderTimer?.invalidate()
        renderTimer = nil
    }

    private func stepRenderFrame() {
        let now = CFAbsoluteTimeGetCurrent()
        let dt = QuotaMath.clamp(now - lastFrameTime, min: 1.0 / 240.0, max: 1.0 / 30.0)
        lastFrameTime = now

        let prevX = winX
        let prevY = winY

        let posAlpha = 1.0 - exp(-(motionMode == .freeDrag ? 36.0 : 18.0) * dt)
        winX += (targetX - winX) * posAlpha
        winY += (targetY - winY) * posAlpha

        let instVelX = (winX - prevX) / dt
        let instVelY = (winY - prevY) / dt
        smoothVelX += (instVelX - smoothVelX) * (1.0 - exp(-12.0 * dt))
        smoothVelY += (instVelY - smoothVelY) * (1.0 - exp(-12.0 * dt))

        let morphAlpha = 1.0 - exp(-15.0 * dt)
        adhesion += (adhesionTarget - adhesion) * morphAlpha
        wallAnchor += (wallAnchorTarget - wallAnchor) * morphAlpha
        wallTether += (wallTetherTarget - wallTether) * morphAlpha
        pullStretch += (pullTarget - pullStretch) * morphAlpha
        collapse += (collapseTarget - collapse) * morphAlpha
        shadowElevation += (shadowTarget - shadowElevation) * morphAlpha
        bridgeAmount += (bridgeTarget - bridgeAmount) * (1.0 - exp(-18.0 * dt))
        bridgeBulge += (bridgeBulgeTarget - bridgeBulge) * morphAlpha

        let targetShear: Double = bridgeConnected ? QuotaMath.clamp(-smoothVelY * 0.008, min: -6.5, max: 6.5) : 0.0
        bridgeShear += (targetShear - bridgeShear) * (1.0 - exp(-12.0 * dt))

        let specAlpha = 1.0 - exp(-12.0 * dt)
        let targetSpecInt = isHovered ? 1.0 : 0.0
        specIntensity += (targetSpecInt - specIntensity) * specAlpha
        specPos = CGPoint(
            x: specPos.x + (specTarget.x - specPos.x) * CGFloat(specAlpha),
            y: specPos.y + (specTarget.y - specPos.y) * CGFloat(specAlpha)
        )

        if shimmerProgress >= 0.0 {
            shimmerProgress += dt * 1.9
            if shimmerProgress > 1.0 {
                shimmerProgress = -1.0
            }
        }

        if isHovered && motionMode == .idle {
            flowPhase += dt * 1.6
            breath += (1.0 - breath) * (1.0 - exp(-6.0 * dt))
        } else {
            breath += (0.0 - breath) * (1.0 - exp(-6.0 * dt))
        }

        // Fade discs smoothly while collapsed into floating orb
        let discOpacity = Float(QuotaMath.clamp(1.0 - collapse * 1.35, min: 0.0, max: 1.0))
        discContainer.layer?.opacity = discOpacity

        applyPanelFrame(x: winX, y: winY, w: winW, h: winH)
        pushSurfaceVisuals()

        let settledPos = abs(targetX - winX) < 0.25 && abs(targetY - winY) < 0.25
        let settledMorph = abs(adhesionTarget - adhesion) < 0.004
            && abs(collapseTarget - collapse) < 0.004
            && abs(pullTarget - pullStretch) < 0.04
            && abs(bridgeTarget - bridgeAmount) < 0.004
            && abs(targetSpecInt - specIntensity) < 0.008
            && shimmerProgress < 0.0

        if motionMode == .settling && settledPos && settledMorph {
            winX = targetX
            winY = targetY
            adhesion = adhesionTarget
            wallAnchor = wallAnchorTarget
            wallTether = wallTetherTarget
            pullStretch = pullTarget
            collapse = collapseTarget
            shadowElevation = shadowTarget
            bridgeAmount = bridgeTarget
            motionMode = .idle
            discContainer.layer?.opacity = 1.0
            applyPanelFrame(x: winX, y: winY, w: winW, h: winH)
            pushSurfaceVisuals()
        }

        if motionMode == .idle && settledMorph && !isHovered && breath < 0.01 {
            stopRenderLoop()
        }
    }

    private func pushSurfaceVisuals() {
        glassView.updateState(LiquidSurfaceState(
            edge: surfaceEdge,
            allowWallClip: allowWallClip,
            wallAnchor: wallAnchor,
            wallTether: wallTether,
            bridgeEdge: bridgeEdge,
            bridgeAmount: bridgeAmount,
            bridgeBulge: bridgeBulge,
            bridgeShear: bridgeShear,
            wallGap: wallGap,
            adhesion: adhesion,
            pullStretch: pullStretch,
            collapse: collapse,
            flowAngleDeg: 0,
            flowStretch: 1.0,
            flowPhase: flowPhase,
            breathAmount: breath,
            shadowElevation: shadowElevation,
            specularNormalized: specPos,
            specularIntensity: specIntensity,
            shimmerProgress: shimmerProgress
        ))
    }

    // MARK: - macOS Coordinate Helpers

    private func primaryScreenHeight() -> Double {
        Double(NSScreen.screens.first?.frame.height ?? 900)
    }

    private func currentCursorTopLeft() -> CGPoint {
        let loc = NSEvent.mouseLocation
        return CGPoint(x: loc.x, y: CGFloat(primaryScreenHeight()) - loc.y)
    }

    private func topLeftToCocoaRect(left: Double, top: Double, width: Double, height: Double) -> NSRect {
        let primaryH = primaryScreenHeight()
        return NSRect(x: left, y: primaryH - (top + height), width: width, height: height)
    }

    private func applyPanelFrame(x: Double, y: Double, w: Double, h: Double) {
        let rect = topLeftToCocoaRect(left: x, top: y, width: w, height: h)
        if abs(panel.frame.origin.x - rect.origin.x) > 0.05
            || abs(panel.frame.origin.y - rect.origin.y) > 0.05
            || abs(panel.frame.size.width - rect.size.width) > 0.05
            || abs(panel.frame.size.height - rect.size.height) > 0.05
        {
            panel.setFrame(rect, display: true)
            glassView.frame = rootView.bounds
        }
    }

    private func getWorkAreasTopLeft() -> (areas: [RectBounds], primary: RectBounds) {
        let primaryH = primaryScreenHeight()
        var areas: [RectBounds] = []
        var primary = RectBounds(left: 0, top: 25, width: 1440, height: 875)

        for (idx, screen) in NSScreen.screens.enumerated() {
            let vf = screen.visibleFrame
            let rect = RectBounds(
                left: Double(vf.origin.x),
                top: primaryH - Double(vf.origin.y + vf.size.height),
                width: Double(vf.size.width),
                height: Double(vf.size.height)
            )
            areas.append(rect)
            if idx == 0 {
                primary = rect
            }
        }
        return (areas, primary)
    }
}

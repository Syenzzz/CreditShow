import AppKit
import CreditShowCore
import QuartzCore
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

/// Dedicated visual surface + vector shadow child window that is permanently click-through.
private final class DockSurfacePassthroughPanel: NSPanel {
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
        ignoresMouseEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
}

private final class DockInteractionView: NSView {
    var bodyPath: CGPath? {
        didSet {
            if bodyPath != oldValue { needsDisplay = true }
        }
    }
    var isDragActive: (() -> Bool)?
    var onMouseEntered: ((CGPoint) -> Void)?
    var onMouseMoved: ((CGPoint) -> Void)?
    var onMouseExited: (() -> Void)?
    var onMouseDown: ((NSEvent) -> Void)?
    var onMouseDragged: ((NSEvent) -> Void)?
    var onMouseUp: ((NSEvent) -> Void)?
    var onRightMouseDown: ((NSEvent) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var insideBodyHover = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func draw(_ dirtyRect: NSRect) {
        // WindowServer passes fully transparent pixels through before AppKit hit testing.
        // Cover the gaps in the rings, leaving the shadow and rounded corners transparent.
        guard let bodyPath, let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(gray: 0, alpha: 1.0 / 255.0)
        context.addPath(bodyPath)
        context.fillPath()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in superview coordinates. Convert to self before shape testing.
        let local = convert(point, from: superview)
        if isDragActive?() == true {
            return self
        }
        guard bounds.contains(local), bodyPath?.contains(local) == true else {
            return nil
        }
        // AppKit asks the hit view about the first click when another app or a popover
        // has focus. Keep clicks and drags here, where we already resolve the pressed ring.
        return self
    }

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
        let pt = convert(event.locationInWindow, from: nil)
        updateHoverState(at: pt)
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        updateHoverState(at: pt)
    }

    override func mouseExited(with event: NSEvent) {
        if insideBodyHover {
            insideBodyHover = false
            onMouseExited?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard isDragActive?() == true || bodyPath?.contains(pt) == true else { return }
        onMouseDown?(event)
    }

    override func mouseDragged(with event: NSEvent) {
        onMouseDragged?(event)
    }

    override func mouseUp(with event: NSEvent) {
        onMouseUp?(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bodyPath?.contains(pt) == true else { return }
        onRightMouseDown?(event)
    }

    private func updateHoverState(at pt: CGPoint) {
        let inside = bodyPath?.contains(pt) == true
        if inside {
            if !insideBodyHover {
                insideBodyHover = true
                onMouseEntered?(pt)
            } else {
                onMouseMoved?(pt)
            }
        } else if insideBodyHover {
            insideBodyHover = false
            onMouseExited?()
        }
    }
}

@MainActor
final class FloatingDockController: NSObject {
    private enum MotionMode {
        case idle
        case peeling
        case freeDrag
        case settling
    }

    private enum ActivePopoverKind {
        case none
        case detail
        case order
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
    // Popover cards use 24pt shadow padding so shadows never clip; offset gap compensates cleanly.
    private static let popoverCardGap: Double = -16.0

    private let viewModel: MainViewModel
    private let panel: DockBorderlessPanel
    private let surfacePanel: DockSurfacePassthroughPanel
    private let rootView: DockInteractionView
    private let glassView = LiquidGlassView()
    private let discContainer = FlippedContainerView()
    private var discViews: [ConcentricQuotaRingView] = []
    private var separatorViews: [NSView] = []
    private var bodyOffsetInSurface = CGPoint(x: WindowPlacementHelper.shadowMargin, y: WindowPlacementHelper.shadowMargin)

    private let detailPanel = FloatingGlassPopoverPanel()
    private let orderPanel = FloatingGlassPopoverPanel()
    private let orderDragSession = OrderDragSession()
    private var detailHosting: NSHostingView<DetailCardView>?
    private var orderHosting: NSHostingView<OrderCardView>?
    private var activePopoverKind: ActivePopoverKind = .none
    private var popoverToken: UInt64 = 0
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var notificationObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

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
    private var reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    private var motionMode: MotionMode = .idle
    private var dragPending = false
    private var didDrag = false
    private weak var pressedDiscView: ConcentricQuotaRingView?
    private var pressCursorTopLeft = CGPoint.zero
    private var lastCursorTopLeft = CGPoint.zero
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

    private var frameClock = DockAnimationClock()
    private var displayLinkRef: AnyObject?
    private var fallbackTimer: Timer?
    private var isSteppingFrame = false

    var isWindowReady: Bool {
        panel.isVisible && surfacePanel.isVisible
    }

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

        let initBodyW = WindowPlacementHelper.dockCardWidth
        let initBodyH = 118.0
        self.rootView = DockInteractionView(frame: NSRect(x: 0, y: 0, width: initBodyW, height: initBodyH))
        self.panel = DockBorderlessPanel(contentRect: NSRect(x: 0, y: 0, width: initBodyW, height: initBodyH))
        self.panel.contentView = rootView

        self.surfacePanel = DockSurfacePassthroughPanel(contentRect: NSRect(x: 0, y: 0, width: WindowPlacementHelper.dockWindowWidth, height: 158))
        self.glassView.frame = NSRect(x: 0, y: 0, width: WindowPlacementHelper.dockWindowWidth, height: 158)
        self.glassView.autoresizingMask = [.width, .height]
        self.surfacePanel.contentView = glassView

        super.init()

        discContainer.wantsLayer = true
        rootView.addSubview(discContainer)

        setupInteractions()
        setupPopovers()
        setupSystemObservers()

        viewModel.onDiscsChanged = { [weak self] discs in
            self?.rebuildDiscViews(discs)
        }

        rebuildDiscViews(viewModel.discs)
        applyResolvedPlacement(animate: false)
    }

    func shutdown() {
        stopRenderLoop()
        closeAllPopovers()
        for token in notificationObservers {
            NotificationCenter.default.removeObserver(token)
        }
        notificationObservers.removeAll()
        for token in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
        panel.removeChildWindow(surfacePanel)
        surfacePanel.orderOut(nil)
        panel.orderOut(nil)
    }

    func show() {
        applyResolvedPlacement(animate: false)
        attachSurfaceChildIfNeeded()
        surfacePanel.orderFrontRegardless()
        panel.orderFrontRegardless()
    }

    func showAndBringToFront() {
        applyResolvedPlacement(animate: false)
        attachSurfaceChildIfNeeded()
        surfacePanel.orderFrontRegardless()
        panel.orderFrontRegardless()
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
            beginSnapSettle(persistAfter: true, animate: !reduceMotion)
        } else {
            currentEdge = .none
            allowWallClip = false
            adhesionTarget = 0.0
            pullTarget = 0.0
            wallAnchorTarget = 0.0
            wallTetherTarget = 0.0
            shadowTarget = 0.72
            currentSettings.dockedEdge = .none
            if reduceMotion {
                adhesion = 0.0
                pullStretch = 0.0
                wallAnchor = 0.0
                wallTether = 0.0
                shadowElevation = 0.72
                applyPanelFrame(x: winX, y: winY, w: winW, h: winH)
                pushSurfaceVisuals()
            } else {
                triggerShimmer()
                ensureRenderLoop()
            }
            persistPlacement()
        }
    }

    func openOrderPopup() {
        orderDragSession.resetForNewPresentation()
        openPopover(.order, anchorView: nil)
    }

    func closeAllPopovers() {
        orderDragSession.cancel()
        popoverToken &+= 1
        activePopoverKind = .none
        if detailPanel.isVisible {
            detailPanel.orderOut(nil)
        }
        viewModel.selectDetail(nil)
        if orderPanel.isVisible {
            orderPanel.orderOut(nil)
        }
        removeOutsideClickMonitorsIfNoneOpen()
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

    private func attachSurfaceChildIfNeeded() {
        if surfacePanel.parent !== panel {
            panel.addChildWindow(surfacePanel, ordered: .below)
        }
    }

    private func setupSystemObservers() {
        let nc = NotificationCenter.default
        notificationObservers.append(
            nc.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleScreenOrWakeChange()
                }
            }
        )

        notificationObservers.append(
            nc.addObserver(
                forName: NSMenu.didBeginTrackingNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.closeAllPopovers()
                }
            }
        )

        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            ws.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.closeAllPopovers()
                }
            }
        )

        workspaceObservers.append(
            ws.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleScreenOrWakeChange()
                }
            }
        )

        workspaceObservers.append(
            ws.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleReduceMotionChanged()
                }
            }
        )
    }

    private func handleReduceMotionChanged() {
        let next = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard next != reduceMotion else { return }
        reduceMotion = next
        if next {
            pullStretch = 0.0
            pullTarget = 0.0
            shimmerProgress = -1.0
            breath = 0.0
            specIntensity = 0.0
            if motionMode == .settling {
                winX = targetX
                winY = targetY
                adhesion = adhesionTarget
                wallAnchor = wallAnchorTarget
                wallTether = wallTetherTarget
                collapse = collapseTarget
                shadowElevation = shadowTarget
                bridgeAmount = bridgeTarget
                motionMode = .idle
                discContainer.layer?.opacity = 1.0
            }
            applyPanelFrame(x: winX, y: winY, w: winW, h: winH)
            pushSurfaceVisuals()
            if motionMode == .idle {
                stopRenderLoop()
            }
        }
    }

    private func handleScreenOrWakeChange() {
        if motionMode == .peeling || motionMode == .freeDrag {
            dragPending = false
            pressedDiscView?.setPressed(false)
            pressedDiscView = nil
            clearBridgeState(immediate: true)
            beginSnapSettle(persistAfter: true, animate: false)
        } else {
            reanchorPreservingEdge()
        }
        if activePopoverKind != .none {
            closeAllPopovers()
        }
    }

    private func setupInteractions() {
        panel.onKeyAction = { [weak self] event in
            guard let self else { return false }
            if event.keyCode == 53 { // Esc — consume only when a popover or drag is active
                if self.activePopoverKind != .none || self.detailPanel.isVisible || self.orderPanel.isVisible {
                    self.closeAllPopovers()
                    return true
                }
                return false
            }
            // F5 (96) or Cmd+R
            let isCmdR = event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "r"
            if event.keyCode == 96 || isCmdR {
                self.refreshAction()
                return true
            }
            return false
        }

        rootView.isDragActive = { [weak self] in
            guard let self else { return false }
            return self.dragPending || self.motionMode == .peeling || self.motionMode == .freeDrag
        }

        rootView.onMouseEntered = { [weak self] pt in
            guard let self else { return }
            self.isHovered = true
            self.updateSpecular(from: pt)
            if !self.reduceMotion {
                self.ensureRenderLoop()
            }
        }

        rootView.onMouseMoved = { [weak self] pt in
            guard let self else { return }
            self.isHovered = true
            self.updateSpecular(from: pt)
            if !self.reduceMotion {
                self.ensureRenderLoop()
            }
        }

        rootView.onMouseExited = { [weak self] in
            guard let self else { return }
            self.isHovered = false
            if self.motionMode == .idle && !self.reduceMotion {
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
        detailPanel.onEscapeKey = { [weak self] in self?.closeAllPopovers() }
        detailPanel.onResignKey = { [weak self] in
            guard let self else { return }
            let token = self.popoverToken
            DispatchQueue.main.async { [weak self] in
                guard let self, self.popoverToken == token, self.activePopoverKind == .detail else { return }
                if NSApp.keyWindow !== self.detailPanel && NSApp.keyWindow !== self.panel {
                    self.closeAllPopovers()
                }
            }
        }

        let orderView = OrderCardView(
            viewModel: viewModel,
            dragSession: orderDragSession,
            onCommitOrder: { [weak self] nextOrder in
                self?.setServiceOrderAction(nextOrder)
            },
            onClose: { [weak self] in
                self?.closeAllPopovers()
            }
        )
        let oHost = NSHostingView(rootView: orderView)
        orderHosting = oHost
        orderPanel.contentView = oHost
        orderPanel.onEscapeKey = { [weak self] in self?.closeAllPopovers() }
        orderPanel.onResignKey = { [weak self] in
            guard let self else { return }
            let token = self.popoverToken
            self.orderDragSession.cancel()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.popoverToken == token, self.activePopoverKind == .order else { return }
                if NSApp.keyWindow !== self.orderPanel && NSApp.keyWindow !== self.panel {
                    self.closeAllPopovers()
                }
            }
        }
    }

    // MARK: - Discs Layout

    private func rebuildDiscViews(_ discs: [RingDiscViewModel]) {
        // Auto-close detail popover if the active disc disappeared after refresh
        if activePopoverKind == .detail && viewModel.activeDetail == nil {
            closeAllPopovers()
        }

        // Keep tracking, presses and running ring animations alive across data-only refreshes.
        if discViews.elementsEqual(discs, by: { view, next in
            let old = view.currentDisc
            return old.key == next.key && old.itemGap == next.itemGap && old.showsSeparator == next.showsSeparator
        }) {
            for (view, disc) in zip(discViews, discs) where view.currentDisc != disc {
                view.update(disc: disc)
            }
            return
        }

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
        let bodyW = max(LiquidGlassView.orbDiameter, winW - margin * 2.0)
        let bodyH = max(LiquidGlassView.orbDiameter, winH - margin * 2.0)
        let padX = isHorizontal ? 9.0 : 7.0
        let padY = isHorizontal ? 7.0 : 9.0
        discContainer.frame = NSRect(
            x: padX,
            y: padY,
            width: max(1.0, bodyW - padX * 2.0),
            height: max(1.0, bodyH - padY * 2.0)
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
        if activePopoverKind == .detail && detailPanel.isVisible && viewModel.activeDiscKey == disc.key {
            closeAllPopovers()
            return
        }
        viewModel.selectDetail(disc)
        openPopover(.detail, anchorView: anchorView)
    }

    private func openPopover(_ kind: ActivePopoverKind, anchorView: NSView?) {
        // Cancel any active order drag and invalidate previous popover resign callbacks first
        orderDragSession.cancel()
        popoverToken &+= 1
        activePopoverKind = kind

        if kind == .detail {
            if orderPanel.isVisible { orderPanel.orderOut(nil) }
            positionAndShowPopover(detailPanel, anchorView: anchorView)
        } else if kind == .order {
            if detailPanel.isVisible { detailPanel.orderOut(nil) }
            viewModel.selectDetail(nil)
            orderDragSession.resetForNewPresentation()
            positionAndShowPopover(orderPanel, anchorView: nil)
        }
    }

    private func positionAndShowPopover(_ popover: FloatingGlassPopoverPanel, anchorView: NSView?) {
        let hosting: NSView? = (popover === detailPanel) ? detailHosting : orderHosting
        hosting?.layoutSubtreeIfNeeded()
        let contentSize = hosting?.fittingSize ?? NSSize(width: 280, height: 200)
        let popW = max(180.0, Double(contentSize.width))
        let popH = max(100.0, Double(contentSize.height))

        let layout = captureScreenLayout()
        let centerX = winX + winW * 0.5
        let centerY = winY + winH * 0.5
        let host = WindowPlacementHelper.findBestWorkArea(
            left: winX,
            top: winY,
            width: winW,
            height: winH,
            workAreas: layout.workAreas,
            primary: layout.primaryWorkArea
        )

        let bodyLeft = winX + WindowPlacementHelper.shadowMargin
        let bodyRight = winX + winW - WindowPlacementHelper.shadowMargin
        let bodyTop = winY + WindowPlacementHelper.shadowMargin
        let bodyBottom = winY + winH - WindowPlacementHelper.shadowMargin

        let anchorCenterX: Double
        let anchorCenterY: Double
        if let anchorView {
            let rectInRoot = anchorView.convert(anchorView.bounds, to: rootView)
            anchorCenterX = winX + Double(bodyOffsetInSurface.x + rectInRoot.midX)
            anchorCenterY = winY + Double(bodyOffsetInSurface.y + rectInRoot.midY)
        } else {
            anchorCenterX = centerX
            anchorCenterY = centerY
        }

        let gap = Self.popoverCardGap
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

        let cocoa = ScreenCoordinateConverter.topLeftToCocoaRect(
            left: popX,
            top: popY,
            width: popW,
            height: popH,
            referenceY: layout.referenceY
        )
        popover.setFrame(NSRect(x: cocoa.x, y: cocoa.y, width: cocoa.width, height: cocoa.height), display: true)
        popover.orderFrontRegardless()
        popover.makeKey()
        installOutsideClickMonitors()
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
        guard rootView.bodyPath?.contains(localPt) == true else { return }

        let layout = captureScreenLayout()
        dragPending = true
        didDrag = false
        pressCursorTopLeft = currentCursorTopLeft(referenceY: layout.referenceY)
        lastCursorTopLeft = pressCursorTopLeft
        pressedDiscView = discViewAt(localPt)
        pressedDiscView?.setPressed(true)
        updateSpecular(from: localPt)
        if !reduceMotion {
            ensureRenderLoop()
        }
    }

    private func handleMouseDragged(_ event: NSEvent) {
        let layout = captureScreenLayout()
        let cursor = currentCursorTopLeft(referenceY: layout.referenceY)
        lastCursorTopLeft = cursor

        if motionMode == .peeling || motionMode == .freeDrag {
            updateDragTargets(cursor, layout: layout)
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
        beginInteractiveDrag(cursor, layout: layout)
    }

    private func handleMouseUp(_ event: NSEvent) {
        let clickedDisc = (dragPending && !didDrag) ? pressedDiscView : nil
        pressedDiscView?.setPressed(false)
        pressedDiscView = nil
        dragPending = false

        if motionMode == .peeling || motionMode == .freeDrag {
            let layout = captureScreenLayout()
            let cursor = currentCursorTopLeft(referenceY: layout.referenceY)
            lastCursorTopLeft = cursor
            updateDragTargets(cursor, layout: layout)
            endInteractiveDrag(layout: layout)
        } else if let clickedDisc {
            clickedDisc.triggerClick()
        }
    }

    private func discViewAt(_ pointInRoot: CGPoint) -> ConcentricQuotaRingView? {
        let ptInContainer = discContainer.convert(pointInRoot, from: rootView)
        return discViews.first { $0.frame.contains(ptInContainer) }
    }

    private func beginInteractiveDrag(_ cursor: CGPoint, layout: ScreenLayoutSnapshot) {
        dragPending = false
        didDrag = true
        closeAllPopovers()
        smoothVelX = 0
        smoothVelY = 0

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
            anchorWorkArea = WindowPlacementHelper.findBestWorkArea(
                left: winX,
                top: winY,
                width: winW,
                height: winH,
                workAreas: layout.workAreas,
                primary: layout.primaryWorkArea
            )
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
            if !reduceMotion {
                triggerShimmer()
            }
        }

        updateDragTargets(cursor, layout: layout)
        if reduceMotion {
            applyImmediateDragFrame()
        } else {
            ensureRenderLoop()
        }
    }

    private func updateDragTargets(_ cursor: CGPoint, layout: ScreenLayoutSnapshot) {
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
                if !reduceMotion {
                    triggerShimmer()
                }
                updateDragTargets(cursor, layout: layout)
                return
            }

            let ratio = QuotaMath.clamp(max(0.0, outward) / Self.detachDistance, min: 0.0, max: 1.0)
            let eased = 1.0 - pow(1.0 - ratio, 1.85)
            let stretch = reduceMotion ? 0.0 : eased * Self.maxPullStretch
            pullTarget = stretch
            adhesionTarget = reduceMotion ? 1.0 : (1.0 - 0.16 * ratio)
            collapseTarget = reduceMotion ? 0.0 : (0.15 * ratio)
            shadowTarget = reduceMotion ? 0.0 : (ratio * 0.35)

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

            if reduceMotion {
                applyImmediateDragFrame()
            }
            return
        }

        let host = WindowPlacementHelper.findBestWorkArea(
            left: Double(cursor.x),
            top: Double(cursor.y),
            width: 1,
            height: 1,
            workAreas: layout.workAreas,
            primary: layout.primaryWorkArea
        )
        let orbHalf = LiquidGlassView.orbDiameter * 0.5
        let centerX = QuotaMath.clamp(Double(cursor.x), min: host.left + orbHalf, max: max(host.left + orbHalf, host.right - orbHalf))
        let centerY = QuotaMath.clamp(Double(cursor.y), min: host.top + orbHalf, max: max(host.top + orbHalf, host.bottom - orbHalf))

        let (preview, distance) = WindowPlacementHelper.detectPreviewEdge(
            centerX: centerX,
            centerY: centerY,
            bodyThickness: LiquidGlassView.orbDiameter,
            currentPreview: previewEdge,
            workAreas: layout.workAreas,
            primaryWorkArea: layout.primaryWorkArea
        )

        previewEdge = preview
        wallGap = distance
        pullTarget = 0.0
        collapseTarget = 1.0
        shadowTarget = 1.0
        adhesionTarget = 0.0
        allowWallClip = false

        if reduceMotion {
            collapse = 1.0
            adhesion = 0.0
            wallAnchor = 0.0
            wallTether = 0.0
        }

        evaluateFreeDragProgressTransitions(centerX: centerX, centerY: centerY, preview: preview, distance: distance)

        targetX = centerX - winW * 0.5
        targetY = centerY - winH * 0.5
        applyBridgeMagneticPull(preview: preview, distance: distance)

        if reduceMotion {
            applyImmediateDragFrame()
        }
    }

    private func evaluateFreeDragProgressTransitions(centerX: Double, centerY: Double, preview: DockEdge, distance: Double) {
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

        if currentSettings.snapToEdge && preview != .none {
            if bridgeConnected && bridgeEdge == preview {
                if distance > Self.bridgeDetachGap {
                    bridgeConnected = false
                    bridgeTarget = 0.0
                    if !reduceMotion { triggerShimmer() }
                }
            } else if collapse >= 0.80 && adhesion <= 0.10 && distance <= Self.bridgeAttachGap {
                bridgeEdge = preview
                bridgeConnected = true
                bridgeTarget = 1.0
                if !reduceMotion { triggerShimmer() }
            }

            if bridgeConnected && bridgeEdge == preview {
                bridgeBulgeTarget = 1.0
                let closeness = 1.0 - QuotaMath.clamp(distance / Self.bridgeDetachGap, min: 0.0, max: 1.0)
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

    private func applyBridgeMagneticPull(preview: DockEdge, distance: Double) {
        guard currentSettings.snapToEdge && bridgeConnected && bridgeEdge == preview else { return }
        let closeness = 1.0 - QuotaMath.clamp(distance / Self.bridgeDetachGap, min: 0.0, max: 1.0)
        let pullIn = reduceMotion ? 0.0 : min(distance, 3.8 * (0.35 + 0.65 * closeness))
        switch preview {
        case .left: targetX -= pullIn
        case .right: targetX += pullIn
        case .top: targetY -= pullIn
        case .bottom: targetY += pullIn
        case .none: break
        }
    }

    private func applyImmediateDragFrame() {
        winX = targetX
        winY = targetY
        adhesion = adhesionTarget
        wallAnchor = wallAnchorTarget
        wallTether = wallTetherTarget
        pullStretch = 0.0
        collapse = collapseTarget
        shadowElevation = shadowTarget
        bridgeAmount = bridgeTarget
        bridgeBulge = bridgeBulgeTarget
        bridgeShear = 0.0
        discContainer.layer?.opacity = Float(QuotaMath.clamp(1.0 - collapse * 1.35, min: 0.0, max: 1.0))
        applyPanelFrame(x: winX, y: winY, w: winW, h: winH)
        pushSurfaceVisuals()
    }

    private func endInteractiveDrag(layout: ScreenLayoutSnapshot) {
        dragPending = false
        if motionMode == .peeling {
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
            if reduceMotion {
                motionMode = .idle
                applyImmediateDragFrame()
                stopRenderLoop()
            } else {
                motionMode = .settling
                ensureRenderLoop()
            }
        } else {
            beginSnapSettle(persistAfter: true, animate: !reduceMotion, layout: layout)
        }
    }

    private func beginSnapSettle(persistAfter: Bool, animate: Bool, layout providedLayout: ScreenLayoutSnapshot? = nil) {
        let layout = providedLayout ?? captureScreenLayout()
        let vertSize = computeWindowSize(horizontal: false)
        let horizSize = computeWindowSize(horizontal: true)
        let centerX = winX + winW * 0.5
        let centerY = winY + winH * 0.5
        let released = motionMode == .freeDrag

        let snapped = WindowPlacementHelper.snapAfterDragOriented(
            centerX: released ? targetX + winW * 0.5 : centerX,
            centerY: released ? targetY + winH * 0.5 : centerY,
            verticalWindowWidth: Double(vertSize.width),
            verticalWindowHeight: Double(vertSize.height),
            horizontalWindowWidth: Double(horizSize.width),
            horizontalWindowHeight: Double(horizSize.height),
            snapToEdge: currentSettings.snapToEdge,
            currentlyHorizontal: isHorizontal,
            workAreas: layout.workAreas,
            primaryWorkArea: layout.primaryWorkArea,
            previewEdge: released ? previewEdge : .none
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
        if !reduceMotion {
            triggerShimmer()
        }

        if !animate || reduceMotion {
            motionMode = .idle
            winX = snapped.left
            winY = snapped.top
            adhesion = adhesionTarget
            wallAnchor = wallAnchorTarget
            wallTether = wallTetherTarget
            pullStretch = 0
            collapse = 0
            shadowElevation = shadowTarget
            discContainer.layer?.opacity = 1.0
            applyPanelFrame(x: winX, y: winY, w: winW, h: winH, layout: layout)
            pushSurfaceVisuals()
            stopRenderLoop()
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

        let layout = captureScreenLayout()
        var resolved = WindowPlacementHelper.resolvePlacement(
            savedLeft: currentSettings.windowLeft,
            savedTop: currentSettings.windowTop,
            windowWidth: winW,
            windowHeight: winH,
            snapToEdge: currentSettings.snapToEdge,
            preferredEdge: currentSettings.dockedEdge,
            workAreas: layout.workAreas,
            primaryWorkArea: layout.primaryWorkArea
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
                workAreas: layout.workAreas,
                primaryWorkArea: layout.primaryWorkArea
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
        applyPanelFrame(x: winX, y: winY, w: winW, h: winH, layout: layout)
        pushSurfaceVisuals()
    }

    private func reanchorPreservingEdge() {
        let layout = captureScreenLayout()
        var resolved = WindowPlacementHelper.resolvePlacement(
            savedLeft: winX,
            savedTop: winY,
            windowWidth: winW,
            windowHeight: winH,
            snapToEdge: currentSettings.snapToEdge,
            preferredEdge: currentEdge,
            workAreas: layout.workAreas,
            primaryWorkArea: layout.primaryWorkArea
        )

        let nextHorizontal = WindowPlacementHelper.isHorizontalEdge(resolved.edge)
        if nextHorizontal != isHorizontal {
            isHorizontal = nextHorizontal
            viewModel.isHorizontal = nextHorizontal
            let nextSize = computeWindowSize(horizontal: nextHorizontal)
            winW = Double(nextSize.width)
            winH = Double(nextSize.height)
            resolved = WindowPlacementHelper.resolvePlacement(
                savedLeft: winX,
                savedTop: winY,
                windowWidth: winW,
                windowHeight: winH,
                snapToEdge: currentSettings.snapToEdge,
                preferredEdge: resolved.edge,
                workAreas: layout.workAreas,
                primaryWorkArea: layout.primaryWorkArea
            )
            layoutDiscsAndResizeWindow()
        }

        winX = resolved.left; targetX = resolved.left
        winY = resolved.top; targetY = resolved.top
        currentEdge = resolved.edge
        surfaceEdge = resolved.edge
        previewEdge = resolved.edge
        allowWallClip = resolved.edge != .none
        adhesion = resolved.edge == .none ? 0.0 : 1.0; adhesionTarget = adhesion
        wallAnchor = allowWallClip ? 1.0 : 0.0; wallAnchorTarget = wallAnchor
        wallTether = allowWallClip ? 1.0 : 0.0; wallTetherTarget = wallTether
        clearBridgeState(immediate: true)
        applyPanelFrame(x: winX, y: winY, w: winW, h: winH, layout: layout)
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
        guard !reduceMotion else {
            shimmerProgress = -1.0
            return
        }
        shimmerProgress = 0.0
    }

    private func updateSpecular(from ptInBody: CGPoint) {
        let bw = max(1.0, Double(rootView.bounds.width))
        let bh = max(1.0, Double(rootView.bounds.height))
        specTarget = CGPoint(
            x: QuotaMath.clamp(Double(ptInBody.x) / bw, min: 0.0, max: 1.0),
            y: QuotaMath.clamp(Double(ptInBody.y) / bh, min: 0.0, max: 1.0)
        )
    }

    // MARK: - Display-Synchronized Render Loop

    private func ensureRenderLoop() {
        guard displayLinkRef == nil && fallbackTimer == nil else { return }
        frameClock.reset(now: ProcessInfo.processInfo.systemUptime)

        if #available(macOS 14.0, *) {
            let link = rootView.displayLink(target: self, selector: #selector(handleDisplayLinkTick(_:)))
            link.add(to: .main, forMode: .common)
            displayLinkRef = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60.0, target: self, selector: #selector(handleFallbackTimerTick(_:)), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            fallbackTimer = timer
        }
    }

    private func stopRenderLoop() {
        if #available(macOS 14.0, *) {
            (displayLinkRef as? CADisplayLink)?.invalidate()
        }
        displayLinkRef = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    @objc private func handleDisplayLinkTick(_ sender: AnyObject) {
        stepRenderFrame()
    }

    @objc private func handleFallbackTimerTick(_ sender: Timer) {
        stepRenderFrame()
    }

    private func stepRenderFrame() {
        guard !isSteppingFrame else { return }
        isSteppingFrame = true
        defer { isSteppingFrame = false }

        guard let dt = frameClock.advance(now: ProcessInfo.processInfo.systemUptime) else {
            return
        }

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

        // Re-evaluate progress-gated free-drag transitions (0.55 orientation flip & 0.80 liquid bridge)
        // even when the user holds the pointer stationary at the screen edge.
        if motionMode == .freeDrag {
            let layout = captureScreenLayout()
            updateDragTargets(lastCursorTopLeft, layout: layout)
        }

        let targetShear: Double = bridgeConnected ? QuotaMath.clamp(-smoothVelY * 0.008, min: -6.5, max: 6.5) : 0.0
        bridgeShear += (targetShear - bridgeShear) * (1.0 - exp(-12.0 * dt))

        let specAlpha = 1.0 - exp(-12.0 * dt)
        let targetSpecInt = (isHovered && !reduceMotion) ? 1.0 : 0.0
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

        if isHovered && motionMode == .idle && !reduceMotion {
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

        if motionMode == .idle && settledMorph && abs(breath - targetSpecInt) < 0.01
            && abs(specPos.x - specTarget.x) < 0.002 && abs(specPos.y - specTarget.y) < 0.002
        {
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
            pullStretch: reduceMotion ? 0.0 : pullStretch,
            collapse: collapse,
            flowAngleDeg: 0,
            flowStretch: 1.0,
            flowPhase: reduceMotion ? 0.0 : flowPhase,
            breathAmount: reduceMotion ? 0.0 : breath,
            shadowElevation: shadowElevation,
            specularNormalized: specPos,
            specularIntensity: reduceMotion ? 0.0 : specIntensity,
            shimmerProgress: reduceMotion ? -1.0 : shimmerProgress
        ))
        var toBody = CGAffineTransform(translationX: -bodyOffsetInSurface.x, y: -bodyOffsetInSurface.y)
        rootView.bodyPath = glassView.interactiveBodyPath().copy(using: &toBody)
    }

    // MARK: - Multi-Screen Coordinate Helpers (P1-4)

    private func captureScreenLayout() -> ScreenLayoutSnapshot {
        let snapshots = NSScreen.screens.map { screen in
            let f = screen.frame
            let vf = screen.visibleFrame
            return ScreenFrameSnapshot(
                frame: CocoaRect(x: Double(f.origin.x), y: Double(f.origin.y), width: Double(f.size.width), height: Double(f.size.height)),
                visibleFrame: CocoaRect(x: Double(vf.origin.x), y: Double(vf.origin.y), width: Double(vf.size.width), height: Double(vf.size.height))
            )
        }
        return ScreenCoordinateConverter.buildLayout(screens: snapshots)
    }

    private func currentCursorTopLeft(referenceY: Double) -> CGPoint {
        let loc = NSEvent.mouseLocation
        let pt = ScreenCoordinateConverter.cocoaPointToTopLeft(
            CocoaPoint(x: Double(loc.x), y: Double(loc.y)),
            referenceY: referenceY
        )
        return CGPoint(x: pt.x, y: pt.y)
    }

    private func applyPanelFrame(x: Double, y: Double, w: Double, h: Double, layout providedLayout: ScreenLayoutSnapshot? = nil) {
        let layout = providedLayout ?? captureScreenLayout()

        // Interactive window tightly wraps the glass body (no 20pt shadow margin).
        let bodyRect = LiquidGlassView.computeMorphBodyRect(
            totalWidth: w,
            totalHeight: h,
            edge: surfaceEdge,
            collapse: collapse,
            wallAnchor: wallAnchor
        )
        bodyOffsetInSurface = bodyRect.origin

        let bodyCocoa = ScreenCoordinateConverter.topLeftToCocoaRect(
            left: x + Double(bodyRect.minX),
            top: y + Double(bodyRect.minY),
            width: Double(bodyRect.width),
            height: Double(bodyRect.height),
            referenceY: layout.referenceY
        )
        let panelRect = NSRect(x: bodyCocoa.x, y: bodyCocoa.y, width: bodyCocoa.width, height: bodyCocoa.height)

        let surfaceCocoa = ScreenCoordinateConverter.topLeftToCocoaRect(
            left: x,
            top: y,
            width: w,
            height: h,
            referenceY: layout.referenceY
        )
        let surfaceRect = NSRect(x: surfaceCocoa.x, y: surfaceCocoa.y, width: surfaceCocoa.width, height: surfaceCocoa.height)

        if abs(panel.frame.origin.x - panelRect.origin.x) > 0.05
            || abs(panel.frame.origin.y - panelRect.origin.y) > 0.05
            || abs(panel.frame.size.width - panelRect.size.width) > 0.05
            || abs(panel.frame.size.height - panelRect.size.height) > 0.05
        {
            panel.setFrame(panelRect, display: true)
        }

        if abs(surfacePanel.frame.origin.x - surfaceRect.origin.x) > 0.05
            || abs(surfacePanel.frame.origin.y - surfaceRect.origin.y) > 0.05
            || abs(surfacePanel.frame.size.width - surfaceRect.size.width) > 0.05
            || abs(surfacePanel.frame.size.height - surfaceRect.size.height) > 0.05
        {
            surfacePanel.setFrame(surfaceRect, display: true)
            glassView.frame = NSRect(origin: .zero, size: surfaceRect.size)
        }
    }
}

import Combine
import CreditShowCore
import Foundation

enum TrayRingSeverity: Equatable {
    case noData
    case value
}

struct TrayRingSummary: Equatable {
    let minRemainingFraction: Double?
    let minFiveHourFraction: Double?
    let minSevenDayFraction: Double?
    let severity: TrayRingSeverity
    let tooltipText: String
}

enum RingVisualMode: Equatable {
    case hidden
    case missing
    case pendingReset
    case exhausted
    case value
}

struct RingLayerState: Equatable {
    let mode: RingVisualMode
    let fraction: Double
    let arcColorHex: UInt32
    let trackColorHex: UInt32
}

struct DetailWindowViewModel: Identifiable, Equatable {
    let id: String
    let label: String
    let valueText: String
    let resetText: String?
    let bar: RingLayerState
    let valueColorHex: UInt32

    var showsBar: Bool { bar.mode != .hidden }
}

struct QuotaDetailViewModel: Equatable {
    let title: String
    let planBadge: String?
    let statusBadge: String?
    let statusDetail: String?
    let isClaude: Bool
    let canConnectClaude: Bool
    let canInstallAntigravityCli: Bool
    let windows: [DetailWindowViewModel]
}

struct DiscKey: Hashable, Equatable {
    let service: ServiceId
    let groupId: String?
}

struct RingDiscViewModel: Identifiable, Equatable {
    var id: DiscKey { key }
    let key: DiscKey
    let glyph: BrandGlyph
    let glyphColorHex: UInt32
    let outerRing: RingLayerState
    let innerRing: RingLayerState
    let itemGap: Double
    let showsSeparator: Bool
    let tooltipText: String
    let detail: QuotaDetailViewModel
}

struct ServiceOrderItem: Identifiable, Equatable {
    var id: ServiceId { service }
    let service: ServiceId
    let displayName: String
    var isVisible: Bool
}

@MainActor
final class MainViewModel: ObservableObject {
    static let hiddenRing = RingLayerState(mode: .hidden, fraction: 0, arcColorHex: MonoPalette.trackOuterHex, trackColorHex: MonoPalette.trackOuterHex)
    static let missingOuterRing = RingLayerState(mode: .missing, fraction: 0, arcColorHex: MonoPalette.missingOuterHex, trackColorHex: MonoPalette.missingOuterHex)
    static let missingInnerRing = RingLayerState(mode: .missing, fraction: 0, arcColorHex: MonoPalette.missingInnerHex, trackColorHex: MonoPalette.missingInnerHex)

    @Published private(set) var discs: [RingDiscViewModel] = []
    @Published private(set) var orderItems: [ServiceOrderItem] = []
    @Published private(set) var activeDetail: QuotaDetailViewModel?
    @Published private(set) var activeDiscKey: DiscKey?
    @Published var isRefreshing: Bool = false
    @Published var isHorizontal: Bool = false

    private(set) var serviceOrder: [ServiceId]
    private(set) var visibleServices: [ServiceId]
    private(set) var antigravityPlanOverride: String?
    private(set) var traySummary: TrayRingSummary = TrayRingSummary(
        minRemainingFraction: nil,
        minFiveHourFraction: nil,
        minSevenDayFraction: nil,
        severity: .noData,
        tooltipText: "CreditShow"
    )

    var onTraySummaryChanged: ((TrayRingSummary) -> Void)?
    var onDiscsChanged: (([RingDiscViewModel]) -> Void)?

    private var latest: [ServiceId: ProviderSnapshot] = [:]
    private let clock: () -> Date
    private let timeZoneProvider: () -> TimeZone

    init(
        visibleServices: [ServiceId]? = nil,
        antigravityPlanOverride: String? = nil,
        serviceOrder: [ServiceId]? = nil,
        clock: @escaping () -> Date = { Date() },
        timeZoneProvider: @escaping () -> TimeZone = { .current }
    ) {
        let resolvedOrder: [ServiceId]
        if let serviceOrder {
            resolvedOrder = AppSettings.normalizeServiceOrder(serviceOrder)
        } else if let visibleServices, !visibleServices.isEmpty {
            resolvedOrder = AppSettings.normalizeServiceOrder(visibleServices)
        } else {
            resolvedOrder = AppSettings.allServices
        }
        self.serviceOrder = resolvedOrder

        if let visibleServices, !visibleServices.isEmpty {
            let visSet = Set(visibleServices)
            let filtered = resolvedOrder.filter { visSet.contains($0) }
            self.visibleServices = filtered.isEmpty ? [resolvedOrder[0]] : filtered
        } else {
            let defSet = Set(AppSettings.defaultVisibleServices)
            self.visibleServices = resolvedOrder.filter { defSet.contains($0) }
        }

        self.antigravityPlanOverride = AppSettings.normalizeAntigravityPlanLabel(antigravityPlanOverride)
        self.clock = clock
        self.timeZoneProvider = timeZoneProvider
        syncOrderItems()
    }

    func setAntigravityPlanOverride(_ planLabel: String?) {
        let normalized = AppSettings.normalizeAntigravityPlanLabel(planLabel)
        if antigravityPlanOverride != normalized {
            antigravityPlanOverride = normalized
            rebuildDiscs()
        }
    }

    func setDisplayFilter(_ services: [ServiceId]) {
        var unique: [ServiceId] = []
        for s in services where AppSettings.allServices.contains(s) && !unique.contains(s) {
            unique.append(s)
        }
        let ordered = serviceOrder.filter { unique.contains($0) }
        visibleServices = ordered.isEmpty ? [serviceOrder[0]] : ordered
        syncOrderItems()
        rebuildDiscs()
    }

    func setServiceOrder(_ order: [ServiceId], visibleServices: [ServiceId]? = nil) {
        serviceOrder = AppSettings.normalizeServiceOrder(order)
        let source = Set(visibleServices ?? self.visibleServices)
        let ordered = serviceOrder.filter { source.contains($0) }
        self.visibleServices = ordered.isEmpty ? [serviceOrder[0]] : ordered
        syncOrderItems()
        rebuildDiscs()
    }

    func selectDetail(_ disc: RingDiscViewModel?) {
        activeDiscKey = disc?.key
        activeDetail = disc?.detail
    }

    func updateSnapshot(_ snapshot: ProviderSnapshot) {
        latest[snapshot.service] = snapshot
        rebuildDiscs()
    }

    func updateSnapshots(_ snapshots: [ProviderSnapshot]) {
        for snap in snapshots {
            latest[snap.service] = snap
        }
        rebuildDiscs()
    }

    func rebuildDiscs() {
        let now = clock()
        let tz = timeZoneProvider()

        var nextDiscs: [RingDiscViewModel] = []
        var previousService: ServiceId?

        for service in visibleServices {
            guard let snapshot = latest[service] else { continue }
            let groups = Self.selectDisplayedGroups(snapshot)
            if groups.isEmpty {
                nextDiscs.append(buildDisc(snapshot: snapshot, group: nil, previousService: previousService, groupCount: 1, nowUtc: now, tz: tz))
                previousService = service
                continue
            }

            for group in groups {
                nextDiscs.append(buildDisc(snapshot: snapshot, group: group, previousService: previousService, groupCount: groups.count, nowUtc: now, tz: tz))
                previousService = service
            }
        }

        let discsChanged = nextDiscs != discs
        if discsChanged {
            discs = nextDiscs
        }

        if let activeKey = activeDiscKey {
            let matched = discs.first { $0.key == activeKey }
            activeDetail = matched?.detail
            if matched == nil {
                activeDiscKey = nil
            }
        }

        if discsChanged {
            onDiscsChanged?(nextDiscs)
        }

        let nextTray = computeTraySummary(nowUtc: now)
        if nextTray != traySummary {
            traySummary = nextTray
            onTraySummaryChanged?(nextTray)
        }
    }

    private func syncOrderItems() {
        let vis = Set(visibleServices)
        orderItems = serviceOrder.map { service in
            ServiceOrderItem(service: service, displayName: QuotaMath.defaultDisplayName(service), isVisible: vis.contains(service))
        }
    }

    private static func selectDisplayedGroups(_ snapshot: ProviderSnapshot) -> [QuotaGroupSnapshot] {
        snapshot.groups.filter { group in
            !group.windows.isEmpty && (snapshot.service != .antigravity || (!isClaudeGptGroup(group.id) && !isClaudeGptGroup(group.name)))
        }
    }

    private static func isClaudeGptGroup(_ label: String?) -> Bool {
        guard let lower = label?.lowercased() else { return false }
        return lower.contains("claude") || lower.contains("gpt")
    }

    private func buildDisc(
        snapshot: ProviderSnapshot,
        group: QuotaGroupSnapshot?,
        previousService: ServiceId?,
        groupCount: Int,
        nowUtc: Date,
        tz: TimeZone
    ) -> RingDiscViewModel {
        let w5 = group?.windows.first { $0.windowKind == .fiveHour }
        let w7 = group?.windows.first { $0.windowKind == .sevenDay }
        let customs = group?.windows.filter { $0.windowKind == .custom } ?? []
        let hasStandardOrEmpty = w5 != nil || w7 != nil || customs.isEmpty

        let outer = hasStandardOrEmpty
            ? Self.buildRingLayer(window: w5, isOuterFiveHour: true, snapshot: snapshot, nowUtc: nowUtc)
            : Self.buildRingLayer(window: customs[0], isOuterFiveHour: true, snapshot: snapshot, nowUtc: nowUtc)
        let inner = hasStandardOrEmpty
            ? Self.buildRingLayer(window: w7, isOuterFiveHour: false, snapshot: snapshot, nowUtc: nowUtc)
            : Self.hiddenRing

        let isSameServiceAsPrev = previousService == snapshot.service
        let hasGroupDivider = previousService != nil && !isSameServiceAsPrev && groupCount > 1

        let subject = Self.resolveSubjectName(snapshot: snapshot, group: group, groupCount: groupCount)
        let glyph = Self.resolveGlyph(service: snapshot.service, groupName: group?.name)
        let badge = Self.resolveStatusBadge(snapshot: snapshot, nowUtc: nowUtc, tz: tz)

        let allExhausted = snapshot.hasQuotaData
            && outer.mode == .exhausted
            && (inner.mode == .exhausted || inner.mode == .hidden || inner.mode == .missing)
        let glyphHex: UInt32
        if !snapshot.hasQuotaData || snapshot.isStale {
            glyphHex = MonoPalette.glyphMutedHex
        } else if allExhausted {
            glyphHex = MonoPalette.glyphDimHex
        } else {
            glyphHex = MonoPalette.glyphActiveHex
        }

        let tooltip = Self.buildTooltip(subject: subject, badge: badge, w5: w5, w7: w7, customs: customs, snapshot: snapshot, nowUtc: nowUtc)
        let detail = Self.buildDiscDetail(
            title: subject,
            badge: badge,
            snapshot: snapshot,
            antigravityPlanOverride: antigravityPlanOverride,
            w5: w5,
            w7: w7,
            customs: customs,
            nowUtc: nowUtc
        )

        let itemGap: Double = previousService == nil ? 0.0 : (hasGroupDivider ? 6.0 : (isSameServiceAsPrev ? 6.0 : 8.0))

        return RingDiscViewModel(
            key: DiscKey(service: snapshot.service, groupId: snapshot.service == .antigravity
                ? group.map(AntigravityProvider.poolKey) : group?.id),
            glyph: glyph,
            glyphColorHex: glyphHex,
            outerRing: outer,
            innerRing: inner,
            itemGap: itemGap,
            showsSeparator: hasGroupDivider,
            tooltipText: tooltip,
            detail: detail
        )
    }

    private static func resolveSubjectName(snapshot: ProviderSnapshot, group: QuotaGroupSnapshot?, groupCount: Int) -> String {
        guard let name = group?.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return snapshot.displayName
        }
        if snapshot.service == .antigravity && (groupCount <= 1 || name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("gemini models") == .orderedSame) {
            return snapshot.displayName
        }
        return "\(snapshot.displayName) · \(name)"
    }

    static func formatPlanBadge(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.caseInsensitiveCompare("unknown") != .orderedSame
        else {
            return nil
        }

        let hasUpper = trimmed.contains { $0.isUppercase }
        let hasLower = trimmed.contains { $0.isLowercase }
        if hasUpper && hasLower && !trimmed.contains("_") {
            return trimmed
        }

        let parts = trimmed.components(separatedBy: CharacterSet(charactersIn: "_- ")).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        let formatted = parts.map { part -> String in
            if part.contains(where: { $0.isUppercase }) && part.contains(where: { $0.isLowercase }) {
                return part
            }
            switch part.lowercased() {
            case "ai": return "AI"
            case "gpt": return "GPT"
            case let w where w.count == 1: return w.uppercased()
            case let w: return w.prefix(1).uppercased() + w.dropFirst()
            }
        }
        return formatted.joined(separator: " ")
    }

    private static func resolveGlyph(service: ServiceId, groupName: String?) -> BrandGlyph {
        if let lower = groupName?.lowercased(), !lower.isEmpty {
            if lower.contains("gemini") { return .gemini }
            if lower.contains("claude") { return .anthropic }
            if lower.contains("gpt") || lower.contains("codex") || lower.contains("openai") { return .openAi }
        }
        switch service {
        case .codex: return .openAi
        case .antigravity: return .gemini
        case .claude: return .anthropic
        }
    }

    private static func buildTooltip(
        subject: String,
        badge: String?,
        w5: QuotaWindowSnapshot?,
        w7: QuotaWindowSnapshot?,
        customs: [QuotaWindowSnapshot],
        snapshot: ProviderSnapshot,
        nowUtc: Date
    ) -> String {
        guard snapshot.hasQuotaData else {
            return (badge == nil || badge!.isEmpty) ? subject : "\(subject) · \(badge!)"
        }
        var parts = [subject]
        if let w5 {
            parts.append("5 小时限额 \(QuotaMath.formatCell(window: w5, capturedAtUtc: snapshot.capturedAtUtc, nowUtc: nowUtc).text)")
        }
        if let w7 {
            parts.append("周限额 \(QuotaMath.formatCell(window: w7, capturedAtUtc: snapshot.capturedAtUtc, nowUtc: nowUtc).text)")
        }
        for c in customs {
            parts.append("\(QuotaMath.getWindowTitle(c)) \(QuotaMath.formatCell(window: c, capturedAtUtc: snapshot.capturedAtUtc, nowUtc: nowUtc).text)")
        }
        if let badge, !badge.isEmpty {
            parts.append(badge)
        }
        return parts.joined(separator: " · ")
    }

    private static func buildDiscDetail(
        title: String,
        badge: String?,
        snapshot: ProviderSnapshot,
        antigravityPlanOverride: String?,
        w5: QuotaWindowSnapshot?,
        w7: QuotaWindowSnapshot?,
        customs: [QuotaWindowSnapshot],
        nowUtc: Date
    ) -> QuotaDetailViewModel {
        var rows: [DetailWindowViewModel] = []
        if w5 != nil || w7 != nil || customs.isEmpty {
            rows.append(buildDetailWindow(id: "5h", label: "5 小时限额", window: w5, isOuterFiveHour: true, snapshot: snapshot, nowUtc: nowUtc))
            rows.append(buildDetailWindow(id: "7d", label: "周限额", window: w7, isOuterFiveHour: false, snapshot: snapshot, nowUtc: nowUtc))
        }
        for (idx, c) in customs.enumerated() {
            rows.append(buildDetailWindow(id: "custom-\(idx)", label: QuotaMath.getWindowTitle(c), window: c, isOuterFiveHour: true, snapshot: snapshot, nowUtc: nowUtc))
        }

        let rawPlan = snapshot.planLabel ?? (snapshot.service == .antigravity ? antigravityPlanOverride : nil)
        return QuotaDetailViewModel(
            title: normalizeSingleLine(title),
            planBadge: snapshot.state == .notSignedIn ? nil : formatPlanBadge(rawPlan),
            statusBadge: badge,
            statusDetail: snapshot.hasQuotaData ? nil : snapshot.detailMessage,
            isClaude: snapshot.service == .claude,
            canConnectClaude: snapshot.service == .claude && snapshot.state == .notConfigured,
            canInstallAntigravityCli: snapshot.service == .antigravity && snapshot.state == .unavailable && snapshot.statusBadge == "未安装",
            windows: rows
        )
    }

    private static func buildDetailWindow(
        id: String,
        label: String,
        window: QuotaWindowSnapshot?,
        isOuterFiveHour: Bool,
        snapshot: ProviderSnapshot,
        nowUtc: Date
    ) -> DetailWindowViewModel {
        let formatted = QuotaMath.formatCell(window: window, capturedAtUtc: snapshot.capturedAtUtc, nowUtc: nowUtc)
        var resetText: String?
        if let reset = window?.resetsAtUtc, !formatted.isPendingReset {
            let countdown = QuotaMath.formatCountdown(resetUtc: reset, nowUtc: nowUtc)
            resetText = countdown == "已过重置时间" ? countdown : "\(countdown)后重置"
        }

        let valueText: String
        if let w = window, w.valueKind == .count, let total = w.totalCount, total > 0, !formatted.isPendingReset {
            valueText = "\(formatted.text) / \(total)"
        } else {
            valueText = formatted.text
        }

        let isCountWithoutPositiveTotal = window?.valueKind == .count && (window?.totalCount ?? 0) <= 0
        let bar = (isCountWithoutPositiveTotal && !formatted.isMissing)
            ? hiddenRing
            : buildLayerState(formatted: formatted, isOuterFiveHour: isOuterFiveHour, snapshot: snapshot, forDetailBar: true)

        let valueColorHex: UInt32
        if formatted.isMissing {
            valueColorHex = MonoPalette.textMutedHex
        } else if formatted.isPendingReset || snapshot.isStale || formatted.isExhausted {
            valueColorHex = MonoPalette.textSecondaryHex
        } else {
            valueColorHex = MonoPalette.textPrimaryHex
        }

        return DetailWindowViewModel(
            id: id,
            label: normalizeSingleLine(label),
            valueText: valueText,
            resetText: resetText,
            bar: bar,
            valueColorHex: valueColorHex
        )
    }

    private static func normalizeSingleLine(_ text: String) -> String {
        text.components(separatedBy: CharacterSet.newlines).joined(separator: " ")
    }

    private func computeTraySummary(nowUtc: Date) -> TrayRingSummary {
        var minFraction: Double?
        var min5h: Double?
        var min7d: Double?

        for service in visibleServices {
            guard let snapshot = latest[service], snapshot.hasQuotaData else { continue }
            for group in Self.selectDisplayedGroups(snapshot) {
                for window in group.windows {
                    let cell = QuotaMath.formatCell(window: window, capturedAtUtc: snapshot.capturedAtUtc, nowUtc: nowUtc)
                    if let ratio = cell.progressFraction, !cell.isPendingReset {
                        let clamped = QuotaMath.clamp(ratio, min: 0.0, max: 1.0)
                        minFraction = minFraction.map { min($0, clamped) } ?? clamped
                        if window.windowKind == .fiveHour {
                            min5h = min5h.map { min($0, clamped) } ?? clamped
                        } else if window.windowKind == .sevenDay {
                            min7d = min7d.map { min($0, clamped) } ?? clamped
                        }
                    }
                }
            }
        }

        guard let value = minFraction else {
            return TrayRingSummary(minRemainingFraction: nil, minFiveHourFraction: nil, minSevenDayFraction: nil, severity: .noData, tooltipText: "CreditShow")
        }

        let pctLabel: String
        if value == 0.0 {
            pctLabel = "0%"
        } else if value < 0.01 {
            pctLabel = "<1%"
        } else {
            pctLabel = "\(Int((value * 100.0).rounded(.toNearestOrAwayFromZero)))%"
        }
        return TrayRingSummary(
            minRemainingFraction: value,
            minFiveHourFraction: min5h,
            minSevenDayFraction: min7d,
            severity: .value,
            tooltipText: "CreditShow · 最低剩余 \(pctLabel)"
        )
    }

    private static func buildRingLayer(
        window: QuotaWindowSnapshot?,
        isOuterFiveHour: Bool,
        snapshot: ProviderSnapshot,
        nowUtc: Date
    ) -> RingLayerState {
        let formatted = QuotaMath.formatCell(window: window, capturedAtUtc: snapshot.capturedAtUtc, nowUtc: nowUtc)
        return buildLayerState(formatted: formatted, isOuterFiveHour: isOuterFiveHour, snapshot: snapshot, forDetailBar: false)
    }

    private static func buildLayerState(
        formatted: FormattedQuotaCell,
        isOuterFiveHour: Bool,
        snapshot: ProviderSnapshot,
        forDetailBar: Bool
    ) -> RingLayerState {
        if formatted.isMissing {
            return isOuterFiveHour ? missingOuterRing : missingInnerRing
        }
        if formatted.isPendingReset {
            return RingLayerState(mode: .pendingReset, fraction: 0, arcColorHex: MonoPalette.pendingRingHex, trackColorHex: MonoPalette.pendingRingHex)
        }
        let track = isOuterFiveHour ? MonoPalette.trackOuterHex : MonoPalette.trackInnerHex
        if formatted.isExhausted {
            let ex = MonoPalette.resolveExhaustedTrackHex(
                isOuterFiveHour: isOuterFiveHour,
                isStale: snapshot.isStale,
                forDetailBar: forDetailBar
            )
            return RingLayerState(mode: .exhausted, fraction: 0, arcColorHex: ex, trackColorHex: ex)
        }
        guard let frac = formatted.progressFraction else {
            return forDetailBar ? hiddenRing : (isOuterFiveHour ? missingOuterRing : missingInnerRing)
        }
        let arc = MonoPalette.resolveArcColorHex(
            band: QuotaMath.classifyColorBand(fraction: frac),
            isOuterFiveHour: isOuterFiveHour,
            isStale: snapshot.isStale
        )
        return RingLayerState(mode: .value, fraction: frac, arcColorHex: arc, trackColorHex: track)
    }

    private static func resolveStatusBadge(snapshot: ProviderSnapshot, nowUtc: Date, tz: TimeZone) -> String? {
        if let captured = snapshot.capturedAtUtc, snapshot.isStale || snapshot.isPassiveEventSource {
            return QuotaMath.formatCapturedBadge(captured, nowUtc: nowUtc, timeZone: tz)
        }
        return snapshot.statusBadge
    }
}

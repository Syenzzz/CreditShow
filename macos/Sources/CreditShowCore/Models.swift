import Foundation

public enum ServiceId: String, Codable, CaseIterable, Hashable, Sendable {
    case codex
    case claude
    case antigravity
}

public enum QuotaWindowKind: String, Codable, Hashable, Sendable {
    case fiveHour
    case sevenDay
    case custom
}

public enum QuotaValueKind: String, Codable, Hashable, Sendable {
    case percentage
    case count
}

public enum QuotaColorBand: Equatable, Sendable {
    case normal
    case warning
    case low
}

public enum ProviderState: String, Codable, Hashable, Sendable {
    case loading
    case ok
    case stale
    case notSignedIn
    case notConfigured
    case customEndpoint
    case waitingForSession
    case noRateLimitData
    case unavailable
    case rateLimited
    case error
}

public struct QuotaWindowSnapshot: Codable, Equatable, Hashable, Sendable {
    public var windowKind: QuotaWindowKind
    public var durationMinutes: Int64?
    public var customLabel: String?
    public var valueKind: QuotaValueKind
    public var remainingPercent: Double?
    public var remainingCount: Int64?
    public var totalCount: Int64?
    public var countUnit: String?
    public var resetsAtUtc: Date?
    public var isExhausted: Bool
    public var rawId: String?

    public init(
        windowKind: QuotaWindowKind,
        durationMinutes: Int64? = nil,
        customLabel: String? = nil,
        valueKind: QuotaValueKind = .percentage,
        remainingPercent: Double? = nil,
        remainingCount: Int64? = nil,
        totalCount: Int64? = nil,
        countUnit: String? = nil,
        resetsAtUtc: Date? = nil,
        isExhausted: Bool = false,
        rawId: String? = nil
    ) {
        self.windowKind = windowKind
        self.durationMinutes = durationMinutes
        self.customLabel = customLabel
        self.valueKind = valueKind
        self.remainingPercent = remainingPercent
        self.remainingCount = remainingCount
        self.totalCount = totalCount
        self.countUnit = countUnit
        self.resetsAtUtc = resetsAtUtc
        self.isExhausted = isExhausted
        self.rawId = rawId
    }
}

public struct QuotaGroupSnapshot: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String?
    public var description: String?
    public var windows: [QuotaWindowSnapshot]

    public init(
        id: String = "default",
        name: String? = nil,
        description: String? = nil,
        windows: [QuotaWindowSnapshot] = []
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.windows = windows
    }
}

public struct ProviderSnapshot: Codable, Equatable, Sendable {
    public var service: ServiceId
    public var displayName: String
    public var sourceLabel: String
    public var state: ProviderState
    public var isPassiveEventSource: Bool
    public var isStale: Bool
    public var statusBadge: String?
    public var detailMessage: String?
    public var accountKey: String?
    public var isAccountConfirmed: Bool
    public var logonSessionId: String?
    public var planLabel: String?
    public var capturedAtUtc: Date?
    public var lastAttemptAtUtc: Date?
    public var retryAfterUtc: Date?
    public var groups: [QuotaGroupSnapshot]

    public var hasQuotaData: Bool {
        groups.contains { !$0.windows.isEmpty }
    }

    public init(
        service: ServiceId,
        displayName: String = "",
        sourceLabel: String = "",
        state: ProviderState = .loading,
        isPassiveEventSource: Bool = false,
        isStale: Bool = false,
        statusBadge: String? = nil,
        detailMessage: String? = nil,
        accountKey: String? = nil,
        isAccountConfirmed: Bool = false,
        logonSessionId: String? = nil,
        planLabel: String? = nil,
        capturedAtUtc: Date? = nil,
        lastAttemptAtUtc: Date? = nil,
        retryAfterUtc: Date? = nil,
        groups: [QuotaGroupSnapshot] = []
    ) {
        self.service = service
        self.displayName = displayName
        self.sourceLabel = sourceLabel
        self.state = state
        self.isPassiveEventSource = isPassiveEventSource
        self.isStale = isStale
        self.statusBadge = statusBadge
        self.detailMessage = detailMessage
        self.accountKey = accountKey
        self.isAccountConfirmed = isAccountConfirmed
        self.logonSessionId = logonSessionId
        self.planLabel = planLabel
        self.capturedAtUtc = capturedAtUtc
        self.lastAttemptAtUtc = lastAttemptAtUtc
        self.retryAfterUtc = retryAfterUtc
        self.groups = groups
    }
}

public struct FormattedQuotaCell: Equatable, Sendable {
    public let text: String
    public let progressFraction: Double?
    public let isPendingReset: Bool
    public let isMissing: Bool
    public let isExhausted: Bool
    public let isLow: Bool
    public let isCritical: Bool

    public init(
        text: String,
        progressFraction: Double?,
        isPendingReset: Bool,
        isMissing: Bool,
        isExhausted: Bool,
        isLow: Bool,
        isCritical: Bool
    ) {
        self.text = text
        self.progressFraction = progressFraction
        self.isPendingReset = isPendingReset
        self.isMissing = isMissing
        self.isExhausted = isExhausted
        self.isLow = isLow
        self.isCritical = isCritical
    }
}

public protocol QuotaProvider: Sendable {
    var service: ServiceId { get }
    var displayName: String { get }
    var sourceLabel: String { get }
    var isPassiveEventSource: Bool { get }
    func fetch(nowUtc: Date) async -> ProviderSnapshot
}

import Foundation

public final class ClaudeProvider: QuotaProvider, @unchecked Sendable {
    public static let defaultSource = "Claude Code 状态栏"
    private static let staleThreshold: TimeInterval = 600

    private let paths: CreditShowPaths
    private let logonSessionProvider: @Sendable () -> String
    private let timeZoneProvider: @Sendable () -> TimeZone

    public init(
        paths: CreditShowPaths = CreditShowPaths(),
        logonSessionProvider: @escaping @Sendable () -> String = AccountFingerprint.currentLogonSessionId,
        timeZoneProvider: @escaping @Sendable () -> TimeZone = { .current }
    ) {
        self.paths = paths
        self.logonSessionProvider = logonSessionProvider
        self.timeZoneProvider = timeZoneProvider
    }

    public var service: ServiceId { .claude }
    public var displayName: String { "Claude" }
    public var sourceLabel: String { Self.defaultSource }
    public var isPassiveEventSource: Bool { true }

    public func fetch(nowUtc: Date) async -> ProviderSnapshot {
        readSnapshot(nowUtc: nowUtc)
    }

    public func readSnapshot(nowUtc: Date) -> ProviderSnapshot {
        let env = ClaudeStatusLineBridge.inspectEnvironment(paths: paths)
        let logonSession = logonSessionProvider()
        let tz = timeZoneProvider()
        var record = AtomicJsonStore.load(ClaudeBridgeSnapshotRecord.self, from: paths.claudeBridgeSnapshotPath)

        if let rec = record,
           ClaudeStatusLineBridge.hasAccountMismatch(
               record: rec,
               currentAccountKey: env.accountKey,
               currentAccountConfirmed: env.hasOAuthAccount,
               currentLogonSessionId: logonSession
           )
        {
            let wasConfirmedSignedOut = rec.isAccountConfirmed
                && rec.accountKey != nil && !rec.accountKey!.isEmpty
                && !env.hasOAuthAccount
            ClaudeStatusLineBridge.clearSnapshotFile(paths: paths)
            if wasConfirmedSignedOut {
                return createStatus(
                    state: .notSignedIn,
                    badge: "未登录",
                    detail: "Claude 账号已退出或变更，已清空旧读数。",
                    env: env,
                    nowUtc: nowUtc,
                    logonSessionId: logonSession
                )
            }
            record = nil
        }

        if let rec = record, !rec.windows.isEmpty, let capturedUtc = rec.capturedAtUtc {
            let isAged = nowUtc.timeIntervalSince(capturedUtc) >= Self.staleThreshold
            let group = QuotaGroupSnapshot(id: "claude", name: nil, windows: rec.windows)

            var detail = "仅用网页或桌面聊天期间不会自动推送更新，可打开 Claude 用量页对照。"
            if !env.isBridgeInstalled {
                detail = "状态栏接入已关闭，当前为上次保留读数。"
            } else if let customBase = env.customBaseUrl {
                detail = "当前 Claude Code 指向 \(customBase)，无法刷新官方订阅读数。"
            } else if !rec.lastEventHadRateLimits && rec.lastEventAtUtc > capturedUtc {
                let ts = QuotaMath.formatLocalTimestamp(rec.lastEventAtUtc, nowUtc: nowUtc, timeZone: tz)
                detail = "最近一次状态栏事件（\(ts)）未携带 rate_limits，保留上次有效读数。"
            }

            let resolvedAccountKey = rec.accountKey ?? env.accountKey
            var snapshot = ProviderSnapshot(
                service: .claude,
                displayName: "Claude",
                sourceLabel: Self.defaultSource,
                state: isAged ? .stale : .ok,
                isPassiveEventSource: true,
                isStale: isAged,
                statusBadge: QuotaMath.formatCapturedBadge(capturedUtc, nowUtc: nowUtc, timeZone: tz),
                detailMessage: detail,
                accountKey: resolvedAccountKey,
                isAccountConfirmed: (rec.isAccountConfirmed || env.hasOAuthAccount)
                    && resolvedAccountKey != nil && !resolvedAccountKey!.isEmpty,
                logonSessionId: logonSession,
                planLabel: rec.planLabel ?? env.planLabel,
                capturedAtUtc: capturedUtc,
                lastAttemptAtUtc: nowUtc,
                groups: [group]
            )

            if QuotaMath.hasAnyPendingReset(snapshot: snapshot, nowUtc: nowUtc) {
                snapshot.isStale = true
                snapshot.state = .stale
            }
            return snapshot
        }

        if let customBase = env.customBaseUrl {
            let bridgeNote = env.isBridgeInstalled ? "状态栏已接入，" : "尚未接入状态栏，且"
            return createStatus(
                state: .customEndpoint,
                badge: "自定义接口",
                detail: "\(bridgeNote)当前 Claude Code 指向 \(customBase)（非 Anthropic 官方接口），无法获取官方订阅 rate_limits。",
                env: env,
                nowUtc: nowUtc,
                logonSessionId: logonSession
            )
        }

        if !env.isBridgeInstalled {
            let authHint = env.hasOAuthAccount ? nil : "需登录 Claude Code 订阅账号。"
            return createStatus(
                state: .notConfigured,
                badge: "未接入",
                detail: authHint,
                env: env,
                nowUtc: nowUtc,
                logonSessionId: logonSession
            )
        }

        if let rec = record, !rec.lastEventHadRateLimits {
            let ts = QuotaMath.formatLocalTimestamp(rec.lastEventAtUtc, nowUtc: nowUtc, timeZone: tz)
            return createStatus(
                state: .noRateLimitData,
                badge: "无额度字段",
                detail: "已收到状态栏事件（\(ts)），但未返回 rate_limits（仅官方订阅账号收到首个 API 响应后下发）。",
                env: env,
                nowUtc: nowUtc,
                logonSessionId: logonSession
            )
        }

        if !env.hasOAuthAccount {
            return createStatus(
                state: .notSignedIn,
                badge: "未登录",
                detail: "未检测到 Claude 官方订阅登录（~/.claude.json 缺少 oauthAccount）。",
                env: env,
                nowUtc: nowUtc,
                logonSessionId: logonSession
            )
        }

        return createStatus(
            state: .waitingForSession,
            badge: "等待会话",
            detail: "状态栏已接入，等待 Claude Code 收到首个 API 响应；也可打开官方用量页查看。",
            env: env,
            nowUtc: nowUtc,
            logonSessionId: logonSession
        )
    }

    private func createStatus(
        state: ProviderState,
        badge: String,
        detail: String?,
        env: ClaudeEnvironmentInfo,
        nowUtc: Date,
        logonSessionId: String
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            service: .claude,
            displayName: "Claude",
            sourceLabel: Self.defaultSource,
            state: state,
            isPassiveEventSource: true,
            isStale: false,
            statusBadge: badge,
            detailMessage: detail,
            accountKey: env.accountKey,
            isAccountConfirmed: env.hasOAuthAccount,
            logonSessionId: logonSessionId,
            planLabel: env.planLabel,
            capturedAtUtc: nil,
            lastAttemptAtUtc: nowUtc,
            groups: []
        )
    }
}

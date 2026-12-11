namespace CreditShow.Core.Providers;

public sealed class ClaudeProvider : IQuotaProvider
{
    public const string DefaultSource = "Claude Code 状态栏";
    private static readonly TimeSpan StaleThreshold = TimeSpan.FromMinutes(10);

    private readonly CreditShowPaths _paths;
    private readonly Func<string> _logonSessionProvider;
    private readonly Func<TimeZoneInfo> _timeZoneProvider;

    public ClaudeProvider(
        CreditShowPaths? paths = null,
        Func<string>? logonSessionProvider = null,
        Func<TimeZoneInfo>? timeZoneProvider = null)
    {
        _paths = paths ?? new CreditShowPaths();
        _logonSessionProvider = logonSessionProvider ?? AccountFingerprint.GetCurrentLogonSessionId;
        _timeZoneProvider = timeZoneProvider ?? (() => TimeZoneInfo.Local);
    }

    public ServiceId Service => ServiceId.Claude;
    public string DisplayName => "Claude";
    public string SourceLabel => DefaultSource;
    public bool IsPassiveEventSource => true;

    public Task<ProviderSnapshot> FetchAsync(DateTimeOffset nowUtc, CancellationToken cancellationToken)
    {
        var snapshot = ReadSnapshot(nowUtc);
        return Task.FromResult(snapshot);
    }

    public ProviderSnapshot ReadSnapshot(DateTimeOffset nowUtc)
    {
        var utcNow = nowUtc.ToUniversalTime();
        var env = ClaudeStatusLineBridge.InspectEnvironment(_paths);
        var logonSession = _logonSessionProvider();
        var tz = _timeZoneProvider();
        var record = AtomicJsonStore.Load<ClaudeBridgeSnapshotRecord>(_paths.ClaudeBridgeSnapshotPath);

        if (record is not null && ClaudeStatusLineBridge.HasAccountMismatch(record, env.AccountKey, env.HasOAuthAccount, logonSession))
        {
            var wasConfirmedSignedOut = record.IsAccountConfirmed
                && !string.IsNullOrWhiteSpace(record.AccountKey)
                && !env.HasOAuthAccount;
            ClaudeStatusLineBridge.ClearSnapshotFile(_paths);
            if (wasConfirmedSignedOut)
            {
                return CreateStatus(ProviderState.NotSignedIn, "未登录", "Claude 账号已退出或变更，已清空旧读数。", env, utcNow, logonSession);
            }

            record = null;
        }

        if (record is not null && record.Windows.Count > 0 && record.CapturedAtUtc.HasValue)
        {
            var capturedUtc = record.CapturedAtUtc.Value.ToUniversalTime();
            var isAged = (utcNow - capturedUtc) >= StaleThreshold;
            var group = new QuotaGroupSnapshot
            {
                Id = "claude",
                Name = null,
                Windows = record.Windows
            };

            string? detail = "仅用网页或桌面聊天期间不会自动推送更新，可打开 Claude 用量页对照。";
            if (!env.IsBridgeInstalled)
            {
                detail = "状态栏接入已关闭，当前为上次保留读数。";
            }
            else if (env.CustomBaseUrl is not null)
            {
                detail = $"当前 Claude Code 指向 {env.CustomBaseUrl}，无法刷新官方订阅读数。";
            }
            else if (!record.LastEventHadRateLimits && record.LastEventAtUtc > capturedUtc)
            {
                detail = $"最近一次状态栏事件（{QuotaMath.FormatLocalTimestamp(record.LastEventAtUtc, utcNow, timeZone: tz)}）未携带 rate_limits，保留上次有效读数。";
            }

            var snapshot = new ProviderSnapshot
            {
                Service = ServiceId.Claude,
                DisplayName = "Claude",
                SourceLabel = DefaultSource,
                State = isAged ? ProviderState.Stale : ProviderState.Ok,
                IsPassiveEventSource = true,
                IsStale = isAged,
                // Passive source always displays the real capture time so refreshing never hides snapshot age.
                StatusBadge = QuotaMath.FormatCapturedBadge(capturedUtc, utcNow, tz),
                DetailMessage = detail,
                AccountKey = record.AccountKey ?? env.AccountKey,
                IsAccountConfirmed = (record.IsAccountConfirmed || env.HasOAuthAccount)
                    && !string.IsNullOrWhiteSpace(record.AccountKey ?? env.AccountKey),
                LogonSessionId = logonSession,
                PlanLabel = record.PlanLabel ?? env.PlanLabel,
                CapturedAtUtc = capturedUtc,
                LastAttemptAtUtc = utcNow,
                Groups = [group]
            };

            if (QuotaMath.HasAnyPendingReset(snapshot, utcNow))
            {
                snapshot = snapshot with { IsStale = true, State = ProviderState.Stale };
            }

            return snapshot;
        }

        if (env.CustomBaseUrl is not null)
        {
            var bridgeNote = env.IsBridgeInstalled ? "状态栏已接入，" : "尚未接入状态栏，且";
            return CreateStatus(
                ProviderState.CustomEndpoint,
                "自定义接口",
                $"{bridgeNote}当前 Claude Code 指向 {env.CustomBaseUrl}（非 Anthropic 官方接口），无法获取官方订阅 rate_limits。",
                env,
                utcNow,
                logonSession);
        }

        if (!env.IsBridgeInstalled)
        {
            var authHint = env.HasOAuthAccount ? null : "需登录 Claude Code 订阅账号。";
            return CreateStatus(ProviderState.NotConfigured, "未接入", authHint, env, utcNow, logonSession);
        }

        if (record is not null && !record.LastEventHadRateLimits)
        {
            return CreateStatus(
                ProviderState.NoRateLimitData,
                "无额度字段",
                $"已收到状态栏事件（{QuotaMath.FormatLocalTimestamp(record.LastEventAtUtc, utcNow, timeZone: tz)}），但未返回 rate_limits（仅官方订阅账号收到首个 API 响应后下发）。",
                env,
                utcNow,
                logonSession);
        }

        if (!env.HasOAuthAccount)
        {
            return CreateStatus(
                ProviderState.NotSignedIn,
                "未登录",
                "未检测到 Claude 官方订阅登录（~/.claude.json 缺少 oauthAccount）。",
                env,
                utcNow,
                logonSession);
        }

        return CreateStatus(
            ProviderState.WaitingForSession,
            "等待会话",
            "状态栏已接入，等待 Claude Code 收到首个 API 响应；也可打开官方用量页查看。",
            env,
            utcNow,
            logonSession);
    }

    private static ProviderSnapshot CreateStatus(
        ProviderState state,
        string badge,
        string? detail,
        ClaudeEnvironmentInfo env,
        DateTimeOffset nowUtc,
        string logonSessionId) => new()
        {
            Service = ServiceId.Claude,
            DisplayName = "Claude",
            SourceLabel = DefaultSource,
            State = state,
            IsPassiveEventSource = true,
            IsStale = false,
            StatusBadge = badge,
            DetailMessage = detail,
            AccountKey = env.AccountKey,
            IsAccountConfirmed = env.HasOAuthAccount,
            LogonSessionId = logonSessionId,
            PlanLabel = env.PlanLabel,
            CapturedAtUtc = null,
            LastAttemptAtUtc = nowUtc,
            Groups = []
        };
}

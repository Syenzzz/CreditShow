using System.ComponentModel;
using System.Diagnostics;
using System.Text.Json;

namespace CreditShow.Core.Providers;

public sealed record CodexRpcExchangeResult(
    string? AccountResultJson,
    string? AccountError,
    string? RateLimitsResultJson,
    string? RateLimitsError,
    bool NotFound = false,
    bool TimedOut = false,
    string? TransportError = null);

public interface ICodexAppServerClient
{
    Task<CodexRpcExchangeResult> ReadAccountAndRateLimitsAsync(TimeSpan timeout, CancellationToken cancellationToken);
}

public sealed class StdioCodexAppServerClient : ICodexAppServerClient
{
    private readonly string? _overrideExecutablePath;

    public StdioCodexAppServerClient(string? overrideExecutablePath = null)
    {
        _overrideExecutablePath = overrideExecutablePath;
    }

    public async Task<CodexRpcExchangeResult> ReadAccountAndRateLimitsAsync(TimeSpan timeout, CancellationToken cancellationToken)
    {
        var executable = ExecutableLocator.FindCodexExecutable(_overrideExecutablePath);
        if (executable is null)
        {
            return new CodexRpcExchangeResult(null, null, null, null, NotFound: true, TransportError: "未找到 codex 可执行文件");
        }

        var psi = ExecutableLocator.CreateStartInfo(executable, ["app-server"]);
        using var process = new Process { StartInfo = psi };
        try
        {
            if (!process.Start())
            {
                return new CodexRpcExchangeResult(null, null, null, null, TransportError: "无法启动 codex app-server");
            }
        }
        catch (Win32Exception ex) when (ex.NativeErrorCode is 2 or 3)
        {
            return new CodexRpcExchangeResult(null, null, null, null, NotFound: true, TransportError: ex.Message);
        }
        catch (Exception ex)
        {
            return new CodexRpcExchangeResult(null, null, null, null, TransportError: ex.Message);
        }

        using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        linkedCts.CancelAfter(timeout);

        string? accountResult = null;
        string? accountError = null;
        string? rateLimitsResult = null;
        string? rateLimitsError = null;
        var initialized = false;
        var hasAccountResponse = false;
        var hasRateLimitsResponse = false;
        var stderrLines = new List<string>();

        var stderrTask = Task.Run(async () =>
        {
            try
            {
                while (await process.StandardError.ReadLineAsync(CancellationToken.None).ConfigureAwait(false) is { } line)
                {
                    if (stderrLines.Count < 8 && !string.IsNullOrWhiteSpace(line))
                    {
                        stderrLines.Add(line.Trim());
                    }
                }
            }
            catch
            {
            }
        }, CancellationToken.None);

        try
        {
            var initRequest = """{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"creditshow","version":"1.0.0"},"capabilities":{"experimentalApi":true}}}""";
            await process.StandardInput.WriteLineAsync(initRequest.AsMemory(), linkedCts.Token).ConfigureAwait(false);
            await process.StandardInput.FlushAsync(linkedCts.Token).ConfigureAwait(false);

            while (!linkedCts.Token.IsCancellationRequested)
            {
                var line = await process.StandardOutput.ReadLineAsync(linkedCts.Token).ConfigureAwait(false);
                if (line is null)
                {
                    break;
                }

                if (string.IsNullOrWhiteSpace(line) || line[0] != '{')
                {
                    continue;
                }

                try
                {
                    using var doc = JsonDocument.Parse(line);
                    var root = doc.RootElement;
                    if (!root.TryGetProperty("id", out var idProp) || idProp.ValueKind != JsonValueKind.Number || !idProp.TryGetInt32(out var id))
                    {
                        continue;
                    }

                    if (id == 1 && !initialized)
                    {
                        if (root.TryGetProperty("error", out var initErr))
                        {
                            return new CodexRpcExchangeResult(null, null, null, null, TransportError: ExtractRpcError(initErr));
                        }

                        initialized = true;
                        await process.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","method":"initialized","params":{}}""".AsMemory(), linkedCts.Token).ConfigureAwait(false);
                        await process.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","id":2,"method":"account/read","params":{"refreshToken":false}}""".AsMemory(), linkedCts.Token).ConfigureAwait(false);
                        await process.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","id":3,"method":"account/rateLimits/read"}""".AsMemory(), linkedCts.Token).ConfigureAwait(false);
                        await process.StandardInput.FlushAsync(linkedCts.Token).ConfigureAwait(false);
                    }
                    else if (id == 2)
                    {
                        hasAccountResponse = true;
                        if (root.TryGetProperty("result", out var res))
                        {
                            accountResult = res.GetRawText();
                            if (CodexProvider.ParseAccountInfo(accountResult).ExplicitlySignedOut)
                            {
                                break;
                            }
                        }
                        else if (root.TryGetProperty("error", out var err))
                        {
                            accountError = ExtractRpcError(err);
                        }
                    }
                    else if (id == 3)
                    {
                        hasRateLimitsResponse = true;
                        if (root.TryGetProperty("result", out var res))
                        {
                            rateLimitsResult = res.GetRawText();
                        }
                        else if (root.TryGetProperty("error", out var err))
                        {
                            rateLimitsError = ExtractRpcError(err);
                        }
                    }

                    if (hasAccountResponse && hasRateLimitsResponse)
                    {
                        break;
                    }
                }
                catch (JsonException)
                {
                }
            }
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            return new CodexRpcExchangeResult(accountResult, accountError, rateLimitsResult, rateLimitsError, TimedOut: true);
        }
        finally
        {
            SystemProcessRunner.TryKillTree(process);
            try
            {
                await stderrTask.WaitAsync(TimeSpan.FromMilliseconds(300)).ConfigureAwait(false);
            }
            catch
            {
            }
        }

        string? transportError = null;
        if (!hasRateLimitsResponse)
        {
            transportError = stderrLines.Count > 0
                ? string.Join(" | ", stderrLines)
                : "codex app-server 在返回额度前已退出";
        }

        return new CodexRpcExchangeResult(accountResult, accountError, rateLimitsResult, rateLimitsError, TransportError: transportError);
    }

    private static string ExtractRpcError(JsonElement errorElement)
    {
        if (errorElement.ValueKind == JsonValueKind.Object && errorElement.TryGetProperty("message", out var msg) && msg.ValueKind == JsonValueKind.String)
        {
            return msg.GetString() ?? "RPC 错误";
        }

        return errorElement.GetRawText();
    }
}

public sealed class CodexProvider : IQuotaProvider
{
    public const string DefaultSource = "codex app-server";
    private readonly ICodexAppServerClient _client;
    private readonly TimeSpan _timeout;
    private readonly Func<string> _logonSessionProvider;

    public CodexProvider(
        ICodexAppServerClient? client = null,
        TimeSpan? timeout = null,
        Func<string>? logonSessionProvider = null)
    {
        _client = client ?? new StdioCodexAppServerClient();
        _timeout = timeout ?? TimeSpan.FromSeconds(25);
        _logonSessionProvider = logonSessionProvider ?? AccountFingerprint.GetCurrentLogonSessionId;
    }

    public ServiceId Service => ServiceId.Codex;
    public string DisplayName => "Codex";
    public string SourceLabel => DefaultSource;
    public bool IsPassiveEventSource => false;

    public async Task<ProviderSnapshot> FetchAsync(DateTimeOffset nowUtc, CancellationToken cancellationToken)
    {
        var exchange = await _client.ReadAccountAndRateLimitsAsync(_timeout, cancellationToken).ConfigureAwait(false);
        return ParseExchange(exchange, nowUtc, _logonSessionProvider());
    }

    public static ProviderSnapshot ParseExchange(CodexRpcExchangeResult exchange, DateTimeOffset nowUtc, string? logonSessionId = null)
    {
        var accountInfo = ParseAccountInfo(exchange.AccountResultJson);

        if (exchange.NotFound)
        {
            return CreateStatus(ProviderState.Unavailable, "未安装", "未找到 Codex CLI，请确认 codex 已安装并在 PATH 中。", accountInfo, nowUtc, logonSessionId);
        }

        if (accountInfo.ExplicitlySignedOut)
        {
            return CreateStatus(ProviderState.NotSignedIn, "未登录", "Codex 尚未登录，请运行 codex 登录 ChatGPT 订阅账号。", new CodexAccountInfo(), nowUtc, logonSessionId);
        }

        if (!string.IsNullOrWhiteSpace(exchange.RateLimitsResultJson))
        {
            try
            {
                return ParseRateLimitsJson(exchange.RateLimitsResultJson, accountInfo, nowUtc, logonSessionId);
            }
            catch (JsonException ex)
            {
                return CreateStatus(ProviderState.Error, "解析失败", $"Codex 返回结构无法解析：{ProviderDiagnostics.SanitizeSummary(ex.Message)}", accountInfo, nowUtc, logonSessionId);
            }
        }

        var errorText = exchange.RateLimitsError ?? exchange.AccountError ?? exchange.TransportError;
        if (ProviderDiagnostics.LooksLikeAuthError(errorText))
        {
            return CreateStatus(ProviderState.NotSignedIn, "未登录", "Codex 登录状态已失效，请重新登录。", new CodexAccountInfo(), nowUtc, logonSessionId);
        }

        if (accountInfo.IsNonSubscriptionAuth)
        {
            return CreateStatus(ProviderState.Unavailable, "非订阅登录", $"当前 Codex 登录方式为 {accountInfo.AuthType}，不提供订阅额度窗口。", accountInfo, nowUtc, logonSessionId);
        }

        if (ProviderDiagnostics.LooksLikeRateLimit(errorText))
        {
            var retryAfter = ProviderDiagnostics.TryExtractRetryAfter(errorText, nowUtc) ?? nowUtc.AddMinutes(5);
            return CreateStatus(
                ProviderState.RateLimited,
                "已限流",
                $"Codex 查询触发限流：{ProviderDiagnostics.SanitizeSummary(errorText)}",
                accountInfo,
                nowUtc,
                logonSessionId,
                retryAfter);
        }

        if (exchange.TimedOut)
        {
            return CreateStatus(ProviderState.Error, "查询超时", "Codex app-server 响应超时。", accountInfo, nowUtc, logonSessionId);
        }

        var summary = ProviderDiagnostics.SanitizeSummary(errorText);
        var detail = string.IsNullOrEmpty(summary) ? "未能读取 Codex 额度。" : summary;
        return CreateStatus(ProviderState.Error, "查询失败", detail, accountInfo, nowUtc, logonSessionId);
    }

    public static ProviderSnapshot ParseRateLimitsJson(
        string rateLimitsResultJson,
        CodexAccountInfo? accountInfo = null,
        DateTimeOffset? capturedAtUtc = null,
        string? logonSessionId = null)
    {
        var now = (capturedAtUtc ?? DateTimeOffset.UtcNow).ToUniversalTime();
        var acct = accountInfo ?? new CodexAccountInfo();

        using var doc = JsonDocument.Parse(rateLimitsResultJson);
        var root = doc.RootElement;

        var responseAccountId = TryGetString(root, "accountId");
        var accountKey = ComputeAccountKey(acct, responseAccountId);
        var isAccountConfirmed = !string.IsNullOrEmpty(accountKey);
        var ordinaryUsageAllowed = TryGetBool(root, "ordinaryUsageAllowed");

        JsonElement? selectedBucket = null;
        string? planLabel = acct.PlanType;
        var extraGroups = new List<QuotaGroupSnapshot>();

        if (root.TryGetProperty("rateLimitsByLimitId", out var byLimitId) && byLimitId.ValueKind == JsonValueKind.Object)
        {
            JsonElement? codexMatch = null;
            foreach (var prop in byLimitId.EnumerateObject())
            {
                if (prop.Value.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                var innerLimitId = TryGetString(prop.Value, "limitId");
                if (prop.Name.Equals("codex", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(innerLimitId, "codex", StringComparison.OrdinalIgnoreCase))
                {
                    codexMatch = prop.Value;
                    break;
                }
            }

            if (codexMatch.HasValue)
            {
                selectedBucket = codexMatch.Value;
            }
        }

        if (!selectedBucket.HasValue && root.TryGetProperty("rateLimits", out var legacyBucket) && legacyBucket.ValueKind == JsonValueKind.Object)
        {
            selectedBucket = legacyBucket;
        }

        var groups = new List<QuotaGroupSnapshot>();
        string? reachedType = null;

        if (selectedBucket.HasValue)
        {
            planLabel ??= TryGetString(selectedBucket.Value, "planType");
            reachedType = TryGetString(selectedBucket.Value, "rateLimitReachedType");
            var windows = ParseBucketWindows(selectedBucket.Value);
            groups.Add(new QuotaGroupSnapshot
            {
                Id = TryGetString(selectedBucket.Value, "limitId") ?? "codex",
                Name = null,
                Windows = windows
            });
        }
        else if (root.TryGetProperty("rateLimitsByLimitId", out var fallbackMap) && fallbackMap.ValueKind == JsonValueKind.Object)
        {
            foreach (var prop in fallbackMap.EnumerateObject())
            {
                if (prop.Value.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                var windows = ParseBucketWindows(prop.Value);
                if (windows.Count == 0)
                {
                    continue;
                }

                planLabel ??= TryGetString(prop.Value, "planType");
                extraGroups.Add(new QuotaGroupSnapshot
                {
                    Id = prop.Name,
                    Name = TryGetString(prop.Value, "limitName") ?? prop.Name,
                    Windows = windows
                });
            }

            groups.AddRange(extraGroups);
        }

        var hasData = groups.Any(g => g.Windows.Count > 0);
        string? detail = null;
        if (ordinaryUsageAllowed == false)
        {
            detail = string.IsNullOrWhiteSpace(reachedType)
                ? "服务端标记当前常规订阅额度已受限。"
                : $"服务端标记当前常规订阅额度已受限（{reachedType}）。";
        }
        else if (!hasData)
        {
            detail = "Codex 未返回可用额度窗口。";
        }

        return new ProviderSnapshot
        {
            Service = ServiceId.Codex,
            DisplayName = "Codex",
            SourceLabel = DefaultSource,
            State = ProviderState.Ok,
            IsPassiveEventSource = false,
            IsStale = false,
            StatusBadge = hasData ? null : "无窗口",
            DetailMessage = detail,
            AccountKey = accountKey,
            IsAccountConfirmed = isAccountConfirmed,
            LogonSessionId = logonSessionId,
            PlanLabel = FormatPlan(planLabel),
            CapturedAtUtc = now,
            LastAttemptAtUtc = now,
            Groups = groups
        };
    }

    private static List<QuotaWindowSnapshot> ParseBucketWindows(JsonElement bucket)
    {
        var windows = new List<QuotaWindowSnapshot>();
        foreach (var slotName in new[] { "primary", "secondary" })
        {
            if (!bucket.TryGetProperty(slotName, out var slot) || slot.ValueKind != JsonValueKind.Object)
            {
                continue;
            }

            var window = ParseWindow(slot, slotName);
            if (window is not null)
            {
                windows.Add(window);
            }
        }

        return windows;
    }

    private static QuotaWindowSnapshot? ParseWindow(JsonElement slot, string slotName)
    {
        var usedPercent = TryGetDouble(slot, "usedPercent", "used_percent", "usedPercentage", "used_percentage");
        var remainingPercent = TryGetDouble(slot, "remainingPercent", "remaining_percent", "remainingPercentage", "remaining_percentage");
        if (!usedPercent.HasValue && !remainingPercent.HasValue)
        {
            return null;
        }

        var resolvedRemaining = remainingPercent.HasValue
            ? QuotaMath.RemainingFromRemainingPercent(remainingPercent.Value)
            : QuotaMath.RemainingFromUsedPercent(usedPercent!.Value);

        var durationMins = TryGetInt64(slot, "windowDurationMins", "window_duration_mins", "durationMinutes", "duration_minutes");
        if (!durationMins.HasValue)
        {
            var seconds = TryGetInt64(slot, "windowDurationSecs", "window_duration_secs", "limit_window_seconds");
            if (seconds is > 0)
            {
                durationMins = (long)Math.Round(seconds.Value / 60.0, MidpointRounding.AwayFromZero);
            }
        }

        // Strict rule: classify strictly by returned duration, never assume primary is 5h.
        var kind = durationMins is > 0
            ? QuotaMath.ClassifyDurationMinutes(durationMins)
            : QuotaWindowKind.Custom;
        var customLabel = kind == QuotaWindowKind.Custom
            ? (durationMins is > 0 ? QuotaMath.FormatDurationPeriod(durationMins, null) : "未标明周期")
            : null;

        DateTimeOffset? resetsAt = null;
        if (slot.TryGetProperty("resetsAt", out var resetEl) || slot.TryGetProperty("resets_at", out resetEl))
        {
            resetsAt = resetEl.ValueKind switch
            {
                JsonValueKind.Number when resetEl.TryGetInt64(out var unix) => QuotaMath.ParseUnixTimestamp(unix),
                JsonValueKind.Number when resetEl.TryGetDouble(out var unixDouble) => QuotaMath.ParseUnixTimestampDouble(unixDouble),
                JsonValueKind.String => QuotaMath.ParseIsoOrUnixString(resetEl.GetString()),
                _ => null
            };
        }

        var isExhausted = usedPercent.HasValue ? usedPercent.Value >= 100.0 : resolvedRemaining <= 0.0;

        return new QuotaWindowSnapshot
        {
            WindowKind = kind,
            DurationMinutes = durationMins is > 0 ? durationMins : null,
            CustomLabel = customLabel,
            ValueKind = QuotaValueKind.Percentage,
            RemainingPercent = resolvedRemaining,
            ResetsAtUtc = resetsAt,
            IsExhausted = isExhausted,
            RawId = slotName
        };
    }

    public sealed record CodexAccountInfo(
        string? AuthType = null,
        string? StableId = null,
        string? Email = null,
        string? PlanType = null,
        bool ExplicitlySignedOut = false)
    {
        public bool IsNonSubscriptionAuth => !string.IsNullOrWhiteSpace(AuthType)
            && !AuthType.Equals("chatgpt", StringComparison.OrdinalIgnoreCase);
    }

    public static CodexAccountInfo ParseAccountInfo(string? accountResultJson)
    {
        if (string.IsNullOrWhiteSpace(accountResultJson))
        {
            return new CodexAccountInfo();
        }

        try
        {
            using var doc = JsonDocument.Parse(accountResultJson);
            var root = doc.RootElement;
            var requiresAuth = TryGetBool(root, "requiresOpenaiAuth") == true;
            var rootAccountId = TryGetString(root, "accountId");
            var userId = TryGetString(root, "userId");
            string? workspaceAccountId = null;
            if (root.TryGetProperty("workspaceRouting", out var wr) && wr.ValueKind == JsonValueKind.Object)
            {
                workspaceAccountId = TryGetString(wr, "chatgptAccountId");
            }

            if (!root.TryGetProperty("account", out var account) || account.ValueKind != JsonValueKind.Object)
            {
                return new CodexAccountInfo(ExplicitlySignedOut: requiresAuth);
            }

            var type = TryGetString(account, "type");
            var accountId = TryGetString(account, "accountId") ?? TryGetString(account, "id") ?? TryGetString(account, "userId");
            var email = TryGetString(account, "email");
            var planType = TryGetString(account, "planType");
            return new CodexAccountInfo(type, workspaceAccountId ?? rootAccountId ?? accountId ?? userId, email, planType, ExplicitlySignedOut: false);
        }
        catch (JsonException)
        {
            return new CodexAccountInfo();
        }
    }

    private static ProviderSnapshot CreateStatus(
        ProviderState state,
        string badge,
        string detail,
        CodexAccountInfo accountInfo,
        DateTimeOffset nowUtc,
        string? logonSessionId,
        DateTimeOffset? retryAfterUtc = null)
    {
        var accountKey = state == ProviderState.NotSignedIn
            ? null
            : ComputeAccountKey(accountInfo);

        return new ProviderSnapshot
        {
            Service = ServiceId.Codex,
            DisplayName = "Codex",
            SourceLabel = DefaultSource,
            State = state,
            IsPassiveEventSource = false,
            IsStale = false,
            StatusBadge = badge,
            DetailMessage = detail,
            AccountKey = accountKey,
            IsAccountConfirmed = !string.IsNullOrEmpty(accountKey),
            LogonSessionId = logonSessionId,
            PlanLabel = FormatPlan(accountInfo.PlanType),
            CapturedAtUtc = null,
            LastAttemptAtUtc = nowUtc,
            RetryAfterUtc = retryAfterUtc,
            Groups = []
        };
    }

    private static string? FormatPlan(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw) || raw.Equals("unknown", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        return raw.Trim();
    }

    // Derive identity from account/read consistently so rate-limit failures (e.g. 502) match the same account;
    // only fall back to rateLimits.accountId when account/read provides no identity fields.
    private static string? ComputeAccountKey(CodexAccountInfo acct, string? responseAccountId = null) =>
        AccountFingerprint.ComputeScoped("codex", acct.StableId, acct.Email)
        ?? AccountFingerprint.ComputeScoped("codex", responseAccountId);

    private static string? TryGetString(JsonElement obj, string name)
    {
        if (obj.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.String)
        {
            var value = el.GetString();
            if (!string.IsNullOrWhiteSpace(value))
            {
                return value;
            }
        }

        return null;
    }

    private static bool? TryGetBool(JsonElement obj, string name) =>
        obj.TryGetProperty(name, out var el) && (el.ValueKind == JsonValueKind.True || el.ValueKind == JsonValueKind.False)
            ? el.GetBoolean()
            : null;

    private static double? TryGetDouble(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            if (obj.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out var value))
            {
                return value;
            }
        }

        return null;
    }

    private static long? TryGetInt64(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            if (obj.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.Number)
            {
                if (el.TryGetInt64(out var value))
                {
                    return value;
                }

                if (el.TryGetDouble(out var dbl))
                {
                    return (long)Math.Round(dbl, MidpointRounding.AwayFromZero);
                }
            }
        }

        return null;
    }
}

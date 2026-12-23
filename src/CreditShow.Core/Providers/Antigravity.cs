using System.Globalization;
using System.Text.Json;

namespace CreditShow.Core.Providers;

public sealed class AntigravityProvider : IQuotaProvider
{
    public const string DefaultSource = "agy usage --json";
    public const string WindowsInstallCommand = "irm https://antigravity.google/cli/install.ps1 | iex";
    public const string MacOsInstallCommand = "curl -fsSL https://antigravity.google/cli/install.sh | bash";
    public static string CurrentPlatformInstallCommand => OperatingSystem.IsMacOS() ? MacOsInstallCommand : WindowsInstallCommand;
    public const string OfficialInstallDocsUrl = "https://antigravity.google/docs/getting-started?tab=cli#setup";
    private readonly IProcessRunner _processRunner;
    private readonly string? _overrideExecutablePath;
    private readonly TimeSpan _timeout;
    private readonly Func<string> _logonSessionProvider;
    private readonly Func<bool> _desktopAppDetector;

    public AntigravityProvider(
        IProcessRunner? processRunner = null,
        string? overrideExecutablePath = null,
        TimeSpan? timeout = null,
        Func<string>? logonSessionProvider = null,
        Func<bool>? desktopAppDetector = null)
    {
        // The CLI's separate updater can open a terminal even when the quota query is hidden.
        _processRunner = processRunner ?? new SystemProcessRunner(
            psi => psi.Environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true");
        _overrideExecutablePath = overrideExecutablePath;
        _timeout = timeout ?? TimeSpan.FromSeconds(25);
        _logonSessionProvider = logonSessionProvider ?? AccountFingerprint.GetCurrentLogonSessionId;
        _desktopAppDetector = desktopAppDetector ?? ExecutableLocator.IsAntigravityDesktopAppInstalled;
    }

    public ServiceId Service => ServiceId.Antigravity;
    public string DisplayName => "Antigravity";
    public string SourceLabel => DefaultSource;
    public bool IsPassiveEventSource => false;

    public async Task<ProviderSnapshot> FetchAsync(DateTimeOffset nowUtc, CancellationToken cancellationToken)
    {
        var executable = ExecutableLocator.FindAgyExecutable(_overrideExecutablePath);
        if (executable is null)
        {
            return CreateMissingCliStatus(nowUtc, _logonSessionProvider(), _desktopAppDetector());
        }

        var result = await _processRunner.RunAsync(executable, ["usage", "--json"], _timeout, cancellationToken).ConfigureAwait(false);
        return ParseProcessResult(result, nowUtc, _logonSessionProvider(), _desktopAppDetector());
    }

    public static ProviderSnapshot ParseProcessResult(
        ProcessRunResult result,
        DateTimeOffset nowUtc,
        string? logonSessionId = null,
        bool? desktopAppInstalled = null)
    {
        if (result.NotFound)
        {
            return CreateMissingCliStatus(nowUtc, logonSessionId, desktopAppInstalled ?? false);
        }

        var combinedError = string.IsNullOrWhiteSpace(result.StdErr) ? result.StdOut : result.StdErr;
        if (result.TimedOut)
        {
            return CreateStatus(ProviderState.Error, "查询超时", "agy usage --json 响应超时。", nowUtc, logonSessionId);
        }

        var jsonSlice = ExtractJsonObject(result.StdOut);
        if (jsonSlice is not null)
        {
            try
            {
                return ParseUsageJson(jsonSlice, nowUtc, logonSessionId);
            }
            catch (JsonException ex)
            {
                if (result.ExitCode == 0)
                {
                    return CreateStatus(ProviderState.Error, "解析失败", $"agy usage 输出无法解析：{ProviderDiagnostics.SanitizeSummary(ex.Message)}", nowUtc, logonSessionId);
                }
            }
        }

        return ClassifyFailure(combinedError ?? result.StartError, nowUtc, logonSessionId);
    }

    public static ProviderSnapshot ParseUsageJson(string json, DateTimeOffset capturedAtUtc, string? logonSessionId = null)
    {
        var now = capturedAtUtc.ToUniversalTime();
        using var doc = JsonDocument.Parse(json);
        var root = doc.RootElement;

        var status = TryGetString(root, "status");
        var topError = ExtractErrorMessage(root);
        if ((!string.IsNullOrWhiteSpace(status) && !status.Equals("SUCCESS", StringComparison.OrdinalIgnoreCase) && !status.Equals("OK", StringComparison.OrdinalIgnoreCase))
            || !string.IsNullOrWhiteSpace(topError))
        {
            var errMsg = topError ?? TryGetString(root, "response") ?? $"agy usage 返回状态 {status}";
            return ClassifyFailure(errMsg, now, logonSessionId);
        }

        var payload = root;
        if (root.TryGetProperty("command", out var cmd) && cmd.ValueKind == JsonValueKind.Object
            && cmd.TryGetProperty("data", out var cmdData) && cmdData.ValueKind == JsonValueKind.Object)
        {
            payload = cmdData;
        }
        else if (root.TryGetProperty("data", out var dataObj) && dataObj.ValueKind == JsonValueKind.Object)
        {
            payload = dataObj;
        }

        var accountKey = ExtractAccountKey(root, payload);
        var isAccountConfirmed = !string.IsNullOrEmpty(accountKey);
        var planLabel = TryGetString(payload, "plan", "plan_name", "planType", "tier")
            ?? TryGetString(root, "plan", "plan_name", "tier");
        if (string.Equals(planLabel?.Trim(), "unknown", StringComparison.OrdinalIgnoreCase))
        {
            planLabel = null;
        }

        var groups = new List<QuotaGroupSnapshot>();
        if (TryGetArray(payload, out var groupsEl, "groups", "model_groups", "modelGroups"))
        {
            groups.AddRange(ParseGroupsArray(groupsEl));
        }
        else if (TryGetArray(payload, out var modelsEl, "models", "quotas"))
        {
            groups.AddRange(ParseFlatModelsArray(modelsEl));
        }
        else if (TryGetArray(payload, out var bucketsEl, "buckets", "windows", "limits"))
        {
            var windows = DeduplicateWindows(ParseBucketsArray(bucketsEl));
            if (windows.Count > 0)
            {
                groups.Add(new QuotaGroupSnapshot
                {
                    Id = "default",
                    Name = null,
                    Windows = windows
                });
            }
        }

        groups = DeduplicateSharedGroups(groups);
        var hasData = groups.Any(g => g.Windows.Count > 0);
        return new ProviderSnapshot
        {
            Service = ServiceId.Antigravity,
            DisplayName = "Antigravity",
            SourceLabel = DefaultSource,
            State = ProviderState.Ok,
            IsPassiveEventSource = false,
            IsStale = false,
            StatusBadge = hasData ? null : "无窗口",
            DetailMessage = hasData ? null : "agy usage --json 未返回额度分组。",
            AccountKey = accountKey,
            IsAccountConfirmed = isAccountConfirmed,
            LogonSessionId = logonSessionId,
            PlanLabel = planLabel,
            CapturedAtUtc = now,
            LastAttemptAtUtc = now,
            Groups = groups
        };
    }

    private static List<QuotaGroupSnapshot> ParseGroupsArray(JsonElement groupsEl)
    {
        var list = new List<QuotaGroupSnapshot>();
        var index = 0;
        foreach (var groupEl in groupsEl.EnumerateArray())
        {
            index++;
            if (groupEl.ValueKind != JsonValueKind.Object)
            {
                continue;
            }

            var name = TryGetString(groupEl, "name", "display_name", "displayName", "label", "title", "id")
                ?? $"模型组 {index}";
            var id = TryGetString(groupEl, "id", "group_id", "groupId", "pool_id", "poolId") ?? name;
            var description = TryGetString(groupEl, "description");
            if (string.IsNullOrWhiteSpace(description) && TryGetArray(groupEl, out var memberModels, "models"))
            {
                var modelNames = memberModels.EnumerateArray()
                    .Select(m => m.ValueKind == JsonValueKind.String ? m.GetString() : TryGetString(m, "name", "display_name", "id"))
                    .Where(s => !string.IsNullOrWhiteSpace(s))
                    .ToArray();
                if (modelNames.Length > 0)
                {
                    description = string.Join("、", modelNames);
                }
            }

            var windows = new List<QuotaWindowSnapshot>();
            if (TryGetArray(groupEl, out var bucketsEl, "buckets", "windows", "limits", "quotas"))
            {
                windows.AddRange(ParseBucketsArray(bucketsEl));
            }
            else
            {
                var single = ParseBucketObject(groupEl, id);
                if (single is not null)
                {
                    windows.Add(single);
                }
            }

            windows = DeduplicateWindows(windows);
            if (windows.Count == 0)
            {
                continue;
            }

            list.Add(new QuotaGroupSnapshot
            {
                Id = id,
                Name = name.Trim(),
                Description = string.IsNullOrWhiteSpace(description) ? null : description.Trim(),
                Windows = windows
            });
        }

        return list;
    }

    private static List<QuotaGroupSnapshot> ParseFlatModelsArray(JsonElement modelsEl)
    {
        var grouped = new Dictionary<string, (string Name, List<string> Models, List<QuotaWindowSnapshot> Windows)>(StringComparer.OrdinalIgnoreCase);
        var order = new List<string>();
        var idx = 0;

        foreach (var item in modelsEl.EnumerateArray())
        {
            idx++;
            if (item.ValueKind != JsonValueKind.Object)
            {
                continue;
            }

            var modelName = TryGetString(item, "display_name", "displayName", "name", "model", "id") ?? $"模型 {idx}";
            var poolKey = TryGetString(item, "pool_id", "poolId", "quota_id", "quotaId", "group_id", "groupId", "shared_pool");
            var groupName = TryGetString(item, "group_name", "groupName", "group");

            var windows = new List<QuotaWindowSnapshot>();
            if (TryGetArray(item, out var bucketsEl, "buckets", "windows", "limits"))
            {
                windows.AddRange(ParseBucketsArray(bucketsEl));
            }
            else
            {
                var single = ParseBucketObject(item, modelName);
                if (single is not null)
                {
                    windows.Add(single);
                }
            }

            windows = DeduplicateWindows(windows);
            if (windows.Count == 0)
            {
                continue;
            }

            var key = poolKey ?? groupName ?? $"model:{modelName}";
            if (!grouped.TryGetValue(key, out var entry))
            {
                entry = (groupName ?? modelName, new List<string>(), new List<QuotaWindowSnapshot>());
                grouped[key] = entry;
                order.Add(key);
            }

            if (!entry.Models.Contains(modelName, StringComparer.OrdinalIgnoreCase))
            {
                entry.Models.Add(modelName);
            }

            entry.Windows.AddRange(windows);
        }

        var result = new List<QuotaGroupSnapshot>();
        foreach (var key in order)
        {
            var entry = grouped[key];
            var displayName = entry.Name;
            string? desc = entry.Models.Count > 1 ? string.Join("、", entry.Models) : null;
            if (entry.Models.Count > 1 && entry.Name.Equals(entry.Models[0], StringComparison.OrdinalIgnoreCase))
            {
                displayName = string.Join(" / ", entry.Models);
            }

            result.Add(new QuotaGroupSnapshot
            {
                Id = key,
                Name = displayName,
                Description = desc,
                Windows = DeduplicateWindows(entry.Windows)
            });
        }

        return result;
    }

    private static List<QuotaWindowSnapshot> ParseBucketsArray(JsonElement bucketsEl)
    {
        var list = new List<QuotaWindowSnapshot>();
        var idx = 0;
        foreach (var bucketEl in bucketsEl.EnumerateArray())
        {
            idx++;
            if (bucketEl.ValueKind != JsonValueKind.Object)
            {
                continue;
            }

            var window = ParseBucketObject(bucketEl, $"bucket-{idx}");
            if (window is not null)
            {
                list.Add(window);
            }
        }

        return list;
    }

    private static QuotaWindowSnapshot? ParseBucketObject(JsonElement el, string fallbackId)
    {
        var rawId = TryGetString(el, "pool_id", "poolId", "shared_limit_id", "sharedLimitId", "quota_id", "quotaId", "id") ?? fallbackId;
        var windowToken = TryGetString(el, "window", "period", "interval", "cycle");
        var name = TryGetString(el, "name", "display_name", "displayName", "label");
        var explicitMins = TryGetInt64(el, "window_duration_mins", "windowDurationMins", "duration_minutes", "durationMinutes");
        if (!explicitMins.HasValue)
        {
            var secs = TryGetInt64(el, "window_seconds", "windowSeconds", "duration_seconds", "durationSeconds");
            if (secs is > 0)
            {
                explicitMins = (long)Math.Round(secs.Value / 60.0, MidpointRounding.AwayFromZero);
            }
        }

        var kind = QuotaMath.ClassifyWindowDescriptor(explicitMins, windowToken, $"{rawId} {name}", out var durationMins, out var customLabel);
        var resetsAt = TryGetTimestamp(el, "reset_time", "resetTime", "resets_at", "resetsAt", "refresh_time", "refreshTime");

        var remainingFraction = TryGetDouble(el, "remaining_fraction", "remainingFraction");
        var usedFraction = TryGetDouble(el, "used_fraction", "usedFraction");
        var remainingPercent = TryGetDouble(el, "remaining_percent", "remainingPercent", "remaining_percentage", "remainingPercentage");
        var usedPercent = TryGetDouble(el, "used_percent", "usedPercent", "used_percentage", "usedPercentage");

        if (remainingFraction.HasValue || usedFraction.HasValue || remainingPercent.HasValue || usedPercent.HasValue)
        {
            double pct;
            bool exhausted;
            if (remainingFraction.HasValue)
            {
                pct = QuotaMath.RemainingFromFraction(remainingFraction.Value);
                exhausted = remainingFraction.Value <= 0.0;
            }
            else if (usedFraction.HasValue)
            {
                pct = QuotaMath.RemainingFromUsedFraction(usedFraction.Value);
                exhausted = usedFraction.Value >= 1.0;
            }
            else if (remainingPercent.HasValue)
            {
                pct = QuotaMath.RemainingFromRemainingPercent(remainingPercent.Value);
                exhausted = remainingPercent.Value <= 0.0;
            }
            else
            {
                pct = QuotaMath.RemainingFromUsedPercent(usedPercent!.Value);
                exhausted = usedPercent.Value >= 100.0;
            }

            return new QuotaWindowSnapshot
            {
                WindowKind = kind,
                DurationMinutes = durationMins,
                CustomLabel = customLabel,
                ValueKind = QuotaValueKind.Percentage,
                RemainingPercent = pct,
                ResetsAtUtc = resetsAt,
                IsExhausted = exhausted,
                RawId = rawId
            };
        }

        var unit = TryGetString(el, "unit");
        var remainingCount = TryGetInt64(el, "remaining_count", "remainingCount", "remaining_requests", "remainingRequests", "remaining_messages", "remainingMessages", "remaining");
        var totalCount = TryGetInt64(el, "total_count", "totalCount", "limit", "max", "total", "quota");
        var usedCount = TryGetInt64(el, "used_count", "usedCount", "used_requests", "usedRequests", "used");

        if (string.Equals(unit, "percent", StringComparison.OrdinalIgnoreCase) || unit == "%")
        {
            var remainingNum = TryGetDouble(el, "remaining");
            var usedNum = TryGetDouble(el, "used");
            if (remainingNum.HasValue || usedNum.HasValue)
            {
                var pct = remainingNum.HasValue
                    ? QuotaMath.RemainingFromRemainingPercent(remainingNum.Value)
                    : QuotaMath.RemainingFromUsedPercent(usedNum!.Value);
                return new QuotaWindowSnapshot
                {
                    WindowKind = kind,
                    DurationMinutes = durationMins,
                    CustomLabel = customLabel,
                    ValueKind = QuotaValueKind.Percentage,
                    RemainingPercent = pct,
                    ResetsAtUtc = resetsAt,
                    IsExhausted = pct <= 0.0,
                    RawId = rawId
                };
            }
        }

        if (!remainingCount.HasValue && totalCount.HasValue && usedCount.HasValue)
        {
            remainingCount = Math.Max(0L, totalCount.Value - usedCount.Value);
        }

        if (remainingCount.HasValue)
        {
            var clamped = Math.Max(0L, remainingCount.Value);
            return new QuotaWindowSnapshot
            {
                WindowKind = kind,
                DurationMinutes = durationMins,
                CustomLabel = customLabel,
                ValueKind = QuotaValueKind.Count,
                RemainingCount = clamped,
                TotalCount = totalCount is > 0 ? totalCount : null,
                CountUnit = unit,
                ResetsAtUtc = resetsAt,
                IsExhausted = clamped == 0,
                RawId = rawId
            };
        }

        var exhaustedFlag = TryGetBool(el, "exhausted", "is_exhausted", "depleted");
        if (exhaustedFlag == true)
        {
            return new QuotaWindowSnapshot
            {
                WindowKind = kind,
                DurationMinutes = durationMins,
                CustomLabel = customLabel,
                ValueKind = QuotaValueKind.Percentage,
                RemainingPercent = 0,
                ResetsAtUtc = resetsAt,
                IsExhausted = true,
                RawId = rawId
            };
        }

        return null;
    }

    private static List<QuotaWindowSnapshot> DeduplicateWindows(IEnumerable<QuotaWindowSnapshot> windows)
    {
        var seenIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var seenSignatures = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var deduped = new List<QuotaWindowSnapshot>();

        foreach (var w in windows)
        {
            if (!string.IsNullOrWhiteSpace(w.RawId) && !w.RawId.StartsWith("bucket-", StringComparison.Ordinal) && !seenIds.Add(w.RawId))
            {
                continue;
            }

            var sig = BuildWindowSignature(w);
            if (!seenSignatures.Add(sig))
            {
                continue;
            }

            deduped.Add(w);
        }

        return deduped;
    }

    // The same group name can describe independent pools. Keep display identity aligned with deduplication.
    public static string GetPoolKey(QuotaGroupSnapshot group)
    {
        var explicitIds = group.Windows.Count > 0 && group.Windows.All(w => !string.IsNullOrWhiteSpace(w.RawId) && !w.RawId.StartsWith("bucket-", StringComparison.Ordinal));
        return explicitIds
            ? "buckets:" + string.Join('|', group.Windows.Select(w => w.RawId!).OrderBy(static s => s, StringComparer.OrdinalIgnoreCase))
            : $"id:{group.Id}";
    }

    private static List<QuotaGroupSnapshot> DeduplicateSharedGroups(List<QuotaGroupSnapshot> groups)
    {
        var byKey = new Dictionary<string, QuotaGroupSnapshot>(StringComparer.OrdinalIgnoreCase);
        var ordered = new List<string>();

        foreach (var g in groups)
        {
            var key = GetPoolKey(g);

            if (!byKey.TryGetValue(key, out var existing))
            {
                byKey[key] = g;
                ordered.Add(key);
            }
            else if (!string.IsNullOrWhiteSpace(g.Name) && !string.Equals(existing.Name, g.Name, StringComparison.OrdinalIgnoreCase))
            {
                var mergedName = string.IsNullOrWhiteSpace(existing.Name) ? g.Name : $"{existing.Name} / {g.Name}";
                byKey[key] = existing with
                {
                    Name = mergedName,
                    Windows = DeduplicateWindows(existing.Windows.Concat(g.Windows))
                };
            }
        }

        return ordered.Select(k => byKey[k]).ToList();
    }

    private static string BuildWindowSignature(QuotaWindowSnapshot w)
    {
        var val = w.ValueKind == QuotaValueKind.Percentage
            ? (w.RemainingPercent?.ToString("F2", CultureInfo.InvariantCulture) ?? "null")
            : $"{w.RemainingCount?.ToString(CultureInfo.InvariantCulture) ?? "null"}/{w.TotalCount?.ToString(CultureInfo.InvariantCulture) ?? "null"}/{QuotaMath.NormalizeCountUnit(w.CountUnit)}";
        var reset = w.ResetsAtUtc?.ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture) ?? "none";
        return $"{w.WindowKind}|{w.DurationMinutes?.ToString(CultureInfo.InvariantCulture) ?? "none"}|{w.CustomLabel ?? ""}|{w.ValueKind}|{val}|{reset}";
    }

    private static ProviderSnapshot ClassifyFailure(string? rawError, DateTimeOffset nowUtc, string? logonSessionId)
    {
        var summary = ProviderDiagnostics.SanitizeSummary(rawError);
        var lower = summary.ToLowerInvariant();
        if (ProviderDiagnostics.LooksLikeAuthError(summary))
        {
            return CreateStatus(ProviderState.NotSignedIn, "未登录", "Antigravity CLI 尚未登录，请在终端运行 agy 完成登录。", nowUtc, logonSessionId);
        }

        if (lower.Contains("api key") || lower.Contains("apikey"))
        {
            return CreateStatus(ProviderState.Unavailable, "不适用", "Gemini API Key 登录不支持 agy usage 订阅额度查询。", nowUtc, logonSessionId);
        }

        if (ProviderDiagnostics.LooksLikeRateLimit(summary))
        {
            var retryAfter = ProviderDiagnostics.TryExtractRetryAfter(summary, nowUtc) ?? nowUtc.AddMinutes(5);
            return CreateStatus(ProviderState.RateLimited, "已限流", string.IsNullOrEmpty(summary) ? "Antigravity 查询触发限流。" : summary, nowUtc, logonSessionId, retryAfter);
        }

        return CreateStatus(ProviderState.Error, "查询失败", string.IsNullOrEmpty(summary) ? "未能读取 Antigravity 额度。" : summary, nowUtc, logonSessionId);
    }

    private static ProviderSnapshot CreateMissingCliStatus(DateTimeOffset nowUtc, string? logonSessionId, bool desktopAppInstalled)
    {
        var detail = desktopAppInstalled
            ? "桌面端未内置额度接口，请补装 agy CLI（与 App 共享登录与额度）。"
            : "未找到 agy CLI，安装后即可读取 Antigravity 额度。";
        return CreateStatus(ProviderState.Unavailable, "未安装", detail, nowUtc, logonSessionId);
    }

    private static ProviderSnapshot CreateStatus(
        ProviderState state,
        string badge,
        string detail,
        DateTimeOffset nowUtc,
        string? logonSessionId,
        DateTimeOffset? retryAfterUtc = null) => new()
        {
            Service = ServiceId.Antigravity,
            DisplayName = "Antigravity",
            SourceLabel = DefaultSource,
            State = state,
            IsPassiveEventSource = false,
            IsStale = false,
            StatusBadge = badge,
            DetailMessage = detail,
            AccountKey = null,
            IsAccountConfirmed = false,
            LogonSessionId = logonSessionId,
            CapturedAtUtc = null,
            LastAttemptAtUtc = nowUtc,
            RetryAfterUtc = retryAfterUtc,
            Groups = []
        };

    private static string? ExtractAccountKey(JsonElement root, JsonElement payload)
    {
        var candidates = new List<string?>
        {
            TryGetString(payload, "account_id", "accountId", "user_id", "userId", "email"),
            TryGetString(root, "account_id", "accountId", "user_id", "userId", "email")
        };

        foreach (var container in new[] { payload, root })
        {
            if (container.TryGetProperty("account", out var acct) && acct.ValueKind == JsonValueKind.Object)
            {
                candidates.Add(TryGetString(acct, "id", "account_id", "user_id", "email"));
            }
        }

        var nonEmpty = candidates.Where(static s => !string.IsNullOrWhiteSpace(s)).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        return nonEmpty.Length == 0 ? null : AccountFingerprint.Compute(["antigravity", .. nonEmpty]);
    }

    private static string? ExtractErrorMessage(JsonElement root)
    {
        if (!root.TryGetProperty("error", out var err) || err.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined)
        {
            return null;
        }

        return err.ValueKind switch
        {
            JsonValueKind.String => err.GetString(),
            JsonValueKind.Object => TryGetString(err, "message", "detail", "error") ?? err.GetRawText(),
            _ => err.GetRawText()
        };
    }

    private static string? ExtractJsonObject(string? stdout)
    {
        if (string.IsNullOrWhiteSpace(stdout))
        {
            return null;
        }

        var start = stdout.IndexOf('{');
        var end = stdout.LastIndexOf('}');
        if (start < 0 || end <= start)
        {
            return null;
        }

        return stdout[start..(end + 1)];
    }

    private static bool TryGetArray(JsonElement obj, out JsonElement array, params string[] names)
    {
        foreach (var name in names)
        {
            if (obj.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.Array)
            {
                array = el;
                return true;
            }
        }

        array = default;
        return false;
    }

    private static string? TryGetString(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            if (obj.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.String)
            {
                var value = el.GetString();
                if (!string.IsNullOrWhiteSpace(value))
                {
                    return value;
                }
            }
        }

        return null;
    }

    private static bool? TryGetBool(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            if (obj.TryGetProperty(name, out var el) && (el.ValueKind == JsonValueKind.True || el.ValueKind == JsonValueKind.False))
            {
                return el.GetBoolean();
            }
        }

        return null;
    }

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

    private static DateTimeOffset? TryGetTimestamp(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            if (!obj.TryGetProperty(name, out var el))
            {
                continue;
            }

            var parsed = el.ValueKind switch
            {
                JsonValueKind.String => QuotaMath.ParseIsoOrUnixString(el.GetString()),
                JsonValueKind.Number when el.TryGetInt64(out var unix) => QuotaMath.ParseUnixTimestamp(unix),
                JsonValueKind.Number when el.TryGetDouble(out var dbl) => QuotaMath.ParseUnixTimestampDouble(dbl),
                _ => null
            };

            if (parsed.HasValue)
            {
                return parsed;
            }
        }

        return null;
    }
}

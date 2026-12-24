using System.Globalization;
using System.Text.RegularExpressions;

namespace CreditShow.Core;

public enum ServiceId
{
    Codex = 0,
    Claude = 1,
    Antigravity = 2
}

public enum QuotaWindowKind
{
    FiveHour = 0,
    SevenDay = 1,
    Custom = 2
}

public enum QuotaValueKind
{
    Percentage = 0,
    Count = 1
}

public enum QuotaColorBand
{
    Normal = 0,
    Warning = 1,
    Low = 2
}

public enum ProviderState
{
    Loading = 0,
    Ok = 1,
    Stale = 2,
    NotSignedIn = 3,
    NotConfigured = 4,
    CustomEndpoint = 5,
    WaitingForSession = 6,
    NoRateLimitData = 7,
    Unavailable = 8,
    RateLimited = 9,
    Error = 10
}

public sealed record QuotaWindowSnapshot
{
    public QuotaWindowKind WindowKind { get; init; }
    public long? DurationMinutes { get; init; }
    public string? CustomLabel { get; init; }
    public QuotaValueKind ValueKind { get; init; } = QuotaValueKind.Percentage;
    public double? RemainingPercent { get; init; }
    public long? RemainingCount { get; init; }
    public long? TotalCount { get; init; }
    public string? CountUnit { get; init; }
    public DateTimeOffset? ResetsAtUtc { get; init; }
    public bool IsExhausted { get; init; }
    public string? RawId { get; init; }
}

public sealed record QuotaGroupSnapshot
{
    public string Id { get; init; } = "default";
    public string? Name { get; init; }
    public string? Description { get; init; }
    public IReadOnlyList<QuotaWindowSnapshot> Windows { get; init; } = [];
}

public sealed record ProviderSnapshot
{
    public ServiceId Service { get; init; }
    public string DisplayName { get; init; } = string.Empty;
    public string SourceLabel { get; init; } = string.Empty;
    public ProviderState State { get; init; } = ProviderState.Loading;
    public bool IsPassiveEventSource { get; init; }
    public bool IsStale { get; init; }
    public string? StatusBadge { get; init; }
    public string? DetailMessage { get; init; }
    public string? AccountKey { get; init; }
    public bool IsAccountConfirmed { get; init; }
    public string? LogonSessionId { get; init; }
    public string? PlanLabel { get; init; }
    public DateTimeOffset? CapturedAtUtc { get; init; }
    public DateTimeOffset? LastAttemptAtUtc { get; init; }
    public DateTimeOffset? RetryAfterUtc { get; init; }
    public IReadOnlyList<QuotaGroupSnapshot> Groups { get; init; } = [];

    public bool HasQuotaData => Groups.Any(g => g.Windows.Count > 0);
}

public sealed record FormattedQuotaCell(
    string Text,
    double? ProgressFraction,
    bool IsPendingReset,
    bool IsMissing,
    bool IsExhausted,
    bool IsLow,
    bool IsCritical);

public static partial class QuotaMath
{
    public const long FiveHourMinutes = 300;
    public const long SevenDayMinutes = 10080;

    private static readonly DateTimeOffset MinValidResetUtc = new(1971, 1, 1, 0, 0, 0, TimeSpan.Zero);

    [GeneratedRegex(@"^(?<num>\d+)\s*(?<unit>m|min|mins|minute|minutes|h|hr|hrs|hour|hours|d|day|days|w|wk|wks|week|weeks)$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex DurationTokenRegex();

    public static double RemainingFromUsedPercent(double usedPercent)
    {
        if (double.IsNaN(usedPercent) || double.IsInfinity(usedPercent))
        {
            return 0;
        }

        return Math.Clamp(100.0 - usedPercent, 0.0, 100.0);
    }

    public static double RemainingFromRemainingPercent(double remainingPercent)
    {
        if (double.IsNaN(remainingPercent) || double.IsInfinity(remainingPercent))
        {
            return 0;
        }

        return Math.Clamp(remainingPercent, 0.0, 100.0);
    }

    public static double RemainingFromFraction(double remainingFraction)
    {
        if (double.IsNaN(remainingFraction) || double.IsInfinity(remainingFraction))
        {
            return 0;
        }

        return Math.Clamp(remainingFraction * 100.0, 0.0, 100.0);
    }

    public static double RemainingFromUsedFraction(double usedFraction)
    {
        if (double.IsNaN(usedFraction) || double.IsInfinity(usedFraction))
        {
            return 0;
        }

        return Math.Clamp((1.0 - usedFraction) * 100.0, 0.0, 100.0);
    }

    public static QuotaColorBand ClassifyColorBand(double fraction)
    {
        if (!double.IsFinite(fraction))
        {
            return QuotaColorBand.Normal;
        }

        var pct = Math.Clamp(fraction, 0.0, 1.0) * 100.0;
        var rounded = (int)Math.Round(pct, 0, MidpointRounding.AwayFromZero);
        if (rounded >= 50)
        {
            return QuotaColorBand.Normal;
        }

        return rounded >= 25 ? QuotaColorBand.Warning : QuotaColorBand.Low;
    }

    public static QuotaWindowKind ClassifyDurationMinutes(long? minutes) => minutes switch
    {
        FiveHourMinutes => QuotaWindowKind.FiveHour,
        SevenDayMinutes => QuotaWindowKind.SevenDay,
        _ => QuotaWindowKind.Custom
    };

    public static QuotaWindowKind ClassifyWindowDescriptor(
        long? explicitMinutes,
        string? windowToken,
        string? idOrName,
        out long? durationMinutes,
        out string? customLabel)
    {
        if (explicitMinutes is > 0 and var mins)
        {
            durationMinutes = mins;
            var kind = ClassifyDurationMinutes(mins);
            customLabel = kind == QuotaWindowKind.Custom ? FormatDurationPeriod(mins, null) : null;
            return kind;
        }

        var normalized = (windowToken ?? string.Empty).Trim().ToLowerInvariant();
        if (TryMatchKnownWindow(normalized, out var matchedKind, out durationMinutes, out customLabel))
        {
            return matchedKind;
        }

        var fallback = (idOrName ?? string.Empty).Trim().ToLowerInvariant();
        if (fallback.Contains("five_hour") || fallback.Contains("five-hour") || fallback.Contains("five hour") || fallback.Contains("5h") || fallback.Contains("5_hour") || fallback.Contains("5-hour"))
        {
            durationMinutes = FiveHourMinutes;
            customLabel = null;
            return QuotaWindowKind.FiveHour;
        }

        if (fallback.Contains("seven_day") || fallback.Contains("seven-day") || fallback.Contains("seven day") || fallback.Contains("7d") || fallback.Contains("7_day") || fallback.Contains("7-day") || fallback.Contains("weekly"))
        {
            durationMinutes = SevenDayMinutes;
            customLabel = null;
            return QuotaWindowKind.SevenDay;
        }

        if (fallback.Contains("daily") || fallback.Contains("24h") || fallback.Contains("1d"))
        {
            durationMinutes = 1440;
            customLabel = "1 天";
            return QuotaWindowKind.Custom;
        }

        if (fallback.Contains("monthly") || fallback.Contains("30d"))
        {
            durationMinutes = 43200;
            customLabel = "30 天";
            return QuotaWindowKind.Custom;
        }

        durationMinutes = null;
        customLabel = !string.IsNullOrWhiteSpace(windowToken)
            ? windowToken.Trim()
            : (!string.IsNullOrWhiteSpace(idOrName) ? idOrName.Trim() : "未标明周期");
        return QuotaWindowKind.Custom;
    }

    private static bool TryMatchKnownWindow(
        string normalized,
        out QuotaWindowKind kind,
        out long? durationMinutes,
        out string? customLabel)
    {
        if (string.IsNullOrEmpty(normalized))
        {
            kind = QuotaWindowKind.Custom;
            durationMinutes = null;
            customLabel = null;
            return false;
        }

        switch (normalized)
        {
            case "5h":
            case "5hr":
            case "5hrs":
            case "5_hour":
            case "5-hour":
            case "5 hour":
            case "5 hours":
            case "five_hour":
            case "five-hour":
            case "five hour":
            case "session":
                kind = QuotaWindowKind.FiveHour;
                durationMinutes = FiveHourMinutes;
                customLabel = null;
                return true;
            case "7d":
            case "7_day":
            case "7-day":
            case "7 day":
            case "7 days":
            case "seven_day":
            case "seven-day":
            case "seven day":
            case "week":
            case "weekly":
            case "1w":
                kind = QuotaWindowKind.SevenDay;
                durationMinutes = SevenDayMinutes;
                customLabel = null;
                return true;
            case "day":
            case "daily":
            case "24h":
            case "1d":
                kind = QuotaWindowKind.Custom;
                durationMinutes = 1440;
                customLabel = "1 天";
                return true;
            case "hour":
            case "hourly":
            case "1h":
                kind = QuotaWindowKind.Custom;
                durationMinutes = 60;
                customLabel = "1 小时";
                return true;
            case "month":
            case "monthly":
            case "30d":
                kind = QuotaWindowKind.Custom;
                durationMinutes = 43200;
                customLabel = "30 天";
                return true;
        }

        var match = DurationTokenRegex().Match(normalized);
        if (match.Success && long.TryParse(match.Groups["num"].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var value) && value > 0)
        {
            var unit = match.Groups["unit"].Value.ToLowerInvariant();
            long mins = unit[0] switch
            {
                'm' => value,
                'h' => value * 60,
                'd' => value * 1440,
                'w' => value * 10080,
                _ => 0
            };

            if (mins > 0)
            {
                durationMinutes = mins;
                kind = ClassifyDurationMinutes(mins);
                customLabel = kind == QuotaWindowKind.Custom ? FormatDurationPeriod(mins, null) : null;
                return true;
            }
        }

        kind = QuotaWindowKind.Custom;
        durationMinutes = null;
        customLabel = null;
        return false;
    }

    public static string FormatDurationPeriod(long? durationMinutes, string? customLabel)
    {
        if (durationMinutes is > 0 and var mins)
        {
            if (mins % 1440 == 0)
            {
                return $"{mins / 1440} 天";
            }

            if (mins % 60 == 0)
            {
                return $"{mins / 60} 小时";
            }

            return $"{mins} 分钟";
        }

        return string.IsNullOrWhiteSpace(customLabel) ? "未标明周期" : customLabel.Trim();
    }

    public static string GetWindowTitle(QuotaWindowSnapshot window) => window.WindowKind switch
    {
        QuotaWindowKind.FiveHour => "5 小时限额",
        QuotaWindowKind.SevenDay => "周限额",
        _ => FormatCustomRemainingTitle(window.DurationMinutes, window.CustomLabel)
    };

    public static string FormatCustomRemainingTitle(long? durationMinutes, string? customLabel)
    {
        var period = FormatDurationPeriod(durationMinutes, customLabel);
        return period.EndsWith("剩余", StringComparison.Ordinal) ? period : $"{period}剩余";
    }

    public static DateTimeOffset? NormalizeTimestamp(DateTimeOffset? value)
    {
        if (!value.HasValue || value.Value <= MinValidResetUtc)
        {
            return null;
        }

        return value.Value.ToUniversalTime();
    }

    public static DateTimeOffset? ParseUnixTimestamp(long raw)
    {
        if (raw <= 0)
        {
            return null;
        }

        try
        {
            var dto = raw >= 1_000_000_000_000L
                ? DateTimeOffset.FromUnixTimeMilliseconds(raw)
                : DateTimeOffset.FromUnixTimeSeconds(raw);
            return NormalizeTimestamp(dto);
        }
        catch (ArgumentOutOfRangeException)
        {
            return null;
        }
    }

    public static DateTimeOffset? ParseUnixTimestampDouble(double raw)
    {
        if (double.IsNaN(raw) || double.IsInfinity(raw) || raw <= 0)
        {
            return null;
        }

        return ParseUnixTimestamp((long)Math.Floor(raw));
    }

    public static DateTimeOffset? ParseIsoOrUnixString(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        var trimmed = raw.Trim();
        if (long.TryParse(trimmed, NumberStyles.Integer, CultureInfo.InvariantCulture, out var unix))
        {
            return ParseUnixTimestamp(unix);
        }

        if (DateTimeOffset.TryParse(trimmed, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var parsed))
        {
            return NormalizeTimestamp(parsed);
        }

        return null;
    }

    public static bool HasPassedReset(QuotaWindowSnapshot window, DateTimeOffset? capturedAtUtc, DateTimeOffset nowUtc)
    {
        if (!window.ResetsAtUtc.HasValue)
        {
            return false;
        }

        var reset = window.ResetsAtUtc.Value;
        return reset <= nowUtc && (!capturedAtUtc.HasValue || capturedAtUtc.Value < reset);
    }

    public static bool HasAnyPendingReset(ProviderSnapshot snapshot, DateTimeOffset nowUtc)
    {
        foreach (var group in snapshot.Groups)
        {
            foreach (var window in group.Windows)
            {
                if (HasPassedReset(window, snapshot.CapturedAtUtc, nowUtc))
                {
                    return true;
                }
            }
        }

        return false;
    }

    public static FormattedQuotaCell FormatCell(QuotaWindowSnapshot? window, DateTimeOffset? capturedAtUtc, DateTimeOffset nowUtc)
    {
        if (window is null)
        {
            return new FormattedQuotaCell("—", null, false, true, false, false, false);
        }

        if (HasPassedReset(window, capturedAtUtc, nowUtc))
        {
            return new FormattedQuotaCell("待更新", null, true, false, false, false, false);
        }

        if (window.ValueKind == QuotaValueKind.Count)
        {
            var unit = NormalizeCountUnit(window.CountUnit);
            if (!window.RemainingCount.HasValue)
            {
                return window.IsExhausted
                    ? new FormattedQuotaCell($"剩 0 {unit}", 0.0, false, false, true, true, true)
                    : new FormattedQuotaCell("—", null, false, true, false, false, false);
            }

            var count = Math.Max(0L, window.RemainingCount.Value);
            double? progress = window.TotalCount is > 0 and var total
                ? Math.Clamp((double)count / total, 0.0, 1.0)
                : (count == 0 ? 0.0 : null);
            var exhausted = count == 0 || window.IsExhausted;
            var critical = exhausted || progress is <= 0.10;
            var low = critical || progress is <= 0.30;
            return new FormattedQuotaCell($"剩 {count} {unit}", progress, false, false, exhausted, low, critical);
        }

        if (!window.RemainingPercent.HasValue)
        {
            return window.IsExhausted
                ? new FormattedQuotaCell("0%", 0.0, false, false, true, true, true)
                : new FormattedQuotaCell("—", null, false, true, false, false, false);
        }

        var pct = Math.Clamp(window.RemainingPercent.Value, 0.0, 100.0);
        if (pct == 0.0 || window.IsExhausted)
        {
            return new FormattedQuotaCell("0%", 0.0, false, false, true, true, true);
        }

        string text = pct < 1.0
            ? "<1%"
            : $"{Math.Round(pct, 0, MidpointRounding.AwayFromZero).ToString("0", CultureInfo.InvariantCulture)}%";
        var fraction = pct / 100.0;
        return new FormattedQuotaCell(text, fraction, false, false, false, pct <= 30.0, pct <= 10.0);
    }

    public static string NormalizeCountUnit(string? rawUnit)
    {
        if (string.IsNullOrWhiteSpace(rawUnit))
        {
            return "次";
        }

        return rawUnit.Trim().ToLowerInvariant() switch
        {
            "count" or "counts" or "request" or "requests" or "req" or "message" or "messages" or "msg" or "call" or "calls" or "time" or "times" or "prompt" or "prompts" or "次" => "次",
            _ => rawUnit.Trim()
        };
    }

    public static string FormatLocalTimestamp(DateTimeOffset utc, DateTimeOffset nowUtc, bool includeSeconds = false, TimeZoneInfo? timeZone = null)
    {
        var tz = timeZone ?? TimeZoneInfo.Local;
        var local = TimeZoneInfo.ConvertTime(utc, tz);
        var nowLocal = TimeZoneInfo.ConvertTime(nowUtc, tz);
        var timeFormat = includeSeconds ? "HH:mm:ss" : "HH:mm";
        if (local.Date == nowLocal.Date)
        {
            return $"今天 {local.ToString(timeFormat, CultureInfo.InvariantCulture)}";
        }

        if (local.Date == nowLocal.Date.AddDays(1))
        {
            return $"明天 {local.ToString(timeFormat, CultureInfo.InvariantCulture)}";
        }

        if (local.Year == nowLocal.Year)
        {
            return local.ToString($"MM/dd {timeFormat}", CultureInfo.InvariantCulture);
        }

        return local.ToString($"yyyy/MM/dd {timeFormat}", CultureInfo.InvariantCulture);
    }

    public static string FormatCapturedBadge(DateTimeOffset capturedUtc, DateTimeOffset nowUtc, TimeZoneInfo? timeZone = null)
    {
        var tz = timeZone ?? TimeZoneInfo.Local;
        var local = TimeZoneInfo.ConvertTime(capturedUtc, tz);
        var nowLocal = TimeZoneInfo.ConvertTime(nowUtc, tz);
        return local.Date == nowLocal.Date
            ? $"上次 {local:HH:mm}"
            : $"上次 {local:MM/dd HH:mm}";
    }

    public static string FormatCountdown(DateTimeOffset resetUtc, DateTimeOffset nowUtc)
    {
        var remaining = resetUtc - nowUtc;
        if (remaining <= TimeSpan.Zero)
        {
            return "已过重置时间";
        }

        if (remaining.TotalMinutes < 1)
        {
            return "不足 1 分钟";
        }

        var days = remaining.Days;
        var hours = remaining.Hours;
        var minutes = remaining.Minutes;
        if (days > 0)
        {
            return hours > 0 ? $"{days} 天 {hours} 小时" : $"{days} 天";
        }

        if (hours > 0)
        {
            return minutes > 0 ? $"{hours} 小时 {minutes} 分钟" : $"{hours} 小时";
        }

        return $"{minutes} 分钟";
    }

    public static string GetDefaultDisplayName(ServiceId service) => service switch
    {
        ServiceId.Codex => "Codex",
        ServiceId.Claude => "Claude",
        ServiceId.Antigravity => "Antigravity",
        _ => service.ToString()
    };

    public static string GetDefaultSourceLabel(ServiceId service) => service switch
    {
        ServiceId.Codex => "codex app-server",
        ServiceId.Claude => "Claude Code 状态栏",
        ServiceId.Antigravity => "agy usage --json",
        _ => string.Empty
    };
}

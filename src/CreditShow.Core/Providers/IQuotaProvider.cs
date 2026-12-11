namespace CreditShow.Core.Providers;

public interface IQuotaProvider
{
    ServiceId Service { get; }
    string DisplayName { get; }
    string SourceLabel { get; }
    bool IsPassiveEventSource { get; }
    Task<ProviderSnapshot> FetchAsync(DateTimeOffset nowUtc, CancellationToken cancellationToken);
}

internal static partial class ProviderDiagnostics
{
    [System.Text.RegularExpressions.GeneratedRegex(@"(?i)(retry[-_\s]?after|try again in|wait)\s*[:=]?\s*(\d+)\s*(s|sec|secs|seconds|m|min|mins|minutes)?")]
    private static partial System.Text.RegularExpressions.Regex RetryAfterRegex();

    [System.Text.RegularExpressions.GeneratedRegex(@"(?i)(bearer\s+)[a-z0-9._\-+/=]+")]
    private static partial System.Text.RegularExpressions.Regex BearerRegex();

    [System.Text.RegularExpressions.GeneratedRegex(@"(?i)(sk-[a-z0-9_\-]{10,})")]
    private static partial System.Text.RegularExpressions.Regex ApiKeyRegex();

    public static DateTimeOffset? TryExtractRetryAfter(string? text, DateTimeOffset nowUtc)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return null;
        }

        var match = RetryAfterRegex().Match(text);
        if (!match.Success || !int.TryParse(match.Groups[2].Value, out var value) || value <= 0)
        {
            return null;
        }

        var unit = match.Groups[3].Value.ToLowerInvariant();
        var seconds = unit.StartsWith('m') ? value * 60 : value;
        seconds = Math.Clamp(seconds, 5, 3600);
        return nowUtc.AddSeconds(seconds);
    }

    public static string SanitizeSummary(string? raw, int maxLength = 220)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return string.Empty;
        }

        var singleLine = string.Join(' ', raw.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
        singleLine = BearerRegex().Replace(singleLine, "$1***");
        singleLine = ApiKeyRegex().Replace(singleLine, "sk-***");
        return singleLine.Length <= maxLength ? singleLine : singleLine[..(maxLength - 1)] + "…";
    }

    public static bool LooksLikeAuthError(string? text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return false;
        }

        var lower = text.ToLowerInvariant();
        return lower.Contains("please sign in")
            || lower.Contains("not signed in")
            || lower.Contains("not logged in")
            || lower.Contains("please log in")
            || lower.Contains("login required")
            || lower.Contains("sign in to view")
            || lower.Contains("authentication required")
            || lower.Contains("unauthenticated")
            || lower.Contains("401 unauthorized")
            || lower.Contains("status 401")
            || lower.Contains("failed: 401");
    }

    public static bool LooksLikeRateLimit(string? text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return false;
        }

        var lower = text.ToLowerInvariant();
        return lower.Contains("429")
            || lower.Contains("too many requests")
            || lower.Contains("rate_limit_exceeded")
            || lower.Contains("retry-after");
    }
}

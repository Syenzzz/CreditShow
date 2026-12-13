using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace CreditShow.Core.Providers;

public sealed record ClaudeBridgeSnapshotRecord
{
    public DateTimeOffset? CapturedAtUtc { get; init; }
    public DateTimeOffset LastEventAtUtc { get; init; }
    public bool LastEventHadRateLimits { get; init; }
    public string? AccountKey { get; init; }
    public bool IsAccountConfirmed { get; init; }
    public string? LogonSessionId { get; init; }
    public string? PlanLabel { get; init; }
    public IReadOnlyList<QuotaWindowSnapshot> Windows { get; init; } = [];
}

public sealed record ClaudeStatusLineBackup
{
    public bool HadStatusLine { get; init; }
    public string? OriginalStatusLineRawJson { get; init; }
    public DateTimeOffset BackedUpAtUtc { get; init; }
}

public sealed record ClaudeEnvironmentInfo(
    bool SettingsExists,
    bool IsBridgeInstalled,
    bool HasExistingOtherStatusLine,
    string? CustomBaseUrl,
    bool HasOAuthAccount,
    string? AccountKey,
    string? PlanLabel,
    bool HasBackup);

public sealed record BridgeOperationResult(bool Success, string Message);

public static class ClaudeStatusLineBridge
{
    public const string BridgeExecutableName = "CreditShow.StatusLineBridge.exe";
    public const string UnixBridgeExecutableName = "CreditShow.StatusLineBridge";
    public const string MacOsBridgeExecutableName = "CreditShowStatusLineBridge";
    public static string CurrentPlatformBridgeExecutableName => OperatingSystem.IsWindows() ? BridgeExecutableName : UnixBridgeExecutableName;
    public const string OfficialUsageUrl = "https://claude.ai/settings/usage";

    private static readonly JsonSerializerOptions IndentedSettingsOptions = new()
    {
        WriteIndented = true
    };

    public static bool IsBridgeCommand(string? command)
    {
        var executable = command?.Trim();
        if (string.IsNullOrEmpty(executable))
        {
            return false;
        }

        if (executable.StartsWith("& ", StringComparison.Ordinal))
        {
            executable = executable[2..].TrimStart();
        }

        executable = executable.Trim('"', '\'');
        if (IsKnownBridgeFileName(executable))
        {
            return true;
        }

        return (Path.IsPathFullyQualified(executable) || executable.StartsWith('/'))
            && IsKnownBridgeFileName(Path.GetFileName(executable));
    }

    private static bool IsKnownBridgeFileName(string? fileName) =>
        !string.IsNullOrEmpty(fileName)
        && (fileName.Equals(BridgeExecutableName, StringComparison.OrdinalIgnoreCase)
            || fileName.Equals(UnixBridgeExecutableName, StringComparison.OrdinalIgnoreCase)
            || fileName.Equals(MacOsBridgeExecutableName, StringComparison.OrdinalIgnoreCase));

    public static ClaudeEnvironmentInfo InspectEnvironment(CreditShowPaths paths)
    {
        var settingsExists = File.Exists(paths.ClaudeSettingsPath);
        var isBridgeInstalled = false;
        var hasOtherStatusLine = false;
        string? customBaseUrl = null;

        if (settingsExists)
        {
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(paths.ClaudeSettingsPath, Encoding.UTF8));
                var root = doc.RootElement;
                if (root.ValueKind == JsonValueKind.Object)
                {
                    if (TryGetPropertyCaseInsensitive(root, "statusLine", out var sl) && sl.ValueKind == JsonValueKind.Object)
                    {
                        var cmd = sl.TryGetProperty("command", out var cmdEl) && cmdEl.ValueKind == JsonValueKind.String
                            ? cmdEl.GetString()
                            : null;
                        if (IsBridgeCommand(cmd))
                        {
                            isBridgeInstalled = true;
                        }
                        else if (!string.IsNullOrWhiteSpace(cmd))
                        {
                            hasOtherStatusLine = true;
                        }
                    }

                    if (root.TryGetProperty("env", out var envEl) && envEl.ValueKind == JsonValueKind.Object
                        && envEl.TryGetProperty("ANTHROPIC_BASE_URL", out var urlEl) && urlEl.ValueKind == JsonValueKind.String)
                    {
                        customBaseUrl = SanitizeNonOfficialBaseUrl(urlEl.GetString());
                    }
                }
            }
            catch
            {
            }
        }

        // Only inspect non-secret identity fields in ~/.claude.json for account change detection.
        var hasOAuth = false;
        string? accountKey = null;
        string? planLabel = null;
        if (File.Exists(paths.ClaudeUserStatePath))
        {
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(paths.ClaudeUserStatePath, Encoding.UTF8));
                if (doc.RootElement.ValueKind == JsonValueKind.Object
                    && doc.RootElement.TryGetProperty("oauthAccount", out var oauth)
                    && oauth.ValueKind == JsonValueKind.Object)
                {
                    var accountUuid = TryGetString(oauth, "accountUuid", "account_uuid", "userId", "id");
                    var orgUuid = TryGetString(oauth, "organizationUuid", "organization_uuid");
                    var email = TryGetString(oauth, "emailAddress", "email");
                    planLabel = TryGetString(oauth, "subscriptionType", "billingType");
                    accountKey = AccountFingerprint.ComputeScoped("claude", accountUuid, orgUuid, email);
                    hasOAuth = !string.IsNullOrEmpty(accountKey);
                }
            }
            catch
            {
            }
        }

        return new ClaudeEnvironmentInfo(
            settingsExists,
            isBridgeInstalled,
            hasOtherStatusLine,
            customBaseUrl,
            hasOAuth,
            accountKey,
            planLabel,
            File.Exists(paths.ClaudeStatusLineBackupPath));
    }

    public static BridgeOperationResult Install(CreditShowPaths paths, string bridgeExecutablePath)
    {
        if (string.IsNullOrWhiteSpace(bridgeExecutablePath) || !File.Exists(bridgeExecutablePath))
        {
            return new BridgeOperationResult(false, $"未找到转接程序：{BridgeExecutableName}");
        }

        JsonObject rootObj;
        if (File.Exists(paths.ClaudeSettingsPath))
        {
            try
            {
                var parsed = JsonNode.Parse(File.ReadAllText(paths.ClaudeSettingsPath, Encoding.UTF8));
                if (parsed is not JsonObject obj)
                {
                    return new BridgeOperationResult(false, "Claude settings.json 根节点不是对象，未做修改。");
                }

                rootObj = obj;
            }
            catch (Exception ex)
            {
                return new BridgeOperationResult(false, $"Claude settings.json 解析失败，未做修改：{ex.Message}");
            }
        }
        else
        {
            rootObj = new JsonObject();
        }

        var existingKey = rootObj.Select(kv => kv.Key).FirstOrDefault(k => k.Equals("statusLine", StringComparison.OrdinalIgnoreCase)) ?? "statusLine";
        var existingNode = rootObj[existingKey];
        var existingCommand = existingNode is JsonObject existingObj && existingObj["command"] is JsonValue cmdVal && cmdVal.TryGetValue<string>(out var cmdStr)
            ? cmdStr
            : null;
        var alreadyManaged = IsBridgeCommand(existingCommand);

        if (!alreadyManaged)
        {
            var backup = new ClaudeStatusLineBackup
            {
                HadStatusLine = existingNode is not null,
                OriginalStatusLineRawJson = existingNode?.ToJsonString(),
                BackedUpAtUtc = DateTimeOffset.UtcNow
            };
            AtomicJsonStore.Save(paths.ClaudeStatusLineBackupPath, backup);
        }

        JsonObject newStatusLine = existingNode is JsonObject existingCloneSource
            ? (JsonObject)existingCloneSource.DeepClone()
            : new JsonObject();

        newStatusLine["type"] = "command";
        if (!OperatingSystem.IsWindows())
        {
            newStatusLine["command"] = $"'{bridgeExecutablePath.Replace("'", "'\\''", StringComparison.Ordinal)}'";
        }
        else
        {
            var shellPath = FindGitBash();
            var executable = bridgeExecutablePath.Replace('\\', '/');
            newStatusLine["command"] = shellPath is null
                ? $"& '{executable.Replace("'", "''", StringComparison.Ordinal)}'"
                : $"'{executable.Replace("'", "'\\''", StringComparison.Ordinal)}'";
        }

        if (!existingKey.Equals("statusLine", StringComparison.Ordinal))
        {
            rootObj.Remove(existingKey);
        }

        rootObj["statusLine"] = newStatusLine;
        AtomicJsonStore.SaveRawUtf8(paths.ClaudeSettingsPath, rootObj.ToJsonString(IndentedSettingsOptions));
        return new BridgeOperationResult(true, alreadyManaged ? "已更新 Claude 状态栏转接路径。" : "已接入 Claude 状态栏（原配置已备份）。");
    }

    public static BridgeOperationResult Uninstall(CreditShowPaths paths)
    {
        if (!File.Exists(paths.ClaudeSettingsPath))
        {
            TryDeleteFile(paths.ClaudeStatusLineBackupPath);
            return new BridgeOperationResult(true, "未检测到 Claude settings.json，无需还原。");
        }

        JsonObject rootObj;
        try
        {
            var parsed = JsonNode.Parse(File.ReadAllText(paths.ClaudeSettingsPath, Encoding.UTF8));
            if (parsed is not JsonObject obj)
            {
                return new BridgeOperationResult(false, "Claude settings.json 根节点不是对象，未做修改。");
            }

            rootObj = obj;
        }
        catch (Exception ex)
        {
            return new BridgeOperationResult(false, $"Claude settings.json 解析失败，未做修改：{ex.Message}");
        }

        var existingKey = rootObj.Select(kv => kv.Key).FirstOrDefault(k => k.Equals("statusLine", StringComparison.OrdinalIgnoreCase));
        if (existingKey is null
            || rootObj[existingKey] is not JsonObject statusLine
            || statusLine["command"] is not JsonValue commandValue
            || !commandValue.TryGetValue<string>(out var command)
            || !IsBridgeCommand(command))
        {
            TryDeleteFile(paths.ClaudeStatusLineBackupPath);
            return new BridgeOperationResult(true, "保留当前 Claude 状态栏设置。");
        }

        var backup = AtomicJsonStore.Load<ClaudeStatusLineBackup>(paths.ClaudeStatusLineBackupPath);
        if (backup is not null)
        {
            RemoveCaseInsensitive(rootObj, "statusLine");
            if (backup.HadStatusLine && !string.IsNullOrWhiteSpace(backup.OriginalStatusLineRawJson))
            {
                var restored = JsonNode.Parse(backup.OriginalStatusLineRawJson);
                if (restored is not null)
                {
                    rootObj["statusLine"] = restored;
                }
            }

            AtomicJsonStore.SaveRawUtf8(paths.ClaudeSettingsPath, rootObj.ToJsonString(IndentedSettingsOptions));
            TryDeleteFile(paths.ClaudeStatusLineBackupPath);
            return new BridgeOperationResult(true, backup.HadStatusLine ? "已还原原有 Claude 状态栏配置。" : "已移除 CreditShow 状态栏接入。");
        }

        rootObj.Remove(existingKey);
        AtomicJsonStore.SaveRawUtf8(paths.ClaudeSettingsPath, rootObj.ToJsonString(IndentedSettingsOptions));
        return new BridgeOperationResult(true, "已移除 CreditShow 状态栏接入。");
    }

    public static void CaptureFromStdinBytes(
        byte[] stdinBytes,
        CreditShowPaths paths,
        DateTimeOffset nowUtc,
        string? logonSessionId = null)
    {
        if (stdinBytes.Length == 0)
        {
            return;
        }

        var env = InspectEnvironment(paths);
        var session = logonSessionId ?? AccountFingerprint.GetCurrentLogonSessionId();
        var existing = AtomicJsonStore.Load<ClaudeBridgeSnapshotRecord>(paths.ClaudeBridgeSnapshotPath);
        var updated = BuildSanitizedRecord(stdinBytes, existing, env.AccountKey, env.HasOAuthAccount, env.PlanLabel, session, nowUtc);
        if (updated is not null)
        {
            AtomicJsonStore.Save(paths.ClaudeBridgeSnapshotPath, updated);
        }
    }

    /// <summary>
    /// Whitelist parser: keeps ONLY quota rate_limits windows and non-reversible account fingerprint.
    /// Session IDs, cwd, project paths, transcripts, models, and prompts are strictly discarded.
    /// </summary>
    public static ClaudeBridgeSnapshotRecord? BuildSanitizedRecord(
        ReadOnlySpan<byte> stdinUtf8,
        ClaudeBridgeSnapshotRecord? existing,
        string? accountKey,
        bool isAccountConfirmed,
        string? planLabel,
        string logonSessionId,
        DateTimeOffset nowUtc)
    {
        if (stdinUtf8.Length >= 3 && stdinUtf8[0] == 0xEF && stdinUtf8[1] == 0xBB && stdinUtf8[2] == 0xBF)
        {
            stdinUtf8 = stdinUtf8[3..];
        }

        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(stdinUtf8.ToArray());
        }
        catch (JsonException)
        {
            return null;
        }

        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            var utcNow = nowUtc.ToUniversalTime();
            var hasRateLimitsObj = root.TryGetProperty("rate_limits", out var rateLimitsEl) && rateLimitsEl.ValueKind == JsonValueKind.Object;
            var windows = hasRateLimitsObj ? ParseRateLimitsObject(rateLimitsEl) : [];

            var sameAccount = existing is not null
                && !HasAccountMismatch(existing, accountKey, isAccountConfirmed, logonSessionId);

            if (windows.Count > 0)
            {
                var isUnchangedReading = sameAccount
                    && existing!.CapturedAtUtc.HasValue
                    && AreWindowsEquivalent(existing.Windows, windows);

                return new ClaudeBridgeSnapshotRecord
                {
                    CapturedAtUtc = isUnchangedReading ? existing!.CapturedAtUtc!.Value.ToUniversalTime() : utcNow,
                    LastEventAtUtc = utcNow,
                    LastEventHadRateLimits = true,
                    AccountKey = accountKey,
                    IsAccountConfirmed = isAccountConfirmed && !string.IsNullOrWhiteSpace(accountKey),
                    LogonSessionId = logonSessionId,
                    PlanLabel = planLabel ?? (isUnchangedReading ? existing!.PlanLabel : null),
                    Windows = windows
                };
            }

            // Preserve prior valid snapshot timestamp and windows when a session event has no rate_limits yet
            // (unless account changed).
            var resolvedAccountKey = accountKey ?? (sameAccount ? existing!.AccountKey : null);
            return new ClaudeBridgeSnapshotRecord
            {
                CapturedAtUtc = sameAccount ? existing!.CapturedAtUtc : null,
                LastEventAtUtc = utcNow,
                LastEventHadRateLimits = false,
                AccountKey = resolvedAccountKey,
                IsAccountConfirmed = (isAccountConfirmed || (sameAccount && existing!.IsAccountConfirmed))
                    && !string.IsNullOrWhiteSpace(resolvedAccountKey),
                LogonSessionId = logonSessionId,
                PlanLabel = planLabel ?? (sameAccount ? existing!.PlanLabel : null),
                Windows = sameAccount ? existing!.Windows : []
            };
        }
    }

    public static bool HasAccountMismatch(
        ClaudeBridgeSnapshotRecord record,
        string? currentAccountKey,
        bool currentAccountConfirmed,
        string currentLogonSessionId)
    {
        var recordConfirmed = record.IsAccountConfirmed && !string.IsNullOrWhiteSpace(record.AccountKey);
        var currentConfirmed = currentAccountConfirmed && !string.IsNullOrWhiteSpace(currentAccountKey);

        if (recordConfirmed)
        {
            return !currentConfirmed
                || !string.Equals(record.AccountKey, currentAccountKey, StringComparison.Ordinal);
        }

        if (currentConfirmed)
        {
            return true;
        }

        if (string.IsNullOrWhiteSpace(record.LogonSessionId) || string.IsNullOrWhiteSpace(currentLogonSessionId))
        {
            return true;
        }

        return !string.Equals(record.LogonSessionId, currentLogonSessionId, StringComparison.Ordinal);
    }

    private static bool AreWindowsEquivalent(
        IReadOnlyList<QuotaWindowSnapshot> left,
        IReadOnlyList<QuotaWindowSnapshot> right)
    {
        if (left.Count != right.Count)
        {
            return false;
        }

        return OrderWindowsForComparison(left).SequenceEqual(OrderWindowsForComparison(right));
    }

    private static IOrderedEnumerable<QuotaWindowSnapshot> OrderWindowsForComparison(IReadOnlyList<QuotaWindowSnapshot> windows) =>
        windows
            .OrderBy(static w => w.WindowKind)
            .ThenBy(static w => w.RawId, StringComparer.Ordinal)
            .ThenBy(static w => w.DurationMinutes)
            .ThenBy(static w => w.CustomLabel, StringComparer.Ordinal)
            .ThenBy(static w => w.ValueKind)
            .ThenBy(static w => w.RemainingPercent)
            .ThenBy(static w => w.RemainingCount)
            .ThenBy(static w => w.TotalCount)
            .ThenBy(static w => w.CountUnit, StringComparer.Ordinal)
            .ThenBy(static w => w.ResetsAtUtc)
            .ThenBy(static w => w.IsExhausted);

    public static async Task<int> ExecuteBridgeAsync(
        Stream stdin,
        Stream stdout,
        Stream stderr,
        CreditShowPaths paths,
        DateTimeOffset nowUtc,
        string? logonSessionId = null,
        CancellationToken cancellationToken = default)
    {
        byte[] stdinBytes;
        using (var ms = new MemoryStream())
        {
            await stdin.CopyToAsync(ms, cancellationToken).ConfigureAwait(false);
            stdinBytes = ms.ToArray();
        }

        try
        {
            CaptureFromStdinBytes(stdinBytes, paths, nowUtc, logonSessionId);
        }
        catch
        {
            // Never disrupt Claude Code's status line rendering if local snapshot persistence fails.
        }

        var originalCommand = ReadOriginalCommand(paths);
        if (string.IsNullOrWhiteSpace(originalCommand) || IsBridgeCommand(originalCommand))
        {
            return 0;
        }

        var psi = CreateOriginalStatusLineStartInfo(originalCommand);

        using var process = new Process { StartInfo = psi };
        try
        {
            if (!process.Start())
            {
                return 0;
            }
        }
        catch
        {
            return 0;
        }

        var outCopy = process.StandardOutput.BaseStream.CopyToAsync(stdout, cancellationToken);
        var errCopy = process.StandardError.BaseStream.CopyToAsync(stderr, cancellationToken);

        try
        {
            await process.StandardInput.BaseStream.WriteAsync(stdinBytes, cancellationToken).ConfigureAwait(false);
            await process.StandardInput.BaseStream.FlushAsync(cancellationToken).ConfigureAwait(false);
            process.StandardInput.Close();
        }
        catch
        {
        }

        await Task.WhenAll(outCopy, errCopy, process.WaitForExitAsync(cancellationToken)).ConfigureAwait(false);
        return process.ExitCode;
    }

    private static string? FindGitBash()
    {
        var configured = Environment.GetEnvironmentVariable("CLAUDE_CODE_GIT_BASH_PATH");
        var git = ExecutableLocator.FindOnPath("git", [".exe"]);
        var gitRoot = git is null ? null : Path.GetDirectoryName(Path.GetDirectoryName(git));
        string?[] candidates =
        [
            configured,
            gitRoot is null ? null : Path.Combine(gitRoot, "bin", "bash.exe"),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "bin", "bash.exe"),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Git", "bin", "bash.exe")
        ];
        return candidates.FirstOrDefault(File.Exists);
    }

    private static ProcessStartInfo CreateOriginalStatusLineStartInfo(string command)
    {
        var psi = new ProcessStartInfo
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };

        if (!OperatingSystem.IsWindows())
        {
            psi.FileName = "/bin/sh";
            psi.ArgumentList.Add("-c");
            psi.ArgumentList.Add(command);
            return psi;
        }

        var bash = FindGitBash();
        if (Regex.IsMatch(command, """^\s*(?:"[^"]+\.(?:cmd|bat)"|[^\s"]+\.(?:cmd|bat))(?:\s|$)""", RegexOptions.IgnoreCase))
        {
            // Keep Windows batch status lines working with their native interpreter.
            psi.FileName = Environment.GetEnvironmentVariable("ComSpec") ?? "cmd.exe";
            psi.Arguments = $"/d /s /c \"{command}\"";
        }
        else if (bash is not null)
        {
            psi.FileName = bash;
            psi.ArgumentList.Add("-c");
            psi.ArgumentList.Add(command);
        }
        else
        {
            psi.FileName = "powershell.exe";
            psi.ArgumentList.Add("-NoProfile");
            psi.ArgumentList.Add("-NonInteractive");
            psi.ArgumentList.Add("-EncodedCommand");
            var script = $"{command}\nif ($null -ne $LASTEXITCODE) {{ exit $LASTEXITCODE }}";
            psi.ArgumentList.Add(Convert.ToBase64String(Encoding.Unicode.GetBytes(script)));
        }

        return psi;
    }

    private static string? ReadOriginalCommand(CreditShowPaths paths)
    {
        var backup = AtomicJsonStore.Load<ClaudeStatusLineBackup>(paths.ClaudeStatusLineBackupPath);
        if (backup is null || !backup.HadStatusLine || string.IsNullOrWhiteSpace(backup.OriginalStatusLineRawJson))
        {
            return null;
        }

        try
        {
            using var doc = JsonDocument.Parse(backup.OriginalStatusLineRawJson);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            var type = TryGetString(root, "type");
            if (!string.IsNullOrWhiteSpace(type) && !type.Equals("command", StringComparison.OrdinalIgnoreCase))
            {
                return null;
            }

            return TryGetString(root, "command");
        }
        catch
        {
            return null;
        }
    }

    private static List<QuotaWindowSnapshot> ParseRateLimitsObject(JsonElement rateLimitsEl)
    {
        var list = new List<QuotaWindowSnapshot>();
        foreach (var prop in rateLimitsEl.EnumerateObject())
        {
            if (prop.Value.ValueKind != JsonValueKind.Object)
            {
                continue;
            }

            var key = prop.Name;
            var obj = prop.Value;

            var usedPct = TryGetDouble(obj, "used_percentage", "usedPercentage", "used_percent", "usedPercent");
            var remPct = TryGetDouble(obj, "remaining_percentage", "remainingPercentage", "remaining_percent", "remainingPercent");
            var remFrac = TryGetDouble(obj, "remaining_fraction", "remainingFraction");
            var usedFrac = TryGetDouble(obj, "used_fraction", "usedFraction");

            if (!usedPct.HasValue && !remPct.HasValue && !remFrac.HasValue && !usedFrac.HasValue)
            {
                continue;
            }

            double resolvedRemaining;
            bool exhausted;
            if (usedPct.HasValue)
            {
                resolvedRemaining = QuotaMath.RemainingFromUsedPercent(usedPct.Value);
                exhausted = usedPct.Value >= 100.0;
            }
            else if (remPct.HasValue)
            {
                resolvedRemaining = QuotaMath.RemainingFromRemainingPercent(remPct.Value);
                exhausted = remPct.Value <= 0.0;
            }
            else if (remFrac.HasValue)
            {
                resolvedRemaining = QuotaMath.RemainingFromFraction(remFrac.Value);
                exhausted = remFrac.Value <= 0.0;
            }
            else
            {
                resolvedRemaining = QuotaMath.RemainingFromUsedFraction(usedFrac!.Value);
                exhausted = usedFrac.Value >= 1.0;
            }

            QuotaWindowKind kind;
            long? durationMins;
            string? customLabel;
            if (key.Equals("five_hour", StringComparison.OrdinalIgnoreCase))
            {
                kind = QuotaWindowKind.FiveHour;
                durationMins = QuotaMath.FiveHourMinutes;
                customLabel = null;
            }
            else if (key.Equals("seven_day", StringComparison.OrdinalIgnoreCase))
            {
                kind = QuotaWindowKind.SevenDay;
                durationMins = QuotaMath.SevenDayMinutes;
                customLabel = null;
            }
            else
            {
                kind = QuotaWindowKind.Custom;
                durationMins = TryGetInt64(obj, "window_duration_mins", "windowDurationMins");
                customLabel = FormatExtraClaudeWindowLabel(key);
            }

            DateTimeOffset? resetsAt = null;
            if (obj.TryGetProperty("resets_at", out var resetEl) || obj.TryGetProperty("resetsAt", out resetEl) || obj.TryGetProperty("reset_time", out resetEl))
            {
                resetsAt = resetEl.ValueKind switch
                {
                    JsonValueKind.Number when resetEl.TryGetInt64(out var unix) => QuotaMath.ParseUnixTimestamp(unix),
                    JsonValueKind.Number when resetEl.TryGetDouble(out var dbl) => QuotaMath.ParseUnixTimestampDouble(dbl),
                    JsonValueKind.String => QuotaMath.ParseIsoOrUnixString(resetEl.GetString()),
                    _ => null
                };
            }

            list.Add(new QuotaWindowSnapshot
            {
                WindowKind = kind,
                DurationMinutes = durationMins,
                CustomLabel = customLabel,
                ValueKind = QuotaValueKind.Percentage,
                RemainingPercent = resolvedRemaining,
                ResetsAtUtc = resetsAt,
                IsExhausted = exhausted,
                RawId = key
            });
        }

        return list;
    }

    private static string FormatExtraClaudeWindowLabel(string key)
    {
        if (key.StartsWith("seven_day_", StringComparison.OrdinalIgnoreCase))
        {
            return $"7 天 ({key["seven_day_".Length..].Replace('_', ' ')})";
        }

        if (key.StartsWith("five_hour_", StringComparison.OrdinalIgnoreCase))
        {
            return $"5 小时 ({key["five_hour_".Length..].Replace('_', ' ')})";
        }

        return key.Replace('_', ' ');
    }

    public static string? SanitizeNonOfficialBaseUrl(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        if (!Uri.TryCreate(raw.Trim(), UriKind.Absolute, out var uri))
        {
            return "自定义地址";
        }

        var host = uri.Host;
        if (host.Equals("api.anthropic.com", StringComparison.OrdinalIgnoreCase)
            || host.Equals("claude.ai", StringComparison.OrdinalIgnoreCase)
            || host.EndsWith(".anthropic.com", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        return uri.IsDefaultPort
            ? $"{uri.Scheme}://{uri.Host}"
            : $"{uri.Scheme}://{uri.Host}:{uri.Port}";
    }

    public static void ClearSnapshotFile(CreditShowPaths paths) => TryDeleteFile(paths.ClaudeBridgeSnapshotPath);

    private static void TryDeleteFile(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch
        {
        }
    }

    private static void RemoveCaseInsensitive(JsonObject obj, string key)
    {
        var matches = obj.Select(kv => kv.Key).Where(k => k.Equals(key, StringComparison.OrdinalIgnoreCase)).ToList();
        foreach (var match in matches)
        {
            obj.Remove(match);
        }
    }

    private static bool TryGetPropertyCaseInsensitive(JsonElement obj, string name, out JsonElement value)
    {
        if (obj.TryGetProperty(name, out value))
        {
            return true;
        }

        foreach (var prop in obj.EnumerateObject())
        {
            if (prop.Name.Equals(name, StringComparison.OrdinalIgnoreCase))
            {
                value = prop.Value;
                return true;
            }
        }

        value = default;
        return false;
    }

    private static string? TryGetString(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            if (obj.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.String)
            {
                var v = el.GetString();
                if (!string.IsNullOrWhiteSpace(v))
                {
                    return v;
                }
            }
        }

        return null;
    }

    private static double? TryGetDouble(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            if (obj.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out var v))
            {
                return v;
            }
        }

        return null;
    }

    private static long? TryGetInt64(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            if (obj.TryGetProperty(name, out var el) && el.ValueKind == JsonValueKind.Number && el.TryGetInt64(out var v))
            {
                return v;
            }
        }

        return null;
    }
}

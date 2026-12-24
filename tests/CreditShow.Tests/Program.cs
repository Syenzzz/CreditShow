using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Win32;
using CreditShow;
using CreditShow.Controls;
using CreditShow.Core;
using CreditShow.Core.Providers;
using CreditShow.ViewModels;

var baseNow = new DateTimeOffset(2026, 12, 10, 4, 0, 0, TimeSpan.Zero); // 12:00 UTC+8
var cst = TimeZoneInfo.CreateCustomTimeZone("CST", TimeSpan.FromHours(8), "CST", "CST");
var fixtureDir = Path.Combine(AppContext.BaseDirectory, "Fixtures");
string ReadFixture(string name) => File.ReadAllText(Path.Combine(fixtureDir, name), Encoding.UTF8);

var passed = 0;
var failed = 0;

async Task RunTest(string name, Func<Task> body)
{
    try
    {
        await body();
        passed++;
        Console.WriteLine($"[PASS] {name}");
    }
    catch (Exception ex)
    {
        failed++;
        Console.WriteLine($"[FAIL] {name}: {ex.Message}");
    }
}

void Assert(bool condition, string message)
{
    if (!condition)
    {
        throw new InvalidOperationException(message);
    }
}

void AssertEqual<T>(T expected, T actual, string label)
{
    if (!EqualityComparer<T>.Default.Equals(expected, actual))
    {
        throw new InvalidOperationException($"{label}: expected '{expected}', got '{actual}'");
    }
}

await RunTest("Codex prefers rateLimitsByLimitId.codex and converts used 28% -> remaining 72%", () =>
{
    var snap = CodexProvider.ParseRateLimitsJson(ReadFixture("codex-used-28.json"), capturedAtUtc: baseNow);
    AssertEqual(ProviderState.Ok, snap.State, "state");
    Assert(snap.IsAccountConfirmed, "account confirmed");
    Assert(!string.IsNullOrEmpty(snap.AccountKey) && !snap.AccountKey!.Contains("acct-demo-001"), "account key hashed");
    var group = snap.Groups.Single();
    var w5 = group.Windows.Single(w => w.WindowKind == QuotaWindowKind.FiveHour);
    var w7 = group.Windows.Single(w => w.WindowKind == QuotaWindowKind.SevenDay);
    AssertEqual("72%", QuotaMath.FormatCell(w5, snap.CapturedAtUtc, baseNow).Text, "5h text");
    AssertEqual("48%", QuotaMath.FormatCell(w7, snap.CapturedAtUtc, baseNow).Text, "7d text");
    AssertEqual("plus", snap.PlanLabel, "plan");
    return Task.CompletedTask;
});

await RunTest("Codex weekly-only legacy payload leaves 5h missing ('—') and maps 7d", () =>
{
    var snap = CodexProvider.ParseRateLimitsJson(ReadFixture("codex-weekly-only.json"), capturedAtUtc: baseNow);
    var group = snap.Groups.Single();
    var w5 = group.Windows.SingleOrDefault(w => w.WindowKind == QuotaWindowKind.FiveHour);
    var w7 = group.Windows.SingleOrDefault(w => w.WindowKind == QuotaWindowKind.SevenDay);
    Assert(w5 is null, "5h must stay null, never populated from weekly primary");
    AssertEqual("—", QuotaMath.FormatCell(w5, snap.CapturedAtUtc, baseNow).Text, "5h text");
    AssertEqual("39%", QuotaMath.FormatCell(w7, snap.CapturedAtUtc, baseNow).Text, "7d text");
    return Task.CompletedTask;
});

await RunTest("Codex swapped windows classify strictly by windowDurationMins", () =>
{
    var snap = CodexProvider.ParseRateLimitsJson(ReadFixture("codex-swapped-windows.json"), capturedAtUtc: baseNow);
    var group = snap.Groups.Single();
    var w5 = group.Windows.Single(w => w.WindowKind == QuotaWindowKind.FiveHour);
    var w7 = group.Windows.Single(w => w.WindowKind == QuotaWindowKind.SevenDay);
    AssertEqual("85%", QuotaMath.FormatCell(w5, snap.CapturedAtUtc, baseNow).Text, "5h text");
    AssertEqual("30%", QuotaMath.FormatCell(w7, snap.CapturedAtUtc, baseNow).Text, "7d text");
    return Task.CompletedTask;
});

await RunTest("Codex exhausted 100% displays '0%' while 0.4% remaining displays '<1%'", () =>
{
    var snap = CodexProvider.ParseRateLimitsJson(ReadFixture("codex-zero-exhausted.json"), capturedAtUtc: baseNow);
    var group = snap.Groups.Single();
    var c5 = QuotaMath.FormatCell(group.Windows.Single(w => w.WindowKind == QuotaWindowKind.FiveHour), snap.CapturedAtUtc, baseNow);
    var c7 = QuotaMath.FormatCell(group.Windows.Single(w => w.WindowKind == QuotaWindowKind.SevenDay), snap.CapturedAtUtc, baseNow);
    AssertEqual("0%", c5.Text, "exhausted text");
    Assert(c5.IsExhausted, "exhausted flag");
    AssertEqual("<1%", c7.Text, "sub-1% remaining must not round to 0%");
    Assert(!c7.IsExhausted, "sub-1% not exhausted");
    return Task.CompletedTask;
});

await RunTest("Codex missing duration stays Custom and sign-out / apiKey map accurately", () =>
{
    var customJson = """{"rateLimits":{"primary":{"usedPercent":40,"windowDurationMins":null},"secondary":{"usedPercent":25,"windowDurationMins":1440}}}""";
    var customSnap = CodexProvider.ParseRateLimitsJson(customJson, capturedAtUtc: baseNow);
    Assert(customSnap.Groups.Single().Windows.All(w => w.WindowKind == QuotaWindowKind.Custom), "both must be custom");
    AssertEqual("未标明周期剩余", QuotaMath.GetWindowTitle(customSnap.Groups.Single().Windows[0]), "null label");
    AssertEqual("1 天剩余", QuotaMath.GetWindowTitle(customSnap.Groups.Single().Windows[1]), "1440m label");

    var signedOut = CodexProvider.ParseExchange(new CodexRpcExchangeResult("""{"account":null,"requiresOpenaiAuth":true}""", null, null, null), baseNow);
    AssertEqual(ProviderState.NotSignedIn, signedOut.State, "signed out");

    var apiKey = CodexProvider.ParseExchange(new CodexRpcExchangeResult("""{"account":{"type":"apiKey"},"requiresOpenaiAuth":false}""", null, null, "not supported"), baseNow);
    AssertEqual(ProviderState.Unavailable, apiKey.State, "api key");
    var subscription = CodexProvider.ParseRateLimitsJson(ReadFixture("codex-used-28.json"), capturedAtUtc: baseNow);
    var switched = RefreshCoordinator.MergeSnapshot(subscription, apiKey, baseNow);
    AssertEqual(ProviderState.Unavailable, switched.State, "API key replaces prior subscription");
    Assert(!switched.HasQuotaData && switched.CapturedAtUtc is null, "old subscription quota cleared");
    return Task.CompletedTask;
});

await RunTest("Distinct Antigravity pools with the same group name keep their rings and detail selection across refreshes", () =>
    RunOnStaAsync(() =>
    {
        var snapshot = AntigravityProvider.ParseUsageJson("""
            {"groups":[
                {"name":"Gemini","buckets":[{"id":"a","window":"5h","remaining_percent":80}]},
                {"name":"Gemini","buckets":[{"id":"b","window":"5h","remaining_percent":15}]}
            ]}
            """, baseNow);
        var vm = new MainViewModel([ServiceId.Antigravity], () => baseNow);
        vm.UpdateSnapshot(snapshot);
        AssertEqual(2, vm.Discs.Count, "separate pools");
        var selected = vm.Discs[1];
        vm.SelectDetail(selected.Data);
        vm.UpdateSnapshot(snapshot with { Groups = snapshot.Groups.Reverse().ToArray() });
        Assert(ReferenceEquals(selected, vm.Discs[0]), "existing ring follows its pool");
        Assert(ReferenceEquals(vm.ActiveDetail, selected.Data.Detail), "selection follows its pool");
        AssertEqual(0.15, vm.TraySummary.MinFiveHourFraction, "both pools contribute to tray");
    }));

await RunTest("Antigravity quota checks disable auto-update only in the CLI process", async () =>
{
    const string key = "AGY_CLI_DISABLE_AUTO_UPDATE";
    var original = Environment.GetEnvironmentVariable(key);
    var tmp = CreateTempDir();
    try
    {
        var cli = Path.Combine(tmp, "agy.cmd");
        File.Copy(Path.Combine(fixtureDir, "agy-shared-groups.json"), Path.Combine(tmp, "usage.json"));
        File.WriteAllText(cli, """
            @echo off
            if not "%*"=="usage --json" exit /b 1
            if not "%AGY_CLI_DISABLE_AUTO_UPDATE%"=="true" exit /b 2
            type "%~dp0usage.json"
            """);

        var provider = new AntigravityProvider(overrideExecutablePath: cli, logonSessionProvider: () => "test");
        var snapshot = await provider.FetchAsync(baseNow, CancellationToken.None);
        AssertEqual(ProviderState.Ok, snapshot.State, "quota query with auto-update disabled");
        AssertEqual(original, Environment.GetEnvironmentVariable(key), "parent environment");
        var codex = ExecutableLocator.CreateStartInfo("codex.exe", ["app-server"]);
        codex.Environment.TryGetValue(key, out var codexValue);
        AssertEqual(original, codexValue, "Codex environment");
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
});

await RunTest("Antigravity parses command.data.groups, deduplicates shared buckets, filters 1970 reset placeholder", () =>
{
    var snap = AntigravityProvider.ParseUsageJson(ReadFixture("agy-shared-groups.json"), baseNow);
    AssertEqual(ProviderState.Ok, snap.State, "state");
    Assert(!snap.IsAccountConfirmed, "no account field => unconfirmed");
    AssertEqual(2, snap.Groups.Count, "group count");

    var gemini = snap.Groups[0];
    AssertEqual("Gemini Models", gemini.Name, "gemini name");
    AssertEqual(2, gemini.Windows.Count, "duplicate gemini-5h removed");
    AssertEqual("85%", QuotaMath.FormatCell(gemini.Windows.Single(w => w.WindowKind == QuotaWindowKind.FiveHour), snap.CapturedAtUtc, baseNow).Text, "gemini 5h");
    AssertEqual("96%", QuotaMath.FormatCell(gemini.Windows.Single(w => w.WindowKind == QuotaWindowKind.SevenDay), snap.CapturedAtUtc, baseNow).Text, "gemini 7d");

    var thirdParty = snap.Groups[1];
    var tp5 = thirdParty.Windows.Single(w => w.WindowKind == QuotaWindowKind.FiveHour);
    var tp7 = thirdParty.Windows.Single(w => w.WindowKind == QuotaWindowKind.SevenDay);
    Assert(tp5.ResetsAtUtc is null, "1970 epoch placeholder must normalize to null");
    AssertEqual("100%", QuotaMath.FormatCell(tp5, snap.CapturedAtUtc, baseNow).Text, "3p 5h must not become 待更新");
    AssertEqual("0%", QuotaMath.FormatCell(tp7, snap.CapturedAtUtc, baseNow).Text, "3p 7d zero remaining");
    return Task.CompletedTask;
});

await RunTest("Antigravity keeps raw remaining 28% as 28%, merges shared pool models, formats counts", () =>
{
    var snap = AntigravityProvider.ParseUsageJson(ReadFixture("agy-count-and-remaining.json"), baseNow);
    AssertEqual(2, snap.Groups.Count, "shared pool-a merged into single row");
    var shared = snap.Groups[0];
    AssertEqual("Shared Alpha / Beta", shared.Name, "merged group name");
    var w5 = shared.Windows.Single(w => w.WindowKind == QuotaWindowKind.FiveHour);
    var w24 = shared.Windows.Single(w => w.WindowKind == QuotaWindowKind.Custom);
    AssertEqual("28%", QuotaMath.FormatCell(w5, snap.CapturedAtUtc, baseNow).Text, "raw remaining 28% preserved");
    var c24 = QuotaMath.FormatCell(w24, snap.CapturedAtUtc, baseNow);
    AssertEqual("剩 14 次", c24.Text, "count formatting");
    Assert(c24.ProgressFraction is > 0.27 and < 0.29, "count progress ratio");
    AssertEqual("1 天剩余", QuotaMath.GetWindowTitle(w24), "custom 24h title");

    var countOnly = QuotaMath.FormatCell(snap.Groups[1].Windows.Single(), snap.CapturedAtUtc, baseNow);
    AssertEqual("剩 7 次", countOnly.Text, "count only text");
    Assert(countOnly.ProgressFraction is null, "count only has no misleading bar");

    var notSignedIn = AntigravityProvider.ParseProcessResult(new ProcessRunResult(1, "", "Error: Please sign in to view account usage."), baseNow);
    AssertEqual(ProviderState.NotSignedIn, notSignedIn.State, "agy sign-in detection");
    return Task.CompletedTask;
});

await RunTest("Claude statusLine strips private fields, preserves timestamp across refreshes, marks passed reset as 待更新", () =>
{
    var tmp = CreateTempDir();
    try
    {
        var paths = new CreditShowPaths(
            Path.Combine(tmp, "data"),
            Path.Combine(tmp, "settings.json"),
            Path.Combine(tmp, ".claude.json"));
        File.WriteAllText(paths.ClaudeUserStatePath, """{"oauthAccount":{"accountUuid":"u-1","organizationUuid":"o-1","subscriptionType":"pro"}}""");
        File.WriteAllText(paths.ClaudeSettingsPath, """{"statusLine":{"type":"command","command":"CreditShow.StatusLineBridge.exe"}}""");

        var captureTime = new DateTimeOffset(2026, 12, 10, 6, 32, 0, TimeSpan.Zero); // 14:32 UTC+8
        var fullBytes = Encoding.UTF8.GetBytes(ReadFixture("claude-statusline-full.json"));
        ClaudeStatusLineBridge.CaptureFromStdinBytes(fullBytes, paths, captureTime, "logon-1");

        var rawSaved = File.ReadAllText(paths.ClaudeBridgeSnapshotPath, Encoding.UTF8);
        Assert(!rawSaved.Contains("secret-session"), "session_id leaked");
        Assert(!rawSaved.Contains("secret-project"), "cwd leaked");
        Assert(!rawSaved.Contains("transcript.jsonl"), "transcript_path leaked");

        // Follow-up statusLine event without rate_limits keeps prior windows and original capture time.
        var emptyBytes = Encoding.UTF8.GetBytes(ReadFixture("claude-statusline-no-limits.json"));
        ClaudeStatusLineBridge.CaptureFromStdinBytes(emptyBytes, paths, captureTime.AddMinutes(5), "logon-1");

        var provider = new ClaudeProvider(paths, () => "logon-1", () => cst);
        var refreshAt = captureTime.AddMinutes(30); // 15:02 UTC+8, before 5h reset (1796886000 = 2026-12-10T07:00:00Z = 15:00? check)
        var reset5h = DateTimeOffset.FromUnixTimeSeconds(1796886000);
        var beforeReset = provider.ReadSnapshot(reset5h.AddMinutes(-10));
        AssertEqual(captureTime, beforeReset.CapturedAtUtc, "manual refresh must keep original capture timestamp");
        AssertEqual("上次 14:32", beforeReset.StatusBadge, "badge traces real capture time");
        AssertEqual("72%", QuotaMath.FormatCell(beforeReset.Groups[0].Windows.Single(w => w.WindowKind == QuotaWindowKind.FiveHour), beforeReset.CapturedAtUtc, reset5h.AddMinutes(-10)).Text, "claude 5h");
        AssertEqual("35%", QuotaMath.FormatCell(beforeReset.Groups[0].Windows.Single(w => w.WindowKind == QuotaWindowKind.SevenDay), beforeReset.CapturedAtUtc, reset5h.AddMinutes(-10)).Text, "claude 7d");

        // After 5h reset, 5h shows 待更新 while 7d stays 35%.
        var afterReset = provider.ReadSnapshot(reset5h.AddMinutes(5));
        Assert(afterReset.IsStale, "stale after reset");
        AssertEqual("待更新", QuotaMath.FormatCell(afterReset.Groups[0].Windows.Single(w => w.WindowKind == QuotaWindowKind.FiveHour), afterReset.CapturedAtUtc, reset5h.AddMinutes(5)).Text, "5h after reset");
        AssertEqual("35%", QuotaMath.FormatCell(afterReset.Groups[0].Windows.Single(w => w.WindowKind == QuotaWindowKind.SevenDay), afterReset.CapturedAtUtc, reset5h.AddMinutes(5)).Text, "7d still valid");

        // Signing out / switching Claude account clears old snapshot.
        File.WriteAllText(paths.ClaudeUserStatePath, """{}""");
        var signedOut = provider.ReadSnapshot(reset5h.AddMinutes(6));
        AssertEqual(ProviderState.NotSignedIn, signedOut.State, "cleared on sign-out");
        Assert(!signedOut.HasQuotaData, "no stale windows on sign-out");
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
    return Task.CompletedTask;
});

await RunTest("Claude bridge install, stdin/stdout/stderr/exitCode passthrough, and lossless uninstall", async () =>
{
    var tmp = CreateTempDir();
    try
    {
        var dataDir = Path.Combine(tmp, "data");
        var settingsPath = Path.Combine(tmp, "settings.json");
        var userStatePath = Path.Combine(tmp, ".claude.json");
        var originalScript = Path.Combine(tmp, "orig_status.cmd");
        var capturedStdinPath = Path.Combine(tmp, "orig_stdin.txt");
        File.WriteAllText(
            originalScript,
            $"@echo off\r\nmore > \"{capturedStdinPath}\"\r\necho ORIG-STATUS-OK\r\necho ORIG-STDERR-LINE 1>&2\r\nexit /b 7\r\n",
            Encoding.ASCII);

        var initialSettings = $$"""
        {
          "theme": "dark",
          "env": {
            "KEEP_ME": "yes"
          },
          "statusLine": {
            "type": "command",
            "command": "\"{{originalScript.Replace("\\", "\\\\")}}\"",
            "padding": 2
          }
        }
        """;
        File.WriteAllText(settingsPath, initialSettings, Encoding.UTF8);
        File.WriteAllText(userStatePath, """{"oauthAccount":{"accountUuid":"u-bridge"}}""", Encoding.UTF8);

        var paths = new CreditShowPaths(dataDir, settingsPath, userStatePath);
        var repoRoot = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "..", "..", "..", ".."));
        var configDir = new DirectoryInfo(AppContext.BaseDirectory).Parent?.Name ?? "Debug";
        var bridgeExe = new[]
        {
            Path.Combine(repoRoot, "src", "CreditShow.StatusLineBridge", "bin", configDir, "net10.0", "CreditShow.StatusLineBridge.exe"),
            Path.Combine(repoRoot, "publish", "win-x64", "CreditShow.StatusLineBridge.exe"),
            Path.Combine(repoRoot, "src", "CreditShow.StatusLineBridge", "bin", "Debug", "net10.0", "CreditShow.StatusLineBridge.exe")
        }.FirstOrDefault(File.Exists);
        Assert(bridgeExe is not null, "bridge exe missing");

        var install1 = ClaudeStatusLineBridge.Install(paths, bridgeExe!);
        Assert(install1.Success, install1.Message);
        // Second install must NOT overwrite the backup of the user's original statusLine.
        var install2 = ClaudeStatusLineBridge.Install(paths, bridgeExe!);
        Assert(install2.Success, install2.Message);

        var installedJson = JsonNode.Parse(File.ReadAllText(settingsPath))!.AsObject();
        AssertEqual("dark", installedJson["theme"]!.GetValue<string>(), "theme preserved");
        AssertEqual("yes", installedJson["env"]!["KEEP_ME"]!.GetValue<string>(), "env preserved");
        AssertEqual(2, installedJson["statusLine"]!["padding"]!.GetValue<int>(), "padding preserved");
        Assert(ClaudeStatusLineBridge.IsBridgeCommand(installedJson["statusLine"]!["command"]!.GetValue<string>()), "bridge command configured");

        // Invoke the real bridge executable with statusLine JSON containing rate_limits.
        var psi = new ProcessStartInfo
        {
            FileName = bridgeExe,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        psi.Environment["CREDITSHOW_DATA_DIR"] = dataDir;
        psi.Environment["CREDITSHOW_CLAUDE_SETTINGS"] = settingsPath;
        psi.Environment["CREDITSHOW_CLAUDE_USER_STATE"] = userStatePath;

        using var proc = Process.Start(psi)!;
        var payload = ReadFixture("claude-statusline-full.json");
        await proc.StandardInput.WriteAsync(payload);
        proc.StandardInput.Close();
        var stdout = await proc.StandardOutput.ReadToEndAsync();
        var stderr = await proc.StandardError.ReadToEndAsync();
        await proc.WaitForExitAsync();

        AssertEqual(7, proc.ExitCode, "original exit code preserved");
        Assert(stdout.Contains("ORIG-STATUS-OK"), $"stdout passthrough failed: {stdout}");
        Assert(stderr.Contains("ORIG-STDERR-LINE"), $"stderr passthrough failed: {stderr}");
        Assert(File.ReadAllText(capturedStdinPath).Contains("used_percentage"), "original script received stdin");
        Assert(File.Exists(paths.ClaudeBridgeSnapshotPath), "bridge snapshot written");

        var gitBash = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "bin", "bash.exe");
        if (File.Exists(gitBash))
        {
            var bridgeDirWithSpaces = Path.Combine(tmp, "bridge with spaces");
            Directory.CreateDirectory(bridgeDirWithSpaces);
            foreach (var fileName in new[] { ClaudeStatusLineBridge.BridgeExecutableName, "CreditShow.StatusLineBridge.dll",
                "CreditShow.StatusLineBridge.runtimeconfig.json", "CreditShow.StatusLineBridge.deps.json", "CreditShow.Core.dll" })
            {
                File.Copy(Path.Combine(Path.GetDirectoryName(bridgeExe!)!, fileName), Path.Combine(bridgeDirWithSpaces, fileName));
            }

            var original = JsonNode.Parse(initialSettings)!.AsObject();
            original["statusLine"]!["command"] = "if [ 1 = 1 ]; then grep used_percentage >/dev/null && echo BASH-STATUS-OK; fi";
            Assert(ClaudeStatusLineBridge.Uninstall(paths).Success, "prepare Git Bash status line");
            File.WriteAllText(settingsPath, original.ToJsonString());
            var savedBash = Environment.GetEnvironmentVariable("CLAUDE_CODE_GIT_BASH_PATH");
            try
            {
                Environment.SetEnvironmentVariable("CLAUDE_CODE_GIT_BASH_PATH", gitBash);
                Assert(ClaudeStatusLineBridge.Install(paths, Path.Combine(bridgeDirWithSpaces, ClaudeStatusLineBridge.BridgeExecutableName)).Success, "install for Git Bash");
                var invocation = JsonNode.Parse(File.ReadAllText(settingsPath))!["statusLine"]!["command"]!.GetValue<string>();
                psi.FileName = gitBash;
                psi.ArgumentList.Add("-c");
                psi.ArgumentList.Add(invocation);
                using var bashProc = Process.Start(psi)!;
                await bashProc.StandardInput.WriteAsync(payload);
                bashProc.StandardInput.Close();
                var bashOutput = await bashProc.StandardOutput.ReadToEndAsync();
                var bashError = await bashProc.StandardError.ReadToEndAsync();
                await bashProc.WaitForExitAsync();
                AssertEqual(0, bashProc.ExitCode, $"Git Bash starts the bridge: {bashError}");
                Assert(bashOutput.Contains("BASH-STATUS-OK"), $"original Bash command and stdin are preserved: {bashOutput}");
            }
            finally
            {
                Environment.SetEnvironmentVariable("CLAUDE_CODE_GIT_BASH_PATH", savedBash);
                ClaudeStatusLineBridge.Uninstall(paths);
                File.WriteAllText(settingsPath, initialSettings);
                Assert(ClaudeStatusLineBridge.Install(paths, bridgeExe!).Success, "restore batch setup for uninstall assertions");
            }
        }

        // Uninstall restores the exact original statusLine.
        var uninstall = ClaudeStatusLineBridge.Uninstall(paths);
        Assert(uninstall.Success, uninstall.Message);
        var restoredJson = JsonNode.Parse(File.ReadAllText(settingsPath))!.AsObject();
        Assert(restoredJson["statusLine"]!["command"]!.GetValue<string>().Contains("orig_status.cmd"), "original command restored");
        AssertEqual(2, restoredJson["statusLine"]!["padding"]!.GetValue<int>(), "original padding restored");
        Assert(!File.Exists(paths.ClaudeStatusLineBackupPath), "backup cleaned after restore");

        // Also test install/uninstall when originally no statusLine existed.
        File.WriteAllText(settingsPath, """{"theme":"light"}""", Encoding.UTF8);
        Assert(ClaudeStatusLineBridge.Install(paths, bridgeExe!).Success, "install without prior statusLine");
        Assert(ClaudeStatusLineBridge.Uninstall(paths).Success, "uninstall without prior statusLine");
        var noSlJson = JsonNode.Parse(File.ReadAllText(settingsPath))!.AsObject();
        Assert(!noSlJson.ContainsKey("statusLine"), "statusLine key removed");
        AssertEqual("light", noSlJson["theme"]!.GetValue<string>(), "theme intact");
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
});


await RunTest("Claude uninstall preserves a status line replaced after installation", () =>
{
    var tmp = CreateTempDir();
    try
    {
        var settingsPath = Path.Combine(tmp, "settings.json");
        var paths = new CreditShowPaths(tmp, settingsPath);
        var bridgeExe = Path.Combine(tmp, ClaudeStatusLineBridge.BridgeExecutableName);
        File.WriteAllText(bridgeExe, "");
        File.WriteAllText(settingsPath, """{"statusLine":{"type":"command","command":"echo original"}}""");
        Assert(ClaudeStatusLineBridge.Install(paths, bridgeExe).Success, "install succeeds");

        const string userEdit = """{"statusLine":{"type":"command","command":"echo user edit CreditShow.StatusLineBridge.exe","padding":3}}""";
        File.WriteAllText(settingsPath, userEdit);
        Assert(ClaudeStatusLineBridge.Uninstall(paths).Success, "uninstall succeeds");
        AssertEqual(userEdit, File.ReadAllText(settingsPath), "latest user status line is preserved byte for byte");
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }

    return Task.CompletedTask;
});

await RunTest("RefreshCoordinator coalesces concurrent refreshes, isolates failures, handles stale/rate-limit/removed-window/account-switch/unconfirmed cache", async () =>
{
    var tmp = CreateTempDir();
    try
    {
        var cachePath = Path.Combine(tmp, "snapshots.json");
        var now = new DateTimeOffset(2026, 12, 10, 6, 32, 0, TimeSpan.Zero); // 14:32 CST
        var codexCalls = 0;
        Func<DateTimeOffset, CancellationToken, Task<ProviderSnapshot>> codexHandler = async (t, _) =>
        {
            Interlocked.Increment(ref codexCalls);
            await Task.Delay(80);
            return CodexProvider.ParseRateLimitsJson(ReadFixture("codex-used-28.json"), capturedAtUtc: t);
        };
        Func<DateTimeOffset, CancellationToken, Task<ProviderSnapshot>> agyHandler = (t, _) =>
            Task.FromResult(AntigravityProvider.ParseUsageJson(ReadFixture("agy-shared-groups.json"), t));

        var coordinator = new RefreshCoordinator(
            [new StubProvider(ServiceId.Codex, (t, ct) => codexHandler(t, ct)), new StubProvider(ServiceId.Antigravity, (t, ct) => agyHandler(t, ct))],
            cachePath,
            clock: () => now,
            timeZoneProvider: () => cst);

        // Concurrent refresh coalescing.
        await Task.WhenAll(coordinator.RefreshAllAsync(), coordinator.RefreshAllAsync());
        AssertEqual(1, codexCalls, "concurrent refresh coalesced");

        // Unconfirmed Antigravity snapshot must NOT reload across restart; confirmed Codex snapshot DOES reload as stale.
        var reloaded = new RefreshCoordinator(
            [new StubProvider(ServiceId.Codex, (t, ct) => codexHandler(t, ct)), new StubProvider(ServiceId.Antigravity, (t, ct) => agyHandler(t, ct))],
            cachePath,
            clock: () => now.AddMinutes(10),
            timeZoneProvider: () => cst,
            loadCache: true);
        Assert(reloaded.GetSnapshot(ServiceId.Codex)!.HasQuotaData && reloaded.GetSnapshot(ServiceId.Codex)!.IsStale, "confirmed Codex cache reloaded as stale");
        Assert(!reloaded.GetSnapshot(ServiceId.Antigravity)!.HasQuotaData, "unconfirmed Antigravity cache must NOT be reused");

        // Transient failure (offline) preserves Codex snapshot with original 14:32 badge while Antigravity keeps updating.
        now = now.AddMinutes(12);
        codexHandler = (t, _) => throw new InvalidOperationException("offline");
        await coordinator.RefreshAllAsync();
        var staleCodex = coordinator.GetSnapshot(ServiceId.Codex)!;
        AssertEqual(ProviderState.Stale, staleCodex.State, "codex stale on exception");
        AssertEqual("上次 14:32", staleCodex.StatusBadge, "original timestamp preserved");
        Assert(staleCodex.HasQuotaData, "old windows retained on transient failure");
        AssertEqual(ProviderState.Ok, coordinator.GetSnapshot(ServiceId.Antigravity)!.State, "other provider unaffected");

        // Rate limit backoff honors RetryAfterUtc without duplicate suffix.
        codexCalls = 0;
        codexHandler = (t, _) =>
        {
            Interlocked.Increment(ref codexCalls);
            return Task.FromResult(new ProviderSnapshot
            {
                Service = ServiceId.Codex,
                DisplayName = "Codex",
                SourceLabel = "codex app-server",
                State = ProviderState.RateLimited,
                StatusBadge = "已限流",
                DetailMessage = "HTTP 429",
                RetryAfterUtc = t.AddMinutes(5),
                LastAttemptAtUtc = t
            });
        };
        await coordinator.RefreshAsync(ServiceId.Codex);
        now = now.AddMinutes(1);
        await coordinator.RefreshAsync(ServiceId.Codex);
        await coordinator.RefreshAsync(ServiceId.Codex);
        AssertEqual(1, codexCalls, "provider call skipped during RetryAfter window");
        Assert(coordinator.GetSnapshot(ServiceId.Codex)!.DetailMessage!.Split("后重试").Length == 2, "no duplicate retry text");

        // Missing window in fresh response removes old 5h window.
        now = now.AddMinutes(6);
        codexHandler = (t, _) => Task.FromResult(CodexProvider.ParseRateLimitsJson(ReadFixture("codex-weekly-only.json"), capturedAtUtc: t));
        await coordinator.RefreshAsync(ServiceId.Codex);
        Assert(coordinator.GetSnapshot(ServiceId.Codex)!.Groups[0].Windows.All(w => w.WindowKind != QuotaWindowKind.FiveHour), "removed 5h window dropped");

        // Account change clears old account snapshot even if new account fails immediately.
        var otherAccountJson = """{"accountId":"acct-demo-002","rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":10,"windowDurationMins":300}}}}""";
        codexHandler = (t, _) => Task.FromResult(CodexProvider.ParseExchange(new CodexRpcExchangeResult("""{"account":{"type":"chatgpt","email":"other@example.com","planType":"plus"}}""", null, null, "502"), t));
        await coordinator.RefreshAsync(ServiceId.Codex);
        Assert(!coordinator.GetSnapshot(ServiceId.Codex)!.HasQuotaData, "old account data cleared on account change");

        // Load account 2 then sign out -> cleared immediately.
        codexHandler = (t, _) => Task.FromResult(CodexProvider.ParseRateLimitsJson(otherAccountJson, capturedAtUtc: t));
        await coordinator.RefreshAsync(ServiceId.Codex);
        Assert(coordinator.GetSnapshot(ServiceId.Codex)!.HasQuotaData, "account 2 loaded");
        codexHandler = (t, _) => Task.FromResult(new ProviderSnapshot
        {
            Service = ServiceId.Codex,
            DisplayName = "Codex",
            State = ProviderState.NotSignedIn,
            StatusBadge = "未登录",
            LastAttemptAtUtc = t
        });
        await coordinator.RefreshAsync(ServiceId.Codex);
        Assert(!coordinator.GetSnapshot(ServiceId.Codex)!.HasQuotaData, "cleared on sign-out");
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
});

await RunTest("WindowPlacementHelper snaps to screen edges with edge gap, supports free float, and clamps off-screen", () =>
{
    var primary = new RectBounds(0, 0, 1920, 1032);
    var w = WindowPlacementHelper.DockWindowWidth;
    var inset = WindowPlacementHelper.EdgeGap - WindowPlacementHelper.ShadowMargin;

    var (dl, dt, de) = WindowPlacementHelper.ResolvePlacement(null, null, w, 148, snapToEdge: true, DockEdge.Right, [primary], primary);
    AssertEqual(DockEdge.Right, de, "default edge");
    AssertEqual(primary.Right - inset, dl + w, "visual right aligned with gap");
    Assert(dt >= primary.Top + inset && dt + 148 <= primary.Bottom - inset, "default top inside work area");

    var (ll, _, le) = WindowPlacementHelper.SnapAfterDrag(28, 300, w, 148, snapToEdge: true, [primary], primary);
    AssertEqual(DockEdge.Left, le, "snap left");
    AssertEqual(primary.Left + inset, ll, "visual left aligned with gap");

    var (rl, _, re) = WindowPlacementHelper.SnapAfterDrag(1920 - w - 30, 300, w, 148, snapToEdge: true, [primary], primary);
    AssertEqual(DockEdge.Right, re, "snap right");
    AssertEqual(primary.Right - w - inset, rl, "visual right aligned with gap");

    var (_, tt, te) = WindowPlacementHelper.SnapAfterDrag(800, 20, w, 148, snapToEdge: true, [primary], primary);
    AssertEqual(DockEdge.Top, te, "snap top");
    AssertEqual(primary.Top + inset, tt, "visual top aligned with gap");

    var (_, bt, be) = WindowPlacementHelper.SnapAfterDrag(800, 1032 - 148 - 20, w, 148, snapToEdge: true, [primary], primary);
    AssertEqual(DockEdge.Bottom, be, "snap bottom");
    AssertEqual(primary.Bottom - 148 - inset, bt, "visual bottom aligned with gap");

    var (fl, ft, fe) = WindowPlacementHelper.SnapAfterDrag(700, 400, w, 144, snapToEdge: true, [primary], primary);
    AssertEqual(DockEdge.Left, fe, "mid-left always snaps flush to left edge");
    AssertEqual(primary.Left + inset, fl, "mid-left flush");
    AssertEqual(400, ft, "vertical position preserved");

    var (fr, _, fre) = WindowPlacementHelper.SnapAfterDrag(1400, 400, w, 144, snapToEdge: true, [primary], primary);
    AssertEqual(DockEdge.Right, fre, "mid-right always snaps flush to right edge");
    AssertEqual(primary.Right - w - inset, fr, "mid-right flush");

    var (nl, _, ne) = WindowPlacementHelper.SnapAfterDrag(15, 300, w, 148, snapToEdge: false, [primary], primary);
    AssertEqual(DockEdge.None, ne, "snap disabled stays none");
    AssertEqual(15, nl, "snap disabled keeps position");

    var (cl, ct, _) = WindowPlacementHelper.ResolvePlacement(4200, -300, w, 148, snapToEdge: true, DockEdge.None, [primary], primary);
    Assert(cl >= inset && cl + w <= 1920 - inset, $"off-screen left clamped: {cl}");
    Assert(ct >= inset && ct + 148 <= 1032 - inset, $"off-screen top clamped: {ct}");

    // Top/bottom oriented snapping flips horizontal size and anchors flush.
    var (topL, topT, topE, topH) = WindowPlacementHelper.SnapAfterDragOriented(960, 46, w, 158, 158, w, snapToEdge: true, currentlyHorizontal: false, [primary], primary);
    AssertEqual(DockEdge.Top, topE, "oriented top edge");
    Assert(topH, "top edge switches horizontal");
    AssertEqual(primary.Top + inset, topT, "top flush aligned");
    Assert(Math.Abs((topL + 79) - 960) < 0.5, "top horizontal center kept");

    var (_, botT, botE, botH) = WindowPlacementHelper.SnapAfterDragOriented(960, 1032 - 44, w, 158, 158, w, snapToEdge: true, currentlyHorizontal: false, [primary], primary);
    AssertEqual(DockEdge.Bottom, botE, "oriented bottom edge");
    Assert(botH, "bottom edge switches horizontal");
    AssertEqual(primary.Bottom - w - inset, botT, "bottom flush aligned");

    var (sideL, _, sideE, sideH) = WindowPlacementHelper.SnapAfterDragOriented(220, 500, w, 158, 158, w, snapToEdge: true, currentlyHorizontal: true, [primary], primary);
    AssertEqual(DockEdge.Left, sideE, "oriented left edge");
    Assert(!sideH, "left edge returns vertical");
    AssertEqual(primary.Left + inset, sideL, "left flush aligned");

    var (freeTopE, freeTopH) = WindowPlacementHelper.SnapAfterDragOriented(960, 40, w, 158, 158, w, snapToEdge: false, currentlyHorizontal: false, [primary], primary) switch
    {
        var r => (r.Edge, r.IsHorizontal)
    };
    AssertEqual(DockEdge.None, freeTopE, "free float near top stays unsnapped");
    Assert(freeTopH, "free float near top still flips horizontal");

    // Preview edge hysteresis prevents jitter right outside VerticalEdgeSnapThreshold.
    var (prevEnter, _) = WindowPlacementHelper.DetectPreviewEdge(960, 60, WindowPlacementHelper.DockCardWidth, DockEdge.None, [primary], primary);
    AssertEqual(DockEdge.Top, prevEnter, "preview enters top");
    var (prevHold, _) = WindowPlacementHelper.DetectPreviewEdge(960, WindowPlacementHelper.DockCardWidth / 2.0 + WindowPlacementHelper.VerticalEdgeSnapThreshold + 8, WindowPlacementHelper.DockCardWidth, DockEdge.Top, [primary], primary);
    AssertEqual(DockEdge.Top, prevHold, "preview holds top inside hysteresis band");
    return Task.CompletedTask;
});

await RunTest("The animation clock ignores duplicate composition frames and preserves high refresh intervals", () =>
{
    var clock = new AnimationFrameClock();
    clock.Start();
    var start = TimeSpan.FromSeconds(1);
    clock.TryAdvance(start, out _);
    Assert(!clock.TryAdvance(start, out _), "duplicate frame skipped");
    Assert(clock.TryAdvance(start + TimeSpan.FromMilliseconds(3), out var dt), "next frame is processed");
    AssertEqual(0.003, dt, "3 ms frame interval");
    Assert(clock.TryAdvance(start + TimeSpan.FromSeconds(5), out dt) && dt is > 0 and < 0.1, "bounded step after suspension");
    return Task.CompletedTask;
});

await RunTest("Dock spring covers the same distance in the same time at different refresh rates", () =>
{
    static (double Position, double Speed) Sample(int fps)
    {
        double position = 0, speed = 0;
        for (var i = 0; i < fps / 6; i++)
        {
            DockMotion.StepSpring(ref position, ref speed, 1000, 370, 32, 1.0 / fps);
        }
        return (position, speed);
    }

    var reference = Sample(60);
    Assert(reference.Position is > 850 and < 1000 && reference.Speed > 0, "approaching dock after 1/6 second");
    foreach (var fps in new[] { 30, 120, 144, 240 })
    {
        var sample = Sample(fps);
        Assert(Math.Abs(sample.Position - reference.Position) < 0.1, $"position at {fps} Hz: {sample.Position}");
        Assert(Math.Abs(sample.Speed - reference.Speed) < 1, $"velocity at {fps} Hz: {sample.Speed}");
    }
    return Task.CompletedTask;
});

await RunTest("Reversing drag direction does not rotate the stretched orb through a quarter turn", () =>
{
    AssertEqual(0.0, DockMotion.LerpAxisDegrees(0, 180, 0.5), "reversal keeps the same axis");
    AssertEqual(540.0, DockMotion.LerpAxisDegrees(530, -170, 0.5), "short turn after multiple revolutions");
    return Task.CompletedTask;
});

await RunTest("Releasing over a previewed edge keeps the dock on that edge, including corners and hysteresis", () =>
{
    var area = new RectBounds(0, 0, 1920, 1080);
    foreach (var (x, y, expected) in new[] { (960, 110, DockEdge.Top), (22, 22, DockEdge.Top), (1898, 1058, DockEdge.Bottom) })
    {
        var preview = WindowPlacementHelper.DetectPreviewEdge(x, y, LiquidGlassSurface.OrbDiameter, expected, [area], area);
        AssertEqual(expected, preview.Edge, "preview held");
        var result = WindowPlacementHelper.SnapAfterDragOriented(x, y, 100, 158, 158, 100, true, true, [area], area, preview.Edge);
        AssertEqual(preview.Edge, result.Edge, $"release at ({x}, {y})");
    }
    return Task.CompletedTask;
});

await RunTest("AppSettings defaults to Codex and Antigravity, keeps at least one, and RefreshServicesAsync skips hidden providers", async () =>
{
    var settings = new AppSettings();
    Assert(settings.GetNormalizedVisibleServices().SequenceEqual([ServiceId.Codex, ServiceId.Antigravity]), "default Codex + Antigravity");

    settings = settings.WithServiceVisibility(ServiceId.Antigravity, false);
    Assert(settings.GetNormalizedVisibleServices().SequenceEqual([ServiceId.Codex]), "only codex left");

    settings = settings.WithServiceVisibility(ServiceId.Codex, false);
    Assert(settings.GetNormalizedVisibleServices().SequenceEqual([ServiceId.Codex]), "at least one kept");

    settings = settings.WithServiceVisibility(ServiceId.Claude, true);
    Assert(settings.GetNormalizedVisibleServices().SequenceEqual([ServiceId.Codex, ServiceId.Claude]), "canonical order restored");

    var emptyLoaded = new AppSettings { VisibleServices = [] };
    AssertEqual(1, emptyLoaded.GetNormalizedVisibleServices().Count, "empty persisted list falls back to 1");

    var called = new List<ServiceId>();
    var tmp = CreateTempDir();
    try
    {
        var coord = new RefreshCoordinator(
            [
                new StubProvider(ServiceId.Codex, (t, _) => { called.Add(ServiceId.Codex); return Task.FromResult(new ProviderSnapshot { Service = ServiceId.Codex, State = ProviderState.Ok, CapturedAtUtc = t }); }),
                new StubProvider(ServiceId.Claude, (t, _) => { called.Add(ServiceId.Claude); return Task.FromResult(new ProviderSnapshot { Service = ServiceId.Claude, State = ProviderState.Ok, CapturedAtUtc = t }); }),
                new StubProvider(ServiceId.Antigravity, (t, _) => { called.Add(ServiceId.Antigravity); return Task.FromResult(new ProviderSnapshot { Service = ServiceId.Antigravity, State = ProviderState.Ok, CapturedAtUtc = t }); })
            ],
            Path.Combine(tmp, "cache.json"));
        await coord.RefreshServicesAsync([ServiceId.Codex, ServiceId.Antigravity]);
        Assert(called.Contains(ServiceId.Codex) && called.Contains(ServiceId.Antigravity) && !called.Contains(ServiceId.Claude), "hidden Claude skipped");
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
});

await RunTest("Unconfirmed Codex (no ID/email) and Claude (empty oauthAccount) stay unconfirmed and never leak across restart or logon session", async () =>
{
    const string noIdRateLimits = """{"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":28,"windowDurationMins":300}}}}""";
    const string noIdAccount = """{"account":{"type":"chatgpt","email":"   ","planType":"plus"},"requiresOpenaiAuth":false}""";
    var whitespaceRateLimits = """{"accountId":"   ","rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":28,"windowDurationMins":300}}}}""";

    var codexOk = CodexProvider.ParseExchange(new CodexRpcExchangeResult(noIdAccount, null, noIdRateLimits, null), baseNow, "logon-1");
    Assert(!codexOk.IsAccountConfirmed, "Codex without ID/email must remain unconfirmed");
    Assert(codexOk.AccountKey is null, "Codex without ID/email must have null AccountKey");

    var codexWhitespace = CodexProvider.ParseExchange(new CodexRpcExchangeResult(noIdAccount, null, whitespaceRateLimits, null), baseNow, "logon-1");
    Assert(!codexWhitespace.IsAccountConfirmed, "Codex with whitespace ID/email must remain unconfirmed");
    Assert(codexWhitespace.AccountKey is null, "Codex with whitespace ID/email must have null AccountKey");

    var codexErr = CodexProvider.ParseExchange(new CodexRpcExchangeResult(noIdAccount, null, null, "HTTP 502"), baseNow, "logon-1");
    Assert(!codexErr.IsAccountConfirmed, "Codex error status without ID/email must remain unconfirmed");
    Assert(codexErr.AccountKey is null, "Codex error status without ID/email must have null AccountKey");

    var tmp = CreateTempDir();
    try
    {
        var cachePath = Path.Combine(tmp, "snapshots.json");
        var currentSession = "logon-1";
        Func<DateTimeOffset, CancellationToken, Task<ProviderSnapshot>> handler = (t, _) =>
            Task.FromResult(CodexProvider.ParseExchange(new CodexRpcExchangeResult(noIdAccount, null, noIdRateLimits, null), t, currentSession));
        var coord = new RefreshCoordinator([new StubProvider(ServiceId.Codex, (t, ct) => handler(t, ct))], cachePath, clock: () => baseNow, logonSessionProvider: () => currentSession, timeZoneProvider: () => cst);
        await coord.RefreshAsync(ServiceId.Codex);
        Assert(coord.GetSnapshot(ServiceId.Codex)!.HasQuotaData, "unconfirmed Codex displays live reading in-memory");

        var restartedSameSession = new RefreshCoordinator([new StubProvider(ServiceId.Codex, (t, ct) => handler(t, ct))], cachePath, clock: () => baseNow.AddMinutes(5), logonSessionProvider: () => "logon-1", timeZoneProvider: () => cst, loadCache: true);
        Assert(!restartedSameSession.GetSnapshot(ServiceId.Codex)!.HasQuotaData, "unconfirmed Codex must not reload after restart");

        var restartedOtherSession = new RefreshCoordinator([new StubProvider(ServiceId.Codex, (t, ct) => handler(t, ct))], cachePath, clock: () => baseNow.AddMinutes(5), logonSessionProvider: () => "logon-2", timeZoneProvider: () => cst, loadCache: true);
        Assert(!restartedOtherSession.GetSnapshot(ServiceId.Codex)!.HasQuotaData, "unconfirmed Codex must not reload across logon sessions");

        // Switching logon session while incoming account cannot be verified clears cached previous account on transient failure.
        currentSession = "logon-2";
        handler = (t, _) => Task.FromResult(CodexProvider.ParseExchange(new CodexRpcExchangeResult(noIdAccount, null, null, "HTTP 502"), t, currentSession));
        await coord.RefreshAsync(ServiceId.Codex);
        Assert(!coord.GetSnapshot(ServiceId.Codex)!.HasQuotaData, "unconfirmed Codex must clear when logon session changes");

        // Confirmed Codex snapshot from logon-1 must also clear if logon-2 fails without verifiable identity.
        var confirmedSession1 = CodexProvider.ParseExchange(
            new CodexRpcExchangeResult("""{"account":{"type":"chatgpt","email":"alice@example.com","planType":"plus"}}""", null, ReadFixture("codex-used-28.json"), null),
            baseNow,
            "logon-1");
        var unconfirmedFailSession2 = CodexProvider.ParseExchange(
            new CodexRpcExchangeResult(noIdAccount, null, null, "HTTP 502"),
            baseNow.AddMinutes(2),
            "logon-2");
        var mergedCrossSession = RefreshCoordinator.MergeSnapshot(confirmedSession1, unconfirmedFailSession2, baseNow.AddMinutes(2), cst);
        Assert(!mergedCrossSession.HasQuotaData, "confirmed snapshot must not be retained across logon sessions when identity is unverified");

        // Claude with empty oauthAccount (or plan-only metadata) stays unconfirmed and clears on logon session change.
        var paths = new CreditShowPaths(Path.Combine(tmp, "data"), Path.Combine(tmp, "settings.json"), Path.Combine(tmp, ".claude.json"));
        File.WriteAllText(paths.ClaudeSettingsPath, """{"statusLine":{"type":"command","command":"CreditShow.StatusLineBridge.exe"}}""");
        File.WriteAllText(paths.ClaudeUserStatePath, """{"oauthAccount":{"subscriptionType":"pro"}}""");
        var envPlanOnly = ClaudeStatusLineBridge.InspectEnvironment(paths);
        Assert(!envPlanOnly.HasOAuthAccount && envPlanOnly.AccountKey is null, "plan-only oauthAccount must remain unconfirmed");

        File.WriteAllText(paths.ClaudeUserStatePath, """{"oauthAccount":{}}""");
        var envEmpty = ClaudeStatusLineBridge.InspectEnvironment(paths);
        Assert(!envEmpty.HasOAuthAccount && envEmpty.AccountKey is null, "empty oauthAccount must remain unconfirmed");

        var payload = Encoding.UTF8.GetBytes(ReadFixture("claude-statusline-full.json"));
        ClaudeStatusLineBridge.CaptureFromStdinBytes(payload, paths, baseNow, "logon-1");
        var claudeSameSession = new ClaudeProvider(paths, () => "logon-1", () => cst).ReadSnapshot(baseNow.AddMinutes(1));
        Assert(!claudeSameSession.IsAccountConfirmed, "Claude snapshot with empty oauthAccount must stay unconfirmed");
        Assert(claudeSameSession.AccountKey is null, "Claude snapshot with empty oauthAccount must have null AccountKey");

        var claudeOtherSession = new ClaudeProvider(paths, () => "logon-2", () => cst).ReadSnapshot(baseNow.AddMinutes(2));
        Assert(!claudeOtherSession.HasQuotaData, "unconfirmed Claude snapshot must not appear in another logon session");
        Assert(!File.Exists(paths.ClaudeBridgeSnapshotPath), "unconfirmed Claude snapshot file cleared on logon session change");
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
});

await RunTest("Codex preserves stale quota when same account hits 502 after account/read succeeds, and clears on confirmed account switch", async () =>
{
    var tmp = CreateTempDir();
    try
    {
        var now = new DateTimeOffset(2026, 12, 10, 6, 32, 0, TimeSpan.Zero); // 14:32 CST
        const string aliceEmailOnly = """{"account":{"type":"chatgpt","email":"alice@example.com","planType":"plus"},"requiresOpenaiAuth":true}""";
        const string aliceWithUserId = """{"userId":"user-alice","account":{"type":"chatgpt","email":"alice@example.com","planType":"plus"},"requiresOpenaiAuth":true}""";
        const string bobEmailOnly = """{"account":{"type":"chatgpt","email":"bob@example.com","planType":"plus"},"requiresOpenaiAuth":true}""";
        const string bobWithUserId = """{"userId":"user-bob","account":{"type":"chatgpt","email":"alice@example.com","planType":"plus"},"requiresOpenaiAuth":true}""";
        var rateLimitsJson = ReadFixture("codex-used-28.json"); // includes accountId "acct-demo-001"

        var currentExchange = new CodexRpcExchangeResult(aliceEmailOnly, null, rateLimitsJson, null);
        var provider = new CodexProvider(new StubCodexClient(() => currentExchange), logonSessionProvider: () => "logon-1");
        var coordinator = new RefreshCoordinator([provider], Path.Combine(tmp, "snapshots.json"), clock: () => now, logonSessionProvider: () => "logon-1", timeZoneProvider: () => cst);

        var initial = await coordinator.RefreshAsync(ServiceId.Codex);
        AssertEqual(ProviderState.Ok, initial.State, "initial state");
        Assert(initial.IsAccountConfirmed, "initial account confirmed");

        // Same account (email-only account/read) with 502 rate-limit failure keeps stale reading.
        now = now.AddMinutes(5);
        currentExchange = new CodexRpcExchangeResult(aliceEmailOnly, null, null, "HTTP 502 Bad Gateway");
        var stale = await coordinator.RefreshAsync(ServiceId.Codex);
        AssertEqual(ProviderState.Stale, stale.State, "same email-only account stays stale on 502");
        Assert(stale.IsStale, "stale flag set");
        Assert(stale.HasQuotaData, "previous windows preserved on 502");
        AssertEqual("上次 14:32", stale.StatusBadge, "original capture badge preserved");

        // Confirmed switch to another email with 502 clears cached quota.
        now = now.AddMinutes(1);
        currentExchange = new CodexRpcExchangeResult(bobEmailOnly, null, null, "HTTP 502 Bad Gateway");
        var switchedEmail = await coordinator.RefreshAsync(ServiceId.Codex);
        AssertEqual(ProviderState.Error, switchedEmail.State, "switched account reports error");
        Assert(!switchedEmail.IsStale && !switchedEmail.HasQuotaData, "old quota cleared on confirmed email change");

        // Same account when account/read carries userId distinct from rateLimits.accountId also retains stale reading on 502.
        now = now.AddMinutes(1);
        currentExchange = new CodexRpcExchangeResult(aliceWithUserId, null, rateLimitsJson, null);
        await coordinator.RefreshAsync(ServiceId.Codex);
        now = now.AddMinutes(5);
        currentExchange = new CodexRpcExchangeResult(aliceWithUserId, null, null, "HTTP 502 Bad Gateway");
        var staleUserId = await coordinator.RefreshAsync(ServiceId.Codex);
        AssertEqual(ProviderState.Stale, staleUserId.State, "same userId account stays stale on 502");
        Assert(staleUserId.IsStale && staleUserId.HasQuotaData, "previous windows preserved for userId account on 502");

        // Different userId with same email clears old quota.
        now = now.AddMinutes(1);
        currentExchange = new CodexRpcExchangeResult(bobWithUserId, null, null, "HTTP 502 Bad Gateway");
        var switchedUserId = await coordinator.RefreshAsync(ServiceId.Codex);
        Assert(!switchedUserId.HasQuotaData, "old quota cleared on confirmed userId change");
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
});

await RunTest("Replaying identical Claude statusLine quota payload keeps CapturedAtUtc across an hour and updates on new readings", () =>
{
    var tmp = CreateTempDir();
    try
    {
        var paths = new CreditShowPaths(Path.Combine(tmp, "data"), Path.Combine(tmp, "settings.json"), Path.Combine(tmp, ".claude.json"));
        File.WriteAllText(paths.ClaudeUserStatePath, """{"oauthAccount":{"accountUuid":"u-1","organizationUuid":"o-1","subscriptionType":"pro"}}""");
        File.WriteAllText(paths.ClaudeSettingsPath, """{"statusLine":{"type":"command","command":"CreditShow.StatusLineBridge.exe"}}""");

        var t0 = new DateTimeOffset(2026, 12, 10, 6, 32, 0, TimeSpan.Zero); // 14:32 CST
        var payloadText = ReadFixture("claude-statusline-full.json");
        var payloadBytes = Encoding.UTF8.GetBytes(payloadText);
        ClaudeStatusLineBridge.CaptureFromStdinBytes(payloadBytes, paths, t0, "logon-1");

        // Exact replay 1 hour later must not advance CapturedAtUtc.
        var t1 = t0.AddHours(1);
        ClaudeStatusLineBridge.CaptureFromStdinBytes(payloadBytes, paths, t1, "logon-1");
        var provider = new ClaudeProvider(paths, () => "logon-1", () => cst);
        var afterReplay = provider.ReadSnapshot(t1);
        AssertEqual(t0, afterReplay.CapturedAtUtc, "exact replay after 1h keeps original CapturedAtUtc");
        Assert(afterReplay.IsStale, "replayed reading is aged/stale after 1h");
        AssertEqual("上次 14:32", afterReplay.StatusBadge, "replayed reading keeps original badge");

        // Reordered keys with identical window metrics also preserve CapturedAtUtc.
        var reordered = """{"rate_limits":{"seven_day":{"resets_at":1797400000,"used_percentage":65.0},"five_hour":{"resets_at":1796886000,"used_percentage":28.0}}}""";
        ClaudeStatusLineBridge.CaptureFromStdinBytes(Encoding.UTF8.GetBytes(reordered), paths, t1.AddMinutes(5), "logon-1");
        AssertEqual(t0, provider.ReadSnapshot(t1.AddMinutes(5)).CapturedAtUtc, "reordered identical reading keeps CapturedAtUtc");

        // Changed usage updates CapturedAtUtc.
        var t2 = t1.AddMinutes(10);
        var updatedUsage = payloadText.Replace("28.0", "31.5", StringComparison.Ordinal);
        ClaudeStatusLineBridge.CaptureFromStdinBytes(Encoding.UTF8.GetBytes(updatedUsage), paths, t2, "logon-1");
        AssertEqual(t2, provider.ReadSnapshot(t2).CapturedAtUtc, "changed used_percentage updates CapturedAtUtc");

        // Changed resets_at with unchanged percentages also updates CapturedAtUtc.
        var t3 = t2.AddMinutes(10);
        var updatedReset = updatedUsage.Replace("1796886000", "1796904000", StringComparison.Ordinal);
        ClaudeStatusLineBridge.CaptureFromStdinBytes(Encoding.UTF8.GetBytes(updatedReset), paths, t3, "logon-1");
        AssertEqual(t3, provider.ReadSnapshot(t3).CapturedAtUtc, "changed resets_at updates CapturedAtUtc");

        // Same reading arriving under a different confirmed account records the new account's timestamp.
        var t4 = t3.AddMinutes(10);
        File.WriteAllText(paths.ClaudeUserStatePath, """{"oauthAccount":{"accountUuid":"u-2","organizationUuid":"o-2","subscriptionType":"max"}}""");
        ClaudeStatusLineBridge.CaptureFromStdinBytes(Encoding.UTF8.GetBytes(updatedReset), paths, t4, "logon-1");
        AssertEqual(t4, provider.ReadSnapshot(t4).CapturedAtUtc, "different account does not inherit prior CapturedAtUtc");
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
    return Task.CompletedTask;
});

await RunTest("CLAUDE_CONFIG_DIR directs Claude bridge detection, install, backup isolation, and restore", () =>
{
    var tmp = CreateTempDir();
    var savedConfigDir = Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR");
    try
    {
        var dataDir = Path.Combine(tmp, "data");
        var configDirA = Path.Combine(tmp, "claude-config-a");
        var configDirB = Path.Combine(tmp, "claude-config-b");
        Directory.CreateDirectory(configDirA);
        Directory.CreateDirectory(configDirB);
        var bridgeExe = Path.Combine(tmp, ClaudeStatusLineBridge.BridgeExecutableName);
        File.WriteAllText(bridgeExe, "");

        var settingsA = Path.Combine(configDirA, "settings.json");
        var userStateA = Path.Combine(configDirA, ".claude.json");
        File.WriteAllText(settingsA, """{"theme":"dark","statusLine":{"type":"command","command":"echo status-a","padding":1}}""", Encoding.UTF8);
        File.WriteAllText(userStateA, """{"oauthAccount":{"accountUuid":"u-dir-a","subscriptionType":"max"}}""", Encoding.UTF8);

        var settingsB = Path.Combine(configDirB, "settings.json");
        File.WriteAllText(settingsB, """{"statusLine":{"type":"command","command":"echo status-b","padding":4}}""", Encoding.UTF8);

        Environment.SetEnvironmentVariable("CLAUDE_CONFIG_DIR", configDirA);
        var pathsA = new CreditShowPaths(dataDir);
        AssertEqual(settingsA, pathsA.ClaudeSettingsPath, "settings path from CLAUDE_CONFIG_DIR");
        AssertEqual(userStateA, pathsA.ClaudeUserStatePath, "user state path from CLAUDE_CONFIG_DIR");

        var beforeA = ClaudeStatusLineBridge.InspectEnvironment(pathsA);
        Assert(beforeA.SettingsExists && beforeA.HasExistingOtherStatusLine && !beforeA.IsBridgeInstalled, "pre-install inspection in CLAUDE_CONFIG_DIR");
        Assert(beforeA.HasOAuthAccount && beforeA.PlanLabel == "max", "oauthAccount read from CLAUDE_CONFIG_DIR/.claude.json");

        Assert(ClaudeStatusLineBridge.Install(pathsA, bridgeExe).Success, "install in CLAUDE_CONFIG_DIR A");
        var afterInstallA = ClaudeStatusLineBridge.InspectEnvironment(pathsA);
        Assert(afterInstallA.IsBridgeInstalled && afterInstallA.HasBackup, "post-install inspection in CLAUDE_CONFIG_DIR A");

        // Installing in a second CLAUDE_CONFIG_DIR sharing the same DataDirectory preserves A's backup.
        Environment.SetEnvironmentVariable("CLAUDE_CONFIG_DIR", configDirB);
        var pathsB = new CreditShowPaths(dataDir);
        Assert(ClaudeStatusLineBridge.Install(pathsB, bridgeExe).Success, "install in CLAUDE_CONFIG_DIR B");

        Assert(ClaudeStatusLineBridge.Uninstall(pathsB).Success, "uninstall in CLAUDE_CONFIG_DIR B");
        var restoredB = JsonNode.Parse(File.ReadAllText(settingsB))!.AsObject();
        AssertEqual("echo status-b", restoredB["statusLine"]!["command"]!.GetValue<string>(), "original command B restored");
        AssertEqual(4, restoredB["statusLine"]!["padding"]!.GetValue<int>(), "original padding B restored");

        Environment.SetEnvironmentVariable("CLAUDE_CONFIG_DIR", configDirA);
        Assert(ClaudeStatusLineBridge.Uninstall(new CreditShowPaths(dataDir)).Success, "uninstall in CLAUDE_CONFIG_DIR A");
        var restoredA = JsonNode.Parse(File.ReadAllText(settingsA))!.AsObject();
        AssertEqual("echo status-a", restoredA["statusLine"]!["command"]!.GetValue<string>(), "original command A restored");
        AssertEqual(1, restoredA["statusLine"]!["padding"]!.GetValue<int>(), "original padding A restored");
        AssertEqual("dark", restoredA["theme"]!.GetValue<string>(), "unrelated setting A preserved");
        Assert(!ClaudeStatusLineBridge.InspectEnvironment(new CreditShowPaths(dataDir)).IsBridgeInstalled, "post-uninstall inspection reports not installed");
    }
    finally
    {
        Environment.SetEnvironmentVariable("CLAUDE_CONFIG_DIR", savedConfigDir);
        Directory.Delete(tmp, recursive: true);
    }
    return Task.CompletedTask;
});

await RunTest("Weekly-only 72% renders only the inner 7-day tray ring (summary and bitmap) while Antigravity keeps hiding Claude/GPT", async () =>
{
    await RunOnStaAsync(() =>
    {
        var weeklyOnly = new ProviderSnapshot
        {
            Service = ServiceId.Codex,
            DisplayName = "Codex",
            SourceLabel = CodexProvider.DefaultSource,
            State = ProviderState.Ok,
            CapturedAtUtc = baseNow,
            LastAttemptAtUtc = baseNow,
            Groups =
            [
                new QuotaGroupSnapshot
                {
                    Id = "codex",
                    Windows =
                    [
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.SevenDay,
                            DurationMinutes = QuotaMath.SevenDayMinutes,
                            ValueKind = QuotaValueKind.Percentage,
                            RemainingPercent = 72.0
                        }
                    ]
                }
            ]
        };

        var vm = new MainViewModel([ServiceId.Codex, ServiceId.Antigravity], () => baseNow, () => cst);
        vm.UpdateSnapshot(weeklyOnly);

        AssertEqual(TrayRingSeverity.Value, vm.TraySummary.Severity, "tray severity");
        Assert(vm.TraySummary.MinFiveHourFraction is null, "5h tray fraction must stay null for weekly-only payload");
        Assert(vm.TraySummary.MinSevenDayFraction is > 0.719 and < 0.721, $"7d tray fraction expected 0.72, got {vm.TraySummary.MinSevenDayFraction}");
        Assert(vm.TraySummary.MinRemainingFraction is > 0.719 and < 0.721, $"min tray fraction expected 0.72, got {vm.TraySummary.MinRemainingFraction}");
        AssertEqual("CreditShow · 最低剩余 72%", vm.TraySummary.TooltipText, "tray tooltip");

        var disc = vm.Discs.Single().Data;
        AssertEqual(RingVisualMode.Missing, disc.OuterRing.Mode, "disc outer 5h ring stays missing");
        AssertEqual(RingVisualMode.Value, disc.InnerRing.Mode, "disc inner 7d ring shows value");

        var (outerRatio, innerRatio) = TrayController.ResolveRingRatios(vm.TraySummary);
        Assert(outerRatio is null, "tray outer ratio must stay null when only 7d is present");
        Assert(innerRatio is > 0.719 and < 0.721, "tray inner ratio must be 0.72");

        // Custom-only summary (neither 5h nor 7d) still uses the outer ring fallback.
        var (customOuter, customInner) = TrayController.ResolveRingRatios(new TrayRingSummary(0.60, null, null, TrayRingSeverity.Value, "CreditShow · 最低剩余 60%"));
        Assert(customOuter is > 0.599 and < 0.601 && customInner is null, "custom-only maps to outer ring");

        // Pixel inspection of 256x256 dark-taskbar bitmap: outer ring stays at empty track alpha while inner ring draws the 72% arc.
        using var noDataBmp = TrayController.RenderTrayBitmap(new TrayRingSummary(null, null, null, TrayRingSeverity.NoData, "CreditShow"), 256, isLightTaskbar: false);
        using var weeklyBmp = TrayController.RenderTrayBitmap(vm.TraySummary, 256, isLightTaskbar: false);
        foreach (var angleDeg in new[] { -90.0, 0.0, 90.0, 150.0, 215.0 })
        {
            var (ox, oy) = SampleRingPoint(51.0, angleDeg);
            AssertEqual(noDataBmp.GetPixel(ox, oy).A, weeklyBmp.GetPixel(ox, oy).A, $"outer ring track pixel alpha unchanged at {angleDeg}deg");
        }

        var (iTopX, iTopY) = SampleRingPoint(25.5, -90.0);
        var (iRightX, iRightY) = SampleRingPoint(25.5, 0.0);
        var (iBottomX, iBottomY) = SampleRingPoint(25.5, 90.0);
        var (iGapX, iGapY) = SampleRingPoint(25.5, 225.0); // outside 72% (~259deg clockwise from -90deg -> ends at ~169deg)
        Assert(weeklyBmp.GetPixel(iTopX, iTopY).A >= 190, "inner 7d arc active at 12 o'clock");
        Assert(weeklyBmp.GetPixel(iRightX, iRightY).A >= 190, "inner 7d arc active at 3 o'clock");
        Assert(weeklyBmp.GetPixel(iBottomX, iBottomY).A >= 190, "inner 7d arc active at 6 o'clock");
        AssertEqual(noDataBmp.GetPixel(iGapX, iGapY).A, weeklyBmp.GetPixel(iGapX, iGapY).A, "inner 7d track uncovered past 72%");

        // Antigravity continues hiding shared Claude / GPT groups from both discs and tray summary.
        var agy = new ProviderSnapshot
        {
            Service = ServiceId.Antigravity,
            DisplayName = "Antigravity",
            SourceLabel = AntigravityProvider.DefaultSource,
            State = ProviderState.Ok,
            CapturedAtUtc = baseNow,
            LastAttemptAtUtc = baseNow,
            Groups =
            [
                new QuotaGroupSnapshot
                {
                    Id = "gemini",
                    Name = "Gemini Models",
                    Windows = [new QuotaWindowSnapshot { WindowKind = QuotaWindowKind.SevenDay, DurationMinutes = QuotaMath.SevenDayMinutes, RemainingPercent = 90.0 }]
                },
                new QuotaGroupSnapshot
                {
                    Id = "claude-gpt-shared",
                    Name = "Claude / GPT",
                    Windows = [new QuotaWindowSnapshot { WindowKind = QuotaWindowKind.FiveHour, DurationMinutes = QuotaMath.FiveHourMinutes, RemainingPercent = 10.0 }]
                }
            ]
        };
        vm.UpdateSnapshot(agy);
        AssertEqual(2, vm.Discs.Count, "Claude/GPT shared group hidden from Antigravity discs");
        Assert(vm.Discs.All(d => !d.Data.Detail.Title.Contains("Claude", StringComparison.OrdinalIgnoreCase) && !d.Data.Detail.Title.Contains("GPT", StringComparison.OrdinalIgnoreCase)), "no Claude/GPT Antigravity disc rendered");
        Assert(vm.TraySummary.MinFiveHourFraction is null, "hidden Antigravity Claude/GPT 5h window excluded from tray summary");
    });
});

await RunTest("LaunchAtStartup defaults to true and StartupRegistration writes, updates, skips dotnet.exe, and removes Run entries", () =>
{
    Assert(new AppSettings().LaunchAtStartup, "LaunchAtStartup defaults to true");
    var legacy = JsonSerializer.Deserialize<AppSettings>("""{"topmost":false,"snapToEdge":true}""", AtomicJsonStore.SerializerOptions)!;
    Assert(legacy.LaunchAtStartup, "legacy settings without launchAtStartup default to true");
    var disabled = JsonSerializer.Deserialize<AppSettings>("""{"launchAtStartup":false}""", AtomicJsonStore.SerializerOptions)!;
    Assert(!disabled.LaunchAtStartup, "explicit launchAtStartup=false is preserved");

    Assert(StartupRegistration.ResolveExecutablePath(@"C:\Program Files\dotnet\dotnet.exe") is null, "dotnet.exe host must not be registered");

    var testSubKey = $@"Software\CreditShowTests_{Guid.NewGuid():N}";
    var exePathA = @"C:\Apps\CreditShow A\CreditShow.exe";
    var exePathB = @"C:\Apps\CreditShow B\CreditShow.exe";
    try
    {
        Assert(!StartupRegistration.IsEnabled(exePathA, testSubKey), "initially disabled");
        Assert(StartupRegistration.TrySetEnabled(true, exePathA, out var err1, testSubKey) && err1 is null, $"enable A: {err1}");
        Assert(StartupRegistration.IsEnabled(exePathA, testSubKey), "enabled for A");
        Assert(!StartupRegistration.IsEnabled(exePathB, testSubKey), "path mismatch reports false for B");

        using (var key = Registry.CurrentUser.OpenSubKey(testSubKey, writable: false)!)
        {
            AssertEqual($"\"{exePathA}\"", key.GetValue(StartupRegistration.DefaultValueName) as string, "quoted Run command written");
        }

        Assert(StartupRegistration.TrySetEnabled(true, exePathB, out var err2, testSubKey) && err2 is null, $"update to B: {err2}");
        Assert(StartupRegistration.IsEnabled(exePathB, testSubKey), "updated to B");

        Assert(StartupRegistration.TrySetEnabled(false, exePathB, out var err3, testSubKey) && err3 is null, $"disable: {err3}");
        Assert(!StartupRegistration.IsEnabled(exePathB, testSubKey), "removed after disable");
        Assert(StartupRegistration.TrySetEnabled(false, exePathB, out var err4, testSubKey) && err4 is null, $"idempotent disable: {err4}");
    }
    finally
    {
        Registry.CurrentUser.DeleteSubKeyTree(testSubKey, throwOnMissingSubKey: false);
    }

    return Task.CompletedTask;
});

await RunTest("Detail panel surfaces formatted subscription badges, supports Antigravity manual tier fallback, and omits Gemini Models from title", async () =>
{
    AssertEqual("Pro", AppSettings.NormalizeAntigravityPlanLabel(" pro "), "normalize manual tier");
    AssertEqual("Ultra", AppSettings.NormalizeAntigravityPlanLabel("ULTRA"), "normalize uppercase manual tier");
    Assert(AppSettings.NormalizeAntigravityPlanLabel("") is null, "empty manual tier clears override");
    Assert(AppSettings.NormalizeAntigravityPlanLabel("invalid") is null, "unknown manual tier rejected");

    var unknownTierJson = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "tier": "unknown",
          "groups": [
            { "name": "Gemini Models", "buckets": [{ "window": "5h", "remaining_fraction": 0.5 }] }
          ]
        }
      }
    }
    """;
    Assert(AntigravityProvider.ParseUsageJson(unknownTierJson, baseNow).PlanLabel is null, "unknown tier ignored");

    await RunOnStaAsync(() =>
    {
        var codexSnap = CodexProvider.ParseRateLimitsJson(ReadFixture("codex-used-28.json"), capturedAtUtc: baseNow);
        var agyNoTier = AntigravityProvider.ParseUsageJson(ReadFixture("agy-shared-groups.json"), baseNow);
        var vm = new MainViewModel([ServiceId.Codex, ServiceId.Antigravity, ServiceId.Claude], () => baseNow, () => cst);
        vm.UpdateSnapshots([codexSnap, agyNoTier]);

        var codexDetail = vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Codex).Data.Detail;
        AssertEqual("Codex", codexDetail.Title, "Codex title");
        AssertEqual("Plus", codexDetail.PlanBadge, "Codex plan badge");
        AssertEqual(System.Windows.Visibility.Visible, codexDetail.PlanBadgeVisibility, "Codex plan badge visible");

        var agyDefault = vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Antigravity).Data.Detail;
        AssertEqual("Antigravity", agyDefault.Title, "Antigravity omits Gemini Models suffix");
        Assert(agyDefault.PlanBadge is null, "Antigravity defaults to hidden when CLI omits tier");
        AssertEqual(System.Windows.Visibility.Collapsed, agyDefault.PlanBadgeVisibility, "default Antigravity badge collapsed");

        // Selecting a manual tier displays it immediately without affecting Codex.
        vm.SetAntigravityPlanOverride("pro");
        var agyManual = vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Antigravity).Data.Detail;
        AssertEqual("Pro", agyManual.PlanBadge, "manual Antigravity tier displayed");
        AssertEqual(System.Windows.Visibility.Visible, agyManual.PlanBadgeVisibility, "manual Antigravity badge visible");

        // Official Antigravity plan label takes precedence over manual override when present.
        vm.UpdateSnapshot(agyNoTier with { PlanLabel = "ultra" });
        AssertEqual("Ultra", vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Antigravity).Data.Detail.PlanBadge, "provider tier overrides manual fallback");

        // Signed-out Antigravity hides even the manual tier override.
        vm.UpdateSnapshot(new ProviderSnapshot
        {
            Service = ServiceId.Antigravity,
            DisplayName = "Antigravity",
            State = ProviderState.NotSignedIn,
            StatusBadge = "未登录"
        });
        Assert(vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Antigravity).Data.Detail.PlanBadge is null, "signed-out Antigravity hides manual tier");

        // Clearing the override restores hidden state.
        vm.UpdateSnapshot(agyNoTier);
        vm.SetAntigravityPlanOverride(null);
        Assert(vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Antigravity).Data.Detail.PlanBadge is null, "cleared manual tier hidden");

        // Preserves mixed-case plan names and collapses blank/unknown labels.
        AssertEqual("Google AI Ultra", MainViewModel.FormatPlanBadge("Google AI Ultra"), "preserve mixed case");
        AssertEqual("Pro", MainViewModel.FormatPlanBadge("PRO"), "uppercase normalized");
        Assert(MainViewModel.FormatPlanBadge("unknown") is null, "unknown badge hidden");
        Assert(MainViewModel.FormatPlanBadge("   ") is null, "blank badge hidden");

        // Multi-group non-Gemini Antigravity discs still keep distinct group names.
        var multiAgy = AntigravityProvider.ParseUsageJson(ReadFixture("agy-count-and-remaining.json"), baseNow);
        vm.UpdateSnapshot(multiAgy);
        var agyTitles = vm.Discs.Where(d => d.Data.Key.Service == ServiceId.Antigravity).Select(d => d.Data.Detail.Title).ToArray();
        AssertEqual("Antigravity · Shared Alpha / Beta", agyTitles[0], "multi-group title 1");
        AssertEqual("Antigravity · Model CountOnly", agyTitles[1], "multi-group title 2");
    });
});

await RunTest("AppVersion parses SemVer tags and orders stable releases above prereleases", () =>
{
    Assert(AppUpdater.IsNewerVersion("1.0.0", "v1.0.1"), "patch bump");
    Assert(AppUpdater.IsNewerVersion("v1.0.9", "1.1.0"), "minor bump");
    Assert(AppUpdater.IsNewerVersion("1.0.0-beta.1", "1.0.0"), "stable > prerelease");
    Assert(!AppUpdater.IsNewerVersion("1.0.0", "1.0.0+abc123"), "build metadata equal");
    Assert(!AppUpdater.IsNewerVersion("1.2.0", "1.1.9"), "older not newer");
    Assert(!AppVersion.TryParse("not-a-version", out _), "invalid rejected");
    AssertEqual("1.0.3", AppUpdater.GetCurrentVersion(typeof(CreditShow.App).Assembly), "app assembly version is 1.0.3");
    return Task.CompletedTask;
});

await RunTest("AppUpdater checks GitHub Releases API, picks win-x64 zip, and falls back on rate limit", async () =>
{
    const string releaseJson = """
    {
      "tag_name": "v1.1.0",
      "name": "CreditShow v1.1.0",
      "body": "- 新增联网更新\n- 修复若干细节",
      "html_url": "https://github.com/Syenzzz/CreditShow/releases/tag/v1.1.0",
      "draft": false,
      "prerelease": false,
      "published_at": "2026-12-12T08:00:00Z",
      "assets": [
        {
          "name": "CreditShow-v1.1.0-arm64.zip",
          "size": 1000,
          "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.1.0/CreditShow-v1.1.0-arm64.zip"
        },
        {
          "name": "CreditShow-v1.1.0-win-x64.zip",
          "size": 2048,
          "digest": "sha256:abcdef0123456789",
          "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.1.0/CreditShow-v1.1.0-win-x64.zip"
        }
      ]
    }
    """;

    using var okClient = new HttpClient(new StubHttpHandler(_ => new HttpResponseMessage(HttpStatusCode.OK)
    {
        Content = new StringContent(releaseJson, Encoding.UTF8, "application/json")
    }));
    var updater = new AppUpdater(okClient);
    var result = await updater.CheckForUpdatesAsync("1.0.0");
    AssertEqual(UpdateCheckStatus.UpdateAvailable, result.Status, "update available");
    Assert(result.Release is not null, "release parsed");
    AssertEqual("v1.1.0", result.Release!.TagName, "tag");
    AssertEqual("CreditShow-v1.1.0-win-x64.zip", result.Release.AssetName, "win-x64 asset selected");
    AssertEqual("abcdef0123456789", result.Release.ExpectedSha256, "sha256 digest parsed");

    var upToDate = await updater.CheckForUpdatesAsync("1.1.0");
    AssertEqual(UpdateCheckStatus.UpToDate, upToDate.Status, "same version up to date");

    // Rate-limit fallback reads redirected /releases/tag/v1.2.0 URL
    using var fallbackClient = new HttpClient(new StubHttpHandler(req =>
    {
        if (req.RequestUri!.AbsoluteUri.Contains("api.github.com", StringComparison.OrdinalIgnoreCase))
        {
            return new HttpResponseMessage(HttpStatusCode.Forbidden);
        }

        var response = new HttpResponseMessage(HttpStatusCode.OK)
        {
            RequestMessage = new HttpRequestMessage(HttpMethod.Get, "https://github.com/Syenzzz/CreditShow/releases/tag/v1.2.0")
        };
        return response;
    }));
    var fallbackUpdater = new AppUpdater(fallbackClient);
    var fallbackResult = await fallbackUpdater.CheckForUpdatesAsync("1.0.0");
    AssertEqual(UpdateCheckStatus.UpdateAvailable, fallbackResult.Status, "fallback available");
    AssertEqual("v1.2.0", fallbackResult.Release!.TagName, "fallback tag");
    Assert(fallbackResult.Release.DownloadUrl is null, "fallback has no direct zip url");

    // Rate-limit fallback reads static latest.json manifest when present (preserving notes, size, URL, and SHA-256)
    const string manifestJson = """
    {
      "tag_name": "v1.3.0",
      "name": "CreditShow v1.3.0",
      "body": "- 静态清单免限流更新",
      "html_url": "https://github.com/Syenzzz/CreditShow/releases/tag/v1.3.0",
      "draft": false,
      "prerelease": false,
      "published_at": "2026-12-13T08:00:00Z",
      "assets": [
        {
          "name": "CreditShow-v1.3.0-win-x64.zip",
          "size": 4096,
          "digest": "sha256:1111111111111111111111111111111111111111111111111111111111111111",
          "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.3.0/CreditShow-v1.3.0-win-x64.zip"
        }
      ]
    }
    """;
    using var manifestClient = new HttpClient(new StubHttpHandler(req =>
    {
        var url = req.RequestUri!.AbsoluteUri;
        if (url.Contains("api.github.com", StringComparison.OrdinalIgnoreCase))
        {
            return new HttpResponseMessage(HttpStatusCode.Forbidden);
        }

        if (url.EndsWith("/latest.json", StringComparison.OrdinalIgnoreCase))
        {
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(manifestJson, Encoding.UTF8, "application/json")
            };
        }

        return new HttpResponseMessage(HttpStatusCode.NotFound);
    }));
    var manifestResult = await new AppUpdater(manifestClient).CheckForUpdatesAsync("1.0.1");
    AssertEqual(UpdateCheckStatus.UpdateAvailable, manifestResult.Status, "manifest fallback available");
    AssertEqual("v1.3.0", manifestResult.Release!.TagName, "manifest tag");
    AssertEqual("- 静态清单免限流更新", manifestResult.Release.ReleaseNotes, "manifest release notes");
    AssertEqual(4096L, manifestResult.Release.AssetSizeBytes, "manifest asset size");
    AssertEqual("1111111111111111111111111111111111111111111111111111111111111111", manifestResult.Release.ExpectedSha256, "manifest sha256");
    AssertEqual("https://github.com/Syenzzz/CreditShow/releases/download/v1.3.0/CreditShow-v1.3.0-win-x64.zip", manifestResult.Release.DownloadUrl, "manifest download url");

    // When latest.json is absent (404), redirect fallback inspects expanded_assets and pairs win-x64 zip with its own SHA-256
    const string armSha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const string x64Sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    const string expandedHtml = $$"""
    <ul>
      <li>
        <a href="https://evil.example/Syenzzz/CreditShow/releases/download/v1.4.0/CreditShow-v1.4.0-win-x64.zip">evil</a>
        <span>sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc</span>
      </li>
      <li>
        <a href="/Syenzzz/CreditShow/releases/download/v1.4.0/CreditShow-v1.4.0-arm64.zip">arm64</a>
        <span>sha256:{{armSha}}</span>
      </li>
      <li>
        <a href="/Syenzzz/CreditShow/releases/download/v1.4.0/CreditShow-v1.4.0-win-x64.zip">x64</a>
        <span>sha256:{{x64Sha}}</span>
      </li>
      <li>
        <a href="/Syenzzz/CreditShow/archive/refs/tags/v1.4.0.zip">source</a>
      </li>
    </ul>
    """;
    using var expandedClient = new HttpClient(new StubHttpHandler(req =>
    {
        var url = req.RequestUri!.AbsoluteUri;
        if (url.Contains("api.github.com", StringComparison.OrdinalIgnoreCase))
        {
            return new HttpResponseMessage(HttpStatusCode.TooManyRequests);
        }

        if (url.EndsWith("/latest.json", StringComparison.OrdinalIgnoreCase))
        {
            return new HttpResponseMessage(HttpStatusCode.NotFound);
        }

        if (url.Contains("/releases/expanded_assets/v1.4.0", StringComparison.OrdinalIgnoreCase))
        {
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(expandedHtml, Encoding.UTF8, "text/html")
            };
        }

        return new HttpResponseMessage(HttpStatusCode.OK)
        {
            RequestMessage = new HttpRequestMessage(HttpMethod.Get, "https://github.com/Syenzzz/CreditShow/releases/tag/v1.4.0")
        };
    }));
    var expandedResult = await new AppUpdater(expandedClient).CheckForUpdatesAsync("1.0.1");
    AssertEqual(UpdateCheckStatus.UpdateAvailable, expandedResult.Status, "expanded_assets fallback available");
    AssertEqual("v1.4.0", expandedResult.Release!.TagName, "expanded_assets tag");
    AssertEqual("CreditShow-v1.4.0-win-x64.zip", expandedResult.Release.AssetName, "expanded_assets selects win-x64 zip");
    AssertEqual("https://github.com/Syenzzz/CreditShow/releases/download/v1.4.0/CreditShow-v1.4.0-win-x64.zip", expandedResult.Release.DownloadUrl, "expanded_assets download url");
    AssertEqual(x64Sha, expandedResult.Release.ExpectedSha256, "expanded_assets pairs matching sha256");
});

await RunTest("AppUpdater verifies SHA-256, blocks Zip Slip, and prepares clean self-update payload", async () =>
{
    var root = CreateTempDir();
    try
    {
        var updatesRoot = Path.Combine(root, "updates");
        var targetDir = Path.Combine(root, "app");
        Directory.CreateDirectory(targetDir);
        File.WriteAllText(Path.Combine(targetDir, "CreditShow.exe"), "old-binary");
        Directory.CreateDirectory(Path.Combine(targetDir, "sub"));
        File.WriteAllText(Path.Combine(targetDir, "sub", "data.txt"), "old-sub");

        // Build a valid nested-root zip package
        var validZipBytes = BuildZipBytes(
            ("CreditShow-v1.1.0-win-x64/CreditShow.exe", "new-binary"),
            ("CreditShow-v1.1.0-win-x64/sub/data.txt", "new-sub"));
        var validSha = Convert.ToHexString(SHA256.HashData(validZipBytes)).ToLowerInvariant();

        using var downloadClient = new HttpClient(new StubHttpHandler(_ => new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new ByteArrayContent(validZipBytes)
        }));
        var updater = new AppUpdater(downloadClient);

        // SHA-256 mismatch must throw
        var badRelease = new ReleaseUpdateInfo(
            "v1.1.0", "1.1.0", "v1.1.0", "", "https://github.com/Syenzzz/CreditShow/releases/tag/v1.1.0",
            "https://github.com/Syenzzz/CreditShow/releases/download/v1.1.0/CreditShow-v1.1.0-win-x64.zip",
            "CreditShow-v1.1.0-win-x64.zip", validZipBytes.Length, "0000000000000000", null);
        var shaFailed = false;
        try
        {
            await updater.DownloadAndPrepareUpdateAsync(badRelease, updatesRoot, targetDir);
        }
        catch (InvalidDataException)
        {
            shaFailed = true;
        }
        Assert(shaFailed, "mismatched sha256 must fail");

        // Valid SHA-256 prepares staging + UTF-8 BOM script
        var goodRelease = badRelease with { ExpectedSha256 = validSha };
        var prepared = await updater.DownloadAndPrepareUpdateAsync(goodRelease, updatesRoot, targetDir);
        Assert(File.Exists(Path.Combine(prepared.StagingDirectory, "CreditShow.exe")), "nested payload resolved");
        Assert(File.Exists(prepared.ScriptPath), "apply-update.ps1 written");
        var scriptBytes = File.ReadAllBytes(prepared.ScriptPath);
        Assert(scriptBytes.Length >= 3 && scriptBytes[0] == 0xEF && scriptBytes[1] == 0xBB && scriptBytes[2] == 0xBF, "ps1 has UTF-8 BOM");

        // Zip Slip archive must be rejected
        var evilZipPath = Path.Combine(root, "evil.zip");
        File.WriteAllBytes(evilZipPath, BuildZipBytes(("../escaped.txt", "pwn")));
        var slipBlocked = false;
        try
        {
            AppUpdater.ExtractZipSafely(evilZipPath, Path.Combine(root, "extract"));
        }
        catch (InvalidDataException)
        {
            slipBlocked = true;
        }
        Assert(slipBlocked, "zip slip must be rejected");
    }
    finally
    {
        try { Directory.Delete(root, recursive: true); } catch { }
    }
});

await RunTest("AppUpdater resolves matching self-contained patch or framework package and downloads large packages via ranged segments", async () =>
{
    var root = CreateTempDir();
    try
    {
        const string fullManifest = """
        {
          "tag_name": "v1.5.0",
          "name": "CreditShow v1.5.0",
          "body": "- 增量更新与并发下载",
          "html_url": "https://github.com/Syenzzz/CreditShow/releases/tag/v1.5.0",
          "draft": false,
          "prerelease": false,
          "patch_package": {
            "name": "patch-v1.5.0-x64.zip",
            "size": 307200,
            "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.5.0/patch-v1.5.0-x64.zip",
            "runtime_signature": "CreditShow:Microsoft.NETCore.App=10.0.13;Microsoft.WindowsDesktop.App=10.0.13|Bridge:Microsoft.NETCore.App=10.0.13"
          },
          "framework_package": {
            "name": "CreditShow-v1.5.0-win-x64-framework.zip",
            "size": 296960,
            "digest": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.5.0/CreditShow-v1.5.0-win-x64-framework.zip",
            "tfm": "net10.0"
          },
          "assets": [
            {
              "name": "patch-v1.5.0-x64.zip",
              "size": 307200,
              "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.5.0/patch-v1.5.0-x64.zip"
            },
            {
              "name": "CreditShow-v1.5.0-win-x64.zip",
              "size": 52428800,
              "digest": "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
              "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.5.0/CreditShow-v1.5.0-win-x64.zip"
            }
          ]
        }
        """;

        using var doc = JsonDocument.Parse(fullManifest);
        var release = AppUpdater.ParseLatestReleaseJson(doc.RootElement)!;
        AssertEqual("CreditShow-v1.5.0-win-x64.zip", release.AssetName, "full release asset ignores patch-* zip");

        var scMatch = Path.Combine(root, "sc-match");
        Directory.CreateDirectory(scMatch);
        File.WriteAllText(Path.Combine(scMatch, "coreclr.dll"), "");
        File.WriteAllText(Path.Combine(scMatch, "CreditShow.runtimeconfig.json"), """{"runtimeOptions":{"tfm":"net10.0","includedFrameworks":[{"name":"Microsoft.WindowsDesktop.App","version":"10.0.13"},{"name":"Microsoft.NETCore.App","version":"10.0.13"}]}}""");
        File.WriteAllText(Path.Combine(scMatch, "CreditShow.StatusLineBridge.runtimeconfig.json"), """{"runtimeOptions":{"tfm":"net10.0","includedFrameworks":[{"name":"Microsoft.NETCore.App","version":"10.0.13"}]}}""");
        var pickedPatch = AppUpdater.ResolvePackageForDirectory(release, scMatch);
        Assert(pickedPatch.IsIncremental, "matching self-contained runtime picks patch");
        AssertEqual("patch-v1.5.0-x64.zip", pickedPatch.AssetName, "matching patch name");

        var scMismatch = Path.Combine(root, "sc-mismatch");
        Directory.CreateDirectory(scMismatch);
        File.WriteAllText(Path.Combine(scMismatch, "coreclr.dll"), "");
        File.WriteAllText(Path.Combine(scMismatch, "CreditShow.runtimeconfig.json"), """{"runtimeOptions":{"tfm":"net10.0","includedFrameworks":[{"name":"Microsoft.NETCore.App","version":"10.0.12"},{"name":"Microsoft.WindowsDesktop.App","version":"10.0.12"}]}}""");
        File.WriteAllText(Path.Combine(scMismatch, "CreditShow.StatusLineBridge.runtimeconfig.json"), """{"runtimeOptions":{"tfm":"net10.0","includedFrameworks":[{"name":"Microsoft.NETCore.App","version":"10.0.12"}]}}""");
        var pickedFull = AppUpdater.ResolvePackageForDirectory(release, scMismatch);
        Assert(!pickedFull.IsIncremental, "mismatched runtime falls back to full package");
        AssertEqual("CreditShow-v1.5.0-win-x64.zip", pickedFull.AssetName, "mismatched full name");

        var fxMatch = Path.Combine(root, "fx-match");
        Directory.CreateDirectory(fxMatch);
        File.WriteAllText(Path.Combine(fxMatch, "CreditShow.runtimeconfig.json"), """{"runtimeOptions":{"tfm":"net10.0","frameworks":[{"name":"Microsoft.NETCore.App","version":"10.0.0"}]}}""");
        File.WriteAllText(Path.Combine(fxMatch, "CreditShow.StatusLineBridge.runtimeconfig.json"), """{"runtimeOptions":{"tfm":"net10.0","framework":{"name":"Microsoft.NETCore.App","version":"10.0.0"}}}""");
        var pickedFx = AppUpdater.ResolvePackageForDirectory(release, fxMatch);
        Assert(pickedFx.IsIncremental, "framework-dependent install picks framework package");
        AssertEqual("CreditShow-v1.5.0-win-x64-framework.zip", pickedFx.AssetName, "framework package name");

        // Build a >2 MB uncompressed zip payload to exercise 4-way HTTP Range download and SHA-256 verification.
        var bigPayload = new byte[2_400_000];
        new Random(42).NextBytes(bigPayload);
        byte[] bigZipBytes;
        using (var ms = new MemoryStream())
        {
            using (var archive = new ZipArchive(ms, ZipArchiveMode.Create, leaveOpen: true))
            {
                var exeEntry = archive.CreateEntry("CreditShow.exe", CompressionLevel.NoCompression);
                using var s = exeEntry.Open();
                s.Write(bigPayload, 0, bigPayload.Length);
            }
            bigZipBytes = ms.ToArray();
        }
        var bigSha = Convert.ToHexString(SHA256.HashData(bigZipBytes)).ToLowerInvariant();

        var rangedRequests = 0;
        var headRequests = 0;
        using var rangedClient = new HttpClient(new StubHttpHandler(req =>
        {
            if (req.Method == HttpMethod.Head)
            {
                Interlocked.Increment(ref headRequests);
                var head = new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new ByteArrayContent([])
                };
                head.Content.Headers.ContentLength = bigZipBytes.Length;
                head.Headers.AcceptRanges.Add("bytes");
                head.Headers.ETag = new System.Net.Http.Headers.EntityTagHeaderValue("\"zip-v150\"");
                return head;
            }

            if (req.Headers.Range?.Ranges.FirstOrDefault() is { From: { } from, To: { } to })
            {
                Interlocked.Increment(ref rangedRequests);
                AssertEqual("\"zip-v150\"", req.Headers.IfMatch.FirstOrDefault()?.Tag, "ranged request includes strong ETag If-Match");
                var slice = bigZipBytes.AsSpan((int)from, (int)(to - from + 1)).ToArray();
                var partial = new HttpResponseMessage(HttpStatusCode.PartialContent)
                {
                    Content = new ByteArrayContent(slice)
                };
                partial.Content.Headers.ContentRange = new System.Net.Http.Headers.ContentRangeHeaderValue(from, to, bigZipBytes.Length);
                return partial;
            }

            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(bigZipBytes) };
        }));

        var rangedRelease = new ReleaseUpdateInfo(
            "v1.5.0", "1.5.0", "v1.5.0", "", "https://github.com/Syenzzz/CreditShow/releases/tag/v1.5.0",
            "https://github.com/Syenzzz/CreditShow/releases/download/v1.5.0/CreditShow-v1.5.0-win-x64.zip",
            "CreditShow-v1.5.0-win-x64.zip", bigZipBytes.Length, bigSha, null);
        var preparedRanged = await new AppUpdater(rangedClient).DownloadAndPrepareUpdateAsync(
            rangedRelease, Path.Combine(root, "upd-ranged"), scMismatch);
        AssertEqual(1, headRequests, "HEAD probe issued once");
        AssertEqual(4, rangedRequests, "4 parallel HTTP Range segments requested");
        Assert(File.ReadAllBytes(Path.Combine(preparedRanged.StagingDirectory, "CreditShow.exe")).AsSpan().SequenceEqual(bigPayload), "reconstructed payload matches byte for byte");

        // Server that advertises Accept-Ranges on HEAD but ignores Range (returns 200) falls back cleanly to single stream.
        var fullGets = 0;
        using var singleFallbackClient = new HttpClient(new StubHttpHandler(req =>
        {
            if (req.Method == HttpMethod.Head)
            {
                var head = new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent([]) };
                head.Content.Headers.ContentLength = bigZipBytes.Length;
                head.Headers.AcceptRanges.Add("bytes");
                return head;
            }

            if (req.Headers.Range is null)
            {
                Interlocked.Increment(ref fullGets);
            }

            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(bigZipBytes) };
        }));
        var preparedFallback = await new AppUpdater(singleFallbackClient).DownloadAndPrepareUpdateAsync(
            rangedRelease, Path.Combine(root, "upd-fallback"), scMismatch);
        AssertEqual(1, fullGets, "falls back cleanly to single full GET when Range returns 200");
        Assert(File.ReadAllBytes(Path.Combine(preparedFallback.StagingDirectory, "CreditShow.exe")).AsSpan().SequenceEqual(bigPayload), "single-stream fallback payload intact");
    }
    finally
    {
        try { Directory.Delete(root, recursive: true); } catch { }
    }
});

await RunTest("Detail window progress bars mirror ring layer modes, hide count-only indeterminate bars, and render pill fill pixels", async () =>
{
    await RunOnStaAsync(() =>
    {
        var vm = new MainViewModel([ServiceId.Codex, ServiceId.Antigravity], () => baseNow, () => cst);
        var codexSnap = CodexProvider.ParseRateLimitsJson(ReadFixture("codex-used-28.json"), capturedAtUtc: baseNow);
        var countAgy = AntigravityProvider.ParseUsageJson(ReadFixture("agy-count-and-remaining.json"), baseNow);
        vm.UpdateSnapshots([codexSnap, countAgy]);

        var codexDisc = vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Codex).Data;
        var row5 = codexDisc.Detail.Windows[0];
        var row7 = codexDisc.Detail.Windows[1];
        AssertEqual("5 小时限额", row5.Label, "5h window label");
        AssertEqual("周限额", row7.Label, "7d window label");
        AssertEqual("3 小时后重置", row5.ResetText, "5h countdown reset text");
        AssertEqual(codexDisc.OuterRing, row5.Bar, "5h bar matches outer ring state");
        AssertEqual(codexDisc.InnerRing, row7.Bar, "7d bar matches inner ring state");
        AssertEqual(System.Windows.Visibility.Visible, row5.BarVisibility, "5h bar visible");
        AssertEqual(System.Windows.Visibility.Visible, row7.BarVisibility, "7d bar visible");

        var exhaustedSnap = CodexProvider.ParseRateLimitsJson(ReadFixture("codex-zero-exhausted.json"), capturedAtUtc: baseNow);
        vm.UpdateSnapshot(exhaustedSnap);
        var exhaustedWindows = vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Codex).Data.Detail.Windows;
        AssertEqual(RingVisualMode.Exhausted, exhaustedWindows[0].Bar.Mode, "0% maps to Exhausted bar");
        AssertEqual(RingVisualMode.Value, exhaustedWindows[1].Bar.Mode, "<1% stays Value bar");
        Assert(exhaustedWindows[1].Bar.Fraction is > 0.0 and < 0.01, "sub-1% fraction preserved");

        var weeklyOnlySnap = CodexProvider.ParseRateLimitsJson(ReadFixture("codex-weekly-only.json"), capturedAtUtc: baseNow);
        vm.UpdateSnapshot(weeklyOnlySnap);
        var weeklyWindows = vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Codex).Data.Detail.Windows;
        AssertEqual(RingVisualMode.Missing, weeklyWindows[0].Bar.Mode, "missing 5h maps to Missing bar");
        AssertEqual(RingVisualMode.Value, weeklyWindows[1].Bar.Mode, "weekly 7d maps to Value bar");

        var pendingSnap = new ProviderSnapshot
        {
            Service = ServiceId.Codex,
            DisplayName = "Codex",
            State = ProviderState.Stale,
            IsStale = true,
            CapturedAtUtc = baseNow.AddHours(-2),
            Groups =
            [
                new QuotaGroupSnapshot
                {
                    Id = "codex",
                    Windows =
                    [
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.FiveHour,
                            DurationMinutes = QuotaMath.FiveHourMinutes,
                            RemainingPercent = 50.0,
                            ResetsAtUtc = baseNow.AddMinutes(-5)
                        }
                    ]
                }
            ]
        };
        vm.UpdateSnapshot(pendingSnap);
        var pendingRow = vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Codex).Data.Detail.Windows[0];
        AssertEqual(RingVisualMode.PendingReset, pendingRow.Bar.Mode, "past reset maps to PendingReset bar");
        AssertEqual("待更新", pendingRow.ValueText, "pending reset text");
        Assert(pendingRow.ResetText is null, "pending reset hides reset line");

        var elapsedSnap = new ProviderSnapshot
        {
            Service = ServiceId.Codex,
            DisplayName = "Codex",
            State = ProviderState.Ok,
            CapturedAtUtc = baseNow,
            Groups =
            [
                new QuotaGroupSnapshot
                {
                    Id = "codex",
                    Windows =
                    [
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.FiveHour,
                            DurationMinutes = QuotaMath.FiveHourMinutes,
                            RemainingPercent = 50.0,
                            ResetsAtUtc = baseNow.AddMinutes(-5)
                        }
                    ]
                }
            ]
        };
        vm.UpdateSnapshot(elapsedSnap);
        AssertEqual("已过重置时间", vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Codex).Data.Detail.Windows[0].ResetText, "already-elapsed captured reset keeps label without duplicate suffix");

        var countWithTotal = vm.Discs.Single(d => d.Data.Detail.Title == "Antigravity · Shared Alpha / Beta").Data.Detail.Windows.Single(w => w.Label == "1 天剩余");
        AssertEqual(RingVisualMode.Value, countWithTotal.Bar.Mode, "count with total renders Value bar");
        AssertEqual(System.Windows.Visibility.Visible, countWithTotal.BarVisibility, "count with total bar visible");

        var countOnlyDisc = vm.Discs.Single(d => d.Data.Detail.Title == "Antigravity · Model CountOnly").Data;
        var countOnly = countOnlyDisc.Detail.Windows.Single(w => w.Label == "周限额");
        AssertEqual(RingVisualMode.Hidden, countOnly.Bar.Mode, "count-only without total hides bar");
        AssertEqual(System.Windows.Visibility.Collapsed, countOnly.BarVisibility, "count-only bar collapsed");
        AssertEqual(RingVisualMode.Missing, countOnlyDisc.InnerRing.Mode, "count-only side ring remains Missing");

        var countEdgeSnap = new ProviderSnapshot
        {
            Service = ServiceId.Antigravity,
            DisplayName = "Antigravity",
            State = ProviderState.Ok,
            CapturedAtUtc = baseNow.AddHours(-1),
            Groups =
            [
                new QuotaGroupSnapshot
                {
                    Id = "count-edges",
                    Name = "Count Edges",
                    Windows =
                    [
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.FiveHour,
                            DurationMinutes = QuotaMath.FiveHourMinutes,
                            ValueKind = QuotaValueKind.Count,
                            RemainingCount = 0,
                            TotalCount = 0,
                            IsExhausted = true,
                            ResetsAtUtc = baseNow.AddHours(1)
                        },
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.SevenDay,
                            DurationMinutes = QuotaMath.SevenDayMinutes,
                            ValueKind = QuotaValueKind.Count,
                            RemainingCount = 5,
                            TotalCount = null,
                            ResetsAtUtc = baseNow.AddMinutes(-5)
                        }
                    ]
                }
            ]
        };
        vm.UpdateSnapshot(countEdgeSnap);
        var countEdgeDisc = vm.Discs.Single(d => d.Data.Key.Service == ServiceId.Antigravity).Data;
        AssertEqual(RingVisualMode.Hidden, countEdgeDisc.Detail.Windows[0].Bar.Mode, "zero count without positive total hides detail bar");
        AssertEqual(System.Windows.Visibility.Collapsed, countEdgeDisc.Detail.Windows[0].BarVisibility, "zero count detail bar collapsed");
        AssertEqual(RingVisualMode.Exhausted, countEdgeDisc.OuterRing.Mode, "zero count without positive total preserves Exhausted side ring");
        AssertEqual(RingVisualMode.Hidden, countEdgeDisc.Detail.Windows[1].Bar.Mode, "pending count without positive total hides detail bar");
        AssertEqual(System.Windows.Visibility.Collapsed, countEdgeDisc.Detail.Windows[1].BarVisibility, "pending count detail bar collapsed");
        AssertEqual(RingVisualMode.PendingReset, countEdgeDisc.InnerRing.Mode, "pending count without positive total preserves PendingReset side ring");

        // Render pixel check for 72% Value bar, Exhausted bar, and NaN fraction (track only).
        (byte R, byte G, byte B, byte A) SamplePixel(RingLayerState state, int x)
        {
            var control = new QuotaProgressBar { Width = 100, Height = 6, Layer = state };
            control.Measure(new System.Windows.Size(100, 6));
            control.Arrange(new System.Windows.Rect(0, 0, 100, 6));
            var rtb = new System.Windows.Media.Imaging.RenderTargetBitmap(100, 6, 96, 96, System.Windows.Media.PixelFormats.Pbgra32);
            rtb.Render(control);
            var pixel = new byte[4];
            rtb.CopyPixels(new System.Windows.Int32Rect(x, 3, 1, 1), pixel, 4, 0);
            return (pixel[2], pixel[1], pixel[0], pixel[3]);
        }

        byte SampleAlpha(RingLayerState state, int x) => SamplePixel(state, x).A;

        Assert(SampleAlpha(row5.Bar, 20) >= 220, "filled segment of 72% bar is luminous");
        Assert(SampleAlpha(row5.Bar, 90) is > 15 and < 80, "unfilled segment of 72% bar stays subtle track");
        var exLeft = SamplePixel(exhaustedWindows[0].Bar, 20);
        var exRight = SamplePixel(exhaustedWindows[0].Bar, 90);
        AssertEqual(exLeft.A, exRight.A, "exhausted bar has uniform track alpha");
        Assert(exLeft.A is > 55 and < 90, $"exhausted bar stays subtle depleted track rather than a filled bar, got alpha={exLeft.A}");
        Assert(exLeft.R > exLeft.G + 20 && exLeft.R > exLeft.B + 20, $"exhausted bar carries subtle dark-red tint, got RGB=({exLeft.R},{exLeft.G},{exLeft.B})");

        var nanLayer = new RingLayerState(RingVisualMode.Value, double.NaN, MonoPalette.ArcOuter, MonoPalette.TrackOuter);
        AssertEqual(SampleAlpha(row5.Bar, 90), SampleAlpha(nanLayer, 20), "NaN fraction renders track only on left");
        AssertEqual(SampleAlpha(row5.Bar, 90), SampleAlpha(nanLayer, 90), "NaN fraction renders track only on right");

        var nanControl = new QuotaProgressBar { Width = 100, Height = 6, Layer = nanLayer };
        nanControl.Measure(new System.Windows.Size(100, 6));
        nanControl.Arrange(new System.Windows.Rect(0, 0, 100, 6));
        var nanRtb = new System.Windows.Media.Imaging.RenderTargetBitmap(100, 6, 96, 96, System.Windows.Media.PixelFormats.Pbgra32);
        nanRtb.Render(nanControl);
        var nanDrawing = System.Windows.Media.VisualTreeHelper.GetDrawing(nanControl);
        Assert(nanDrawing is not null, "NaN progress bar must produce a drawing group");
        AssertEqual(1, nanDrawing!.Children.Count, "NaN progress bar must emit only the track drawing instruction");
        AssertEqual(new System.Windows.Rect(0, 0, 100, 6), nanDrawing.Bounds, "NaN progress bar drawing bounds must match Rect(0, 0, 100, 6)");
    });
});

await RunTest("Detail popup normalizes embedded newlines from parsed Antigravity data and keeps extreme counts within 232 and 310 DIP", async () =>
{
    await RunOnStaAsync(() =>
    {
        var newlineJson = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "id": "alpha",
                  "name": "Alpha\r\nLine2\nLine3\rLine4\u2028Line5",
                  "buckets": [
                    {
                      "window": "Burst\r\nCycle\u2029Label",
                      "remaining_percent": 60
                    }
                  ]
                },
                {
                  "id": "beta",
                  "name": "Beta",
                  "buckets": [
                    {
                      "window": "5h",
                      "remaining_percent": 80
                    }
                  ]
                }
              ]
            }
          }
        }
        """;
        var parsedNewline = AntigravityProvider.ParseUsageJson(newlineJson, baseNow);
        var vm = new MainViewModel([ServiceId.Antigravity], () => baseNow, () => cst);
        vm.UpdateSnapshot(parsedNewline);
        var alphaDetail = vm.Discs[0].Data.Detail;
        AssertEqual("Antigravity · Alpha Line2 Line3 Line4 Line5", alphaDetail.Title, "parsed group title newlines replaced with spaces");
        AssertEqual("Burst Cycle Label剩余", alphaDetail.Windows[0].Label, "parsed custom period label newlines replaced with spaces");

        if (System.Windows.Application.Current is null)
        {
            var app = new CreditShow.App();
            app.InitializeComponent();
        }

        const string longLabel = "超长自定义配额周期名称测试单行省略号截断效果验证宽度上限";
        var maxCountText = $"剩 {long.MaxValue} 次 / {long.MaxValue}";
        var layoutSnap = new ProviderSnapshot
        {
            Service = ServiceId.Antigravity,
            DisplayName = "Antigravity",
            PlanLabel = "pro",
            State = ProviderState.Ok,
            CapturedAtUtc = baseNow,
            Groups =
            [
                new QuotaGroupSnapshot
                {
                    Id = "layout",
                    Name = "Layout Group",
                    Windows =
                    [
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.FiveHour,
                            DurationMinutes = QuotaMath.FiveHourMinutes,
                            RemainingPercent = 69,
                            ResetsAtUtc = baseNow.AddHours(3)
                        },
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.SevenDay,
                            DurationMinutes = QuotaMath.SevenDayMinutes,
                            ValueKind = QuotaValueKind.Count,
                            RemainingCount = long.MaxValue,
                            TotalCount = long.MaxValue,
                            ResetsAtUtc = baseNow.AddDays(5)
                        },
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.Custom,
                            CustomLabel = longLabel,
                            RemainingPercent = 64
                        }
                    ]
                }
            ]
        };

        double MeasureUnconstrainedWidth(System.Windows.Controls.TextBlock source)
        {
            var probe = new System.Windows.Controls.TextBlock
            {
                Text = source.Text,
                FontFamily = source.FontFamily,
                FontSize = source.FontSize,
                FontWeight = source.FontWeight,
                FontStyle = source.FontStyle,
                TextWrapping = System.Windows.TextWrapping.NoWrap
            };
            System.Windows.Documents.Typography.SetNumeralAlignment(probe, System.Windows.Documents.Typography.GetNumeralAlignment(source));
            probe.Measure(new System.Windows.Size(double.PositiveInfinity, double.PositiveInfinity));
            return probe.DesiredSize.Width;
        }

        static IEnumerable<T> FindDescendants<T>(System.Windows.DependencyObject root) where T : System.Windows.DependencyObject
        {
            var count = System.Windows.Media.VisualTreeHelper.GetChildrenCount(root);
            for (var i = 0; i < count; i++)
            {
                var child = System.Windows.Media.VisualTreeHelper.GetChild(root, i);
                if (child is T match)
                {
                    yield return match;
                }

                foreach (var nested in FindDescendants<T>(child))
                {
                    yield return nested;
                }
            }
        }

        var layoutVm = new MainViewModel([ServiceId.Antigravity], () => baseNow, () => cst);
        layoutVm.UpdateSnapshot(layoutSnap);
        var window = new MainWindow(layoutVm, new AppSettings(), _ => { }, () => Task.CompletedTask, (_, _) => { }, _ => { }, () => { }, _ => Task.CompletedTask);
        layoutVm.SelectDetail(layoutVm.Discs[0].Data);
        var popup = (System.Windows.Controls.Primitives.Popup)window.FindName("DetailPopup");
        var card = (System.Windows.Controls.Border)popup.Child;
        popup.Child = null;
        card.DataContext = layoutVm.ActiveDetail;

        foreach (var cardWidth in new[] { 232.0, 310.0 })
        {
            card.Width = cardWidth;
            card.Measure(new System.Windows.Size(cardWidth + 20.0, double.PositiveInfinity));
            card.Arrange(new System.Windows.Rect(0, 0, card.DesiredSize.Width, card.DesiredSize.Height));
            card.UpdateLayout();

            Assert(card.ActualWidth <= cardWidth + 0.01, $"card width stays within {cardWidth} DIP, got {card.ActualWidth}");
            var textBlocks = FindDescendants<System.Windows.Controls.TextBlock>(card).ToList();
            var innerRightLimit = card.ActualWidth - 14.0;

            void AssertRow(string expectedLabel, string expectedValue, bool expectLabelTrimmed, bool expectValueTrimmed)
            {
                var labelBlock = textBlocks.Single(tb => tb.Text == expectedLabel);
                var valueBlock = textBlocks.Single(tb => tb.Text == expectedValue);
                var labelLeft = labelBlock.TranslatePoint(new System.Windows.Point(0, 0), card).X;
                var labelRight = labelLeft + labelBlock.ActualWidth;
                var valueLeft = valueBlock.TranslatePoint(new System.Windows.Point(0, 0), card).X;
                var valueRight = valueLeft + valueBlock.ActualWidth;

                Assert(labelBlock.ActualWidth >= 56.0, $"[{cardWidth}] label '{expectedLabel}' retains visible width, got {labelBlock.ActualWidth}");
                Assert(valueLeft >= labelRight - 0.1, $"[{cardWidth}] value overlaps label for '{expectedLabel}': {valueLeft} < {labelRight}");
                Assert(valueRight <= innerRightLimit + 0.2, $"[{cardWidth}] value '{expectedValue}' overflows card inner edge: {valueRight} > {innerRightLimit}");
                AssertEqual(System.Windows.HorizontalAlignment.Right, valueBlock.HorizontalAlignment, $"[{cardWidth}] value right-aligned");
                AssertEqual(System.Windows.TextAlignment.Right, valueBlock.TextAlignment, $"[{cardWidth}] value text right-aligned");
                AssertEqual(System.Windows.TextTrimming.CharacterEllipsis, valueBlock.TextTrimming, $"[{cardWidth}] value trims with ellipsis");
                AssertEqual(System.Windows.TextWrapping.NoWrap, valueBlock.TextWrapping, $"[{cardWidth}] value stays single-line");
                AssertEqual(expectedValue, valueBlock.ToolTip as string, $"[{cardWidth}] value tooltip exposes full text");

                var labelNatural = MeasureUnconstrainedWidth(labelBlock);
                var valueNatural = MeasureUnconstrainedWidth(valueBlock);
                if (expectLabelTrimmed)
                {
                    Assert(labelBlock.ActualWidth < labelNatural, $"[{cardWidth}] long label trims: actual={labelBlock.ActualWidth}, natural={labelNatural}");
                }
                else
                {
                    Assert(labelBlock.ActualWidth + 0.5 >= labelNatural, $"[{cardWidth}] standard label '{expectedLabel}' fits without trimming");
                }

                if (expectValueTrimmed)
                {
                    Assert(valueBlock.ActualWidth < valueNatural, $"[{cardWidth}] extreme count trims: actual={valueBlock.ActualWidth}, natural={valueNatural}");
                }
                else
                {
                    Assert(valueBlock.ActualWidth + 0.5 >= valueNatural, $"[{cardWidth}] percentage '{expectedValue}' fits without trimming");
                }
            }

            AssertRow("5 小时限额", "69%", expectLabelTrimmed: false, expectValueTrimmed: false);
            AssertRow("周限额", maxCountText, expectLabelTrimmed: false, expectValueTrimmed: true);
            AssertRow($"{longLabel}剩余", "64%", expectLabelTrimmed: true, expectValueTrimmed: false);
        }
    });
});

await RunTest("Removing the first service leaves the same dock size as starting with just the remaining service", () =>
    RunOnStaAsync(() =>
    {
        var vm = new MainViewModel(clock: () => baseNow);
        vm.UpdateSnapshots([new ProviderSnapshot { Service = ServiceId.Codex }, new ProviderSnapshot { Service = ServiceId.Antigravity }]);
        var window = new MainWindow(vm, new AppSettings(), _ => { }, () => Task.CompletedTask, (_, _) => { }, _ => { }, () => { }, _ => Task.CompletedTask);
        foreach (var edge in new[] { DockEdge.Right, DockEdge.Top })
        {
            vm.SetDisplayFilter([ServiceId.Codex, ServiceId.Antigravity]);
            window.ApplyDockChrome(edge);
            vm.SetDisplayFilter([ServiceId.Antigravity]);
            var afterRemoval = (window.Width, window.Height);
            window.ApplyDockChrome(edge);
            AssertEqual((window.Width, window.Height), afterRemoval, $"single ring size on {edge}");
        }
    }));

await RunTest("Custom service order normalizes, persists across JSON/visibility toggles, updates MainViewModel discs before move notification, and replaces topmost/hide menu entries", async () =>
{
    var ordered = new AppSettings().WithServiceOrder([ServiceId.Claude, ServiceId.Claude, ServiceId.Antigravity]);
    Assert(ordered.GetNormalizedServiceOrder().SequenceEqual([ServiceId.Claude, ServiceId.Antigravity, ServiceId.Codex]), "deduplicates and appends missing service");
    Assert(ordered.GetNormalizedVisibleServices().SequenceEqual([ServiceId.Antigravity, ServiceId.Codex]), "reorders default visible services without revealing hidden ones");

    var withClaude = ordered.WithServiceVisibility(ServiceId.Claude, true);
    Assert(withClaude.GetNormalizedVisibleServices().SequenceEqual([ServiceId.Claude, ServiceId.Antigravity, ServiceId.Codex]), "newly enabled service uses custom order");

    var claudeHiddenAgain = withClaude.WithServiceVisibility(ServiceId.Claude, false);
    Assert(claudeHiddenAgain.GetNormalizedServiceOrder().SequenceEqual([ServiceId.Claude, ServiceId.Antigravity, ServiceId.Codex]), "hiding keeps custom order slot");

    var json = JsonSerializer.Serialize(withClaude, AtomicJsonStore.SerializerOptions);
    var reloaded = JsonSerializer.Deserialize<AppSettings>(json, AtomicJsonStore.SerializerOptions)!;
    Assert(reloaded.GetNormalizedServiceOrder().SequenceEqual([ServiceId.Claude, ServiceId.Antigravity, ServiceId.Codex]), "serviceOrder JSON round-trip");
    Assert(reloaded.GetNormalizedVisibleServices().SequenceEqual([ServiceId.Claude, ServiceId.Antigravity, ServiceId.Codex]), "visibleServices JSON round-trip");

    var emptyVisible = new AppSettings { ServiceOrder = [ServiceId.Antigravity, ServiceId.Claude, ServiceId.Codex], VisibleServices = [] };
    Assert(emptyVisible.GetNormalizedVisibleServices().SequenceEqual([ServiceId.Antigravity]), "empty visible list falls back to first ordered service");

    await RunOnStaAsync(() =>
    {
        if (System.Windows.Application.Current is null)
        {
            _ = new CreditShow.App();
        }

        var currentSettings = new AppSettings().WithServiceVisibility(ServiceId.Claude, true);
        var vm = new MainViewModel(
            currentSettings.GetNormalizedVisibleServices(),
            () => baseNow,
            () => cst,
            serviceOrder: currentSettings.GetNormalizedServiceOrder());
        ProviderSnapshot MakeSnap(ServiceId id, int groupCount = 1) => new()
        {
            Service = id,
            DisplayName = QuotaMath.GetDefaultDisplayName(id),
            State = ProviderState.Ok,
            CapturedAtUtc = baseNow,
            Groups = Enumerable.Range(0, groupCount).Select(i => new QuotaGroupSnapshot
            {
                Id = $"g{i}",
                Name = $"Group {i}",
                Windows = [new QuotaWindowSnapshot { WindowKind = QuotaWindowKind.FiveHour, DurationMinutes = QuotaMath.FiveHourMinutes, RemainingPercent = 80 }]
            }).ToList()
        };

        vm.UpdateSnapshots([MakeSnap(ServiceId.Codex), MakeSnap(ServiceId.Antigravity, groupCount: 2), MakeSnap(ServiceId.Claude)]);
        var trackedItem = vm.OrderItems.Single(item => item.Service == ServiceId.Antigravity);
        double? observedFirstTopMarginOnLastMove = null;
        System.Windows.Visibility? observedFirstDividerOnLastMove = null;
        vm.Discs.CollectionChanged += (_, _) =>
        {
            if (vm.Discs.Count > 0 && vm.Discs[0].Data.Key.Service == ServiceId.Antigravity)
            {
                observedFirstTopMarginOnLastMove = vm.Discs[0].Data.VerticalItemMargin.Top;
                observedFirstDividerOnLastMove = vm.Discs[0].Data.SeparatorVisibility;
            }
        };

        IReadOnlyList<ServiceId>? callbackOrder = null;
        var savedOrders = new List<AppSettings>();
        MainWindow? window = null;
        window = new MainWindow(
            vm,
            currentSettings,
            savedOrders.Add,
            () => Task.CompletedTask,
            (_, _) => { },
            _ => { },
            () => { },
            _ => Task.CompletedTask,
            setServiceOrderAction: next =>
            {
                callbackOrder = next;
                currentSettings = currentSettings.WithServiceOrder(next);
                vm.SetServiceOrder(currentSettings.GetNormalizedServiceOrder(), currentSettings.GetNormalizedVisibleServices());
                window!.ApplyServiceOrderSettings(currentSettings);
            });

        var menu = (System.Windows.Controls.ContextMenu)window.FindName("DockContextMenu");
        var headers = menu.Items.OfType<System.Windows.Controls.MenuItem>().Select(m => m.Header?.ToString()).ToList();
        Assert(headers.Contains("自定义排序"), "dock context menu includes 自定义排序");
        Assert(!headers.Contains("置顶显示"), "dock context menu removes 置顶显示");
        Assert(!headers.Contains("收起到托盘"), "dock context menu removes 收起到托盘");

        var orderPopup = (System.Windows.Controls.Primitives.Popup)window.FindName("OrderPopup");
        var orderCard = (System.Windows.Controls.Border)orderPopup.Child;
        orderPopup.Child = null;
        orderCard.DataContext = vm;
        orderCard.Measure(new System.Windows.Size(240, double.PositiveInfinity));
        orderCard.Arrange(new System.Windows.Rect(0, 0, orderCard.DesiredSize.Width, orderCard.DesiredSize.Height));
        orderCard.UpdateLayout();

        var arrowButtons = new List<System.Windows.Controls.Button>();
        void CollectButtons(System.Windows.DependencyObject root)
        {
            var count = System.Windows.Media.VisualTreeHelper.GetChildrenCount(root);
            for (var i = 0; i < count; i++)
            {
                var child = System.Windows.Media.VisualTreeHelper.GetChild(root, i);
                if (child is System.Windows.Controls.Button btn
                    && System.Windows.Automation.AutomationProperties.GetName(btn) is "上移" or "下移")
                {
                    arrowButtons.Add(btn);
                }

                CollectButtons(child);
            }
        }

        CollectButtons(orderCard);
        AssertEqual(0, arrowButtons.Count, "order popup omits arrow buttons for direct drag sorting");

        var itemsControl = (System.Windows.Controls.ItemsControl)window.FindName("OrderItemsControl");
        var slot0 = (System.Windows.FrameworkElement)itemsControl.ItemContainerGenerator.ContainerFromIndex(0);
        var slot1 = (System.Windows.FrameworkElement)itemsControl.ItemContainerGenerator.ContainerFromIndex(1);
        var slot2 = (System.Windows.FrameworkElement)itemsControl.ItemContainerGenerator.ContainerFromIndex(2);
        var stride = slot1.TranslatePoint(new System.Windows.Point(0, 0), itemsControl).Y
            - slot0.TranslatePoint(new System.Windows.Point(0, 0), itemsControl).Y;
        var halfRow = slot1.ActualHeight / 2.0;
        double RowTop(int index)
        {
            var container = itemsControl.ItemContainerGenerator.ContainerFromIndex(index);
            var row = (System.Windows.FrameworkElement)System.Windows.Media.VisualTreeHelper.GetChild(container, 0);
            return row.TranslatePoint(new System.Windows.Point(), itemsControl).Y;
        }

        var initialCodexTop = RowTop(0);
        Assert(window.BeginOrderDrag(ServiceId.Antigravity, stride + halfRow), "begin drag on Antigravity");
        window.UpdateOrderDrag(halfRow - 2.0);
        Assert(callbackOrder is not null && callbackOrder.SequenceEqual([ServiceId.Antigravity, ServiceId.Codex, ServiceId.Claude]), "dragging Antigravity upward moves it first");
        Assert(vm.Discs.Select(d => d.Data.Key.Service).SequenceEqual([ServiceId.Antigravity, ServiceId.Antigravity, ServiceId.Codex, ServiceId.Claude]), "discs reordered immediately");
        AssertEqual(0.0, observedFirstTopMarginOnLastMove, "new first disc top margin already updated during CollectionChanged");
        AssertEqual(System.Windows.Visibility.Collapsed, observedFirstDividerOnLastMove, "new first disc divider already collapsed during CollectionChanged");
        Assert(ReferenceEquals(trackedItem, vm.OrderItems[0]), "OrderItems moves existing instance in place");
        Assert(window.CurrentSettings.GetNormalizedServiceOrder().SequenceEqual([ServiceId.Antigravity, ServiceId.Codex, ServiceId.Claude]), "settings updated during drag");

        var slot2Center = slot2.TranslatePoint(new System.Windows.Point(0, 0), itemsControl).Y + halfRow;
        var movingCodexTop = RowTop(1);
        window.UpdateOrderDrag(slot2Center);
        if (System.Windows.SystemParameters.ClientAreaAnimation)
        {
            Assert(Math.Abs(movingCodexTop - initialCodexTop) < 0.5, "slide begins at original visual position");
            Assert(Math.Abs(RowTop(0) - movingCodexTop) < 0.5, "reversal before next frame preserves visual position");
        }
        Assert(vm.ServiceOrder.SequenceEqual([ServiceId.Codex, ServiceId.Claude, ServiceId.Antigravity]), "continuous drag moves Antigravity to last slot");
        AssertEqual(0, savedOrders.Count, "no disk writes during drag");
        window.EndOrderRowDrag(animateSettle: false, releaseCapture: true);
        Assert(vm.OrderItems.All(item => !item.IsDragging), "dragging flag cleared on release");
        Assert(savedOrders.Single().GetNormalizedServiceOrder().SequenceEqual(vm.ServiceOrder), "only final order saved");
        Assert(window.BeginOrderDrag(ServiceId.Codex, halfRow), "begin another drag");
        window.UpdateOrderDrag(halfRow + 5);
        window.EndOrderRowDrag(animateSettle: false, releaseCapture: false);
        AssertEqual(1, savedOrders.Count, "no save when order did not change");

        window.SyncServiceMenuItems(vm.ServiceOrder, vm.VisibleServices);
        var topThree = menu.Items.Cast<object>().Take(3).Cast<System.Windows.Controls.MenuItem>().Select(m => m.Header?.ToString()).ToList();
        Assert(topThree.SequenceEqual(["Codex", "Claude", "Antigravity"]), "context menu service checkboxes follow custom order");
        Assert(menu.Items[3] is System.Windows.Controls.Separator, "separator remains after the three service items");
    });
});

await RunTest("Antigravity missing CLI guidance differentiates desktop App install and exposes install actions only when missing", async () =>
{
    var tmp = CreateTempDir();
    try
    {
        var fakeAgy = Path.Combine(tmp, "agy.exe");
        File.WriteAllText(fakeAgy, "");
        AssertEqual(fakeAgy, ExecutableLocator.FindAgyExecutable($"\"{fakeAgy}\""), "quoted override agy path resolves");
        Assert(ExecutableLocator.FindAgyExecutable(Path.Combine(tmp, "missing-agy.exe")) is null, "missing override returns null");

        var missingOverride = Path.Combine(tmp, "missing-agy.exe");
        var withAppProvider = new AntigravityProvider(
            overrideExecutablePath: missingOverride,
            logonSessionProvider: () => "sess-1",
            desktopAppDetector: () => true);
        var withAppSnap = await withAppProvider.FetchAsync(baseNow, CancellationToken.None);
        AssertEqual(ProviderState.Unavailable, withAppSnap.State, "missing cli with app state");
        AssertEqual("未安装", withAppSnap.StatusBadge, "missing cli badge");
        Assert(withAppSnap.DetailMessage is not null && withAppSnap.DetailMessage.Contains("桌面端") && withAppSnap.DetailMessage.Contains("共享登录与额度"), "desktop app guidance mentions shared auth/quota");

        var noAppProvider = new AntigravityProvider(
            overrideExecutablePath: missingOverride,
            logonSessionProvider: () => "sess-1",
            desktopAppDetector: () => false);
        var noAppSnap = await noAppProvider.FetchAsync(baseNow, CancellationToken.None);
        AssertEqual(ProviderState.Unavailable, noAppSnap.State, "missing cli without app state");
        AssertEqual("未安装", noAppSnap.StatusBadge, "missing cli without app badge");
        Assert(noAppSnap.DetailMessage is not null && !noAppSnap.DetailMessage.Contains("桌面端"), "generic missing cli guidance");

        var apiKeySnap = AntigravityProvider.ParseProcessResult(
            new ProcessRunResult(1, "", "API key authentication is not supported for usage."),
            baseNow,
            "sess-1");
        AssertEqual(ProviderState.Unavailable, apiKeySnap.State, "api key unavailable state");
        AssertEqual("不适用", apiKeySnap.StatusBadge, "api key badge");

        var okSnap = AntigravityProvider.ParseUsageJson(ReadFixture("agy-shared-groups.json"), baseNow, "sess-1");

        await RunOnStaAsync(() =>
        {
            var vm = new MainViewModel(visibleServices: [ServiceId.Antigravity], clock: () => baseNow, timeZoneProvider: () => cst);
            vm.UpdateSnapshot(RefreshCoordinator.MergeSnapshot(okSnap, withAppSnap, baseNow));
            var missingDetail = vm.Discs.Single().Data.Detail;
            Assert(missingDetail.CanInstallAntigravityCli, "missing agy enables install actions");
            AssertEqual(System.Windows.Visibility.Visible, missingDetail.AntigravityInstallVisibility, "missing agy shows install actions");

            vm.SelectDetail(vm.Discs.Single().Data);
            var window = new MainWindow(
                vm,
                new AppSettings { VisibleServices = [ServiceId.Antigravity] },
                _ => { },
                () => Task.CompletedTask,
                (_, _) => { },
                _ => { },
                () => { },
                _ => Task.CompletedTask);
            var popup = (System.Windows.Controls.Primitives.Popup)window.FindName("DetailPopup");
            var detailCard = (System.Windows.Controls.Border)popup.Child;
            popup.Child = null;
            detailCard.DataContext = vm.ActiveDetail;
            var installPanel = (System.Windows.Controls.StackPanel)window.FindName("AntigravityInstallActions");
            var copyRun = (System.Windows.Documents.Run)window.FindName("CopyAgyInstallText");
            AssertEqual("复制安装命令", copyRun.Text, "default copy install command label");
            detailCard.Measure(new System.Windows.Size(310, double.PositiveInfinity));
            detailCard.Arrange(new System.Windows.Rect(0, 0, detailCard.DesiredSize.Width, detailCard.DesiredSize.Height));
            detailCard.UpdateLayout();
            AssertEqual(System.Windows.Visibility.Visible, installPanel.Visibility, "install actions panel visible in detail card");
            Assert(detailCard.ActualWidth >= 232.0 - 0.01 && detailCard.ActualWidth <= 310.0 + 0.01, $"detail card width stays within 232..310 DIP, got {detailCard.ActualWidth}");

            vm.UpdateSnapshot(apiKeySnap);
            detailCard.DataContext = vm.ActiveDetail;
            detailCard.UpdateLayout();
            Assert(!vm.Discs.Single().Data.Detail.CanInstallAntigravityCli, "api key unavailable hides install actions");
            AssertEqual(System.Windows.Visibility.Collapsed, vm.Discs.Single().Data.Detail.AntigravityInstallVisibility, "api key hides install panel");
            AssertEqual(System.Windows.Visibility.Collapsed, installPanel.Visibility, "api key collapses rendered install panel");

            vm.UpdateSnapshot(okSnap);
            Assert(vm.Discs.All(d => !d.Data.Detail.CanInstallAntigravityCli), "healthy agy snapshot hides install actions");
        });
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
});

await RunTest("Windows AppUpdater ignores macOS zip assets and bridge detector recognizes macOS executable names", () =>
{
    var macOnlyReleaseJson = """
    {
      "tag_name": "v1.1.0",
      "name": "CreditShow v1.1.0",
      "body": "macOS release",
      "html_url": "https://github.com/Syenzzz/CreditShow/releases/tag/v1.1.0",
      "draft": false,
      "prerelease": false,
      "assets": [
        {
          "name": "CreditShow-v1.1.0-macos-universal.zip",
          "size": 3145728,
          "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.1.0/CreditShow-v1.1.0-macos-universal.zip"
        }
      ]
    }
    """;
    using var doc = JsonDocument.Parse(macOnlyReleaseJson);
    var parsed = AppUpdater.ParseLatestReleaseJson(doc.RootElement);
    Assert(parsed is not null, "release should parse");
    Assert(parsed!.DownloadUrl is null, "Windows updater must never select macOS universal zip");
    Assert(ClaudeStatusLineBridge.IsBridgeCommand("'/Applications/CreditShow.app/Contents/MacOS/CreditShowStatusLineBridge'"), "macOS native bridge recognized");
    Assert(ClaudeStatusLineBridge.IsBridgeCommand("'/opt/creditshow/CreditShow.StatusLineBridge'"), "unix bridge recognized");
    AssertEqual("curl -fsSL https://antigravity.google/cli/install.sh | bash", AntigravityProvider.MacOsInstallCommand, "macOS agy install command");
    return Task.CompletedTask;
});

await RunTest("Shared fixture: updater-stable-filter covers prerelease filtering, corrupt manifest + API 403/429 + beta web redirect, stable upgrade, draft, and SemVer", async () =>
{
    var sharedDir = Path.Combine(AppContext.BaseDirectory, "SharedFixtures");
    var fixturePath = Path.Combine(sharedDir, "updater-stable-filter.json");
    Assert(File.Exists(fixturePath), $"missing shared fixture: {fixturePath}");
    using var doc = JsonDocument.Parse(File.ReadAllText(fixturePath, Encoding.UTF8));
    var root = doc.RootElement;

    foreach (var cmp in root.GetProperty("semverComparisons").EnumerateArray())
    {
        var current = cmp.GetProperty("current").GetString()!;
        var candidate = cmp.GetProperty("candidate").GetString()!;
        var expectedNewer = cmp.GetProperty("expectedNewer").GetBoolean();
        AssertEqual(expectedNewer, AppUpdater.IsNewerVersion(current, candidate), $"semver {current} -> {candidate}");
    }

    static HttpResponseMessage BuildMockResponse(JsonElement spec)
    {
        var statusCode = (HttpStatusCode)spec.GetProperty("statusCode").GetInt32();
        var msg = new HttpResponseMessage(statusCode);
        if (spec.TryGetProperty("finalUrl", out var finalUrlEl) && finalUrlEl.ValueKind == JsonValueKind.String)
        {
            var finalUrl = finalUrlEl.GetString();
            if (!string.IsNullOrWhiteSpace(finalUrl))
            {
                msg.RequestMessage = new HttpRequestMessage(HttpMethod.Get, finalUrl);
            }
        }

        if (spec.TryGetProperty("bodyText", out var bodyTextEl) && bodyTextEl.ValueKind == JsonValueKind.String)
        {
            msg.Content = new StringContent(bodyTextEl.GetString()!, Encoding.UTF8, "text/plain");
        }
        else if (spec.TryGetProperty("bodyJson", out var bodyJsonEl) && bodyJsonEl.ValueKind != JsonValueKind.Null)
        {
            msg.Content = new StringContent(bodyJsonEl.GetRawText(), Encoding.UTF8, "application/json");
        }
        else
        {
            msg.Content = new StringContent(string.Empty, Encoding.UTF8, "text/plain");
        }

        return msg;
    }

    var caseCount = 0;
    foreach (var testCase in root.GetProperty("cases").EnumerateArray())
    {
        caseCount++;
        var id = testCase.GetProperty("id").GetString()!;
        var currentVersion = testCase.GetProperty("currentVersion").GetString()!;
        var manifestSpec = testCase.GetProperty("manifest").Clone();
        var apiSpec = testCase.GetProperty("api").Clone();
        var webSpec = testCase.GetProperty("webRedirect").Clone();

        using var httpClient = new HttpClient(new StubHttpHandler(req =>
        {
            var url = req.RequestUri!.AbsoluteUri;
            if (url.Equals(AppUpdater.LatestReleaseManifestUrl, StringComparison.OrdinalIgnoreCase))
            {
                return BuildMockResponse(manifestSpec);
            }

            if (url.Equals(AppUpdater.LatestReleaseApiUrl, StringComparison.OrdinalIgnoreCase))
            {
                return BuildMockResponse(apiSpec);
            }

            if (url.Equals(AppUpdater.LatestReleaseWebUrl, StringComparison.OrdinalIgnoreCase))
            {
                return BuildMockResponse(webSpec);
            }

            return new HttpResponseMessage(HttpStatusCode.NotFound);
        }));

        var updater = new AppUpdater(httpClient);
        var result = await updater.CheckForUpdatesAsync(currentVersion);
        var expectedStatus = testCase.GetProperty("expectedStatus").GetString()! switch
        {
            "upToDate" => UpdateCheckStatus.UpToDate,
            "updateAvailable" => UpdateCheckStatus.UpdateAvailable,
            "failed" => UpdateCheckStatus.Failed,
            var other => throw new InvalidOperationException($"Unknown expectedStatus: {other}")
        };

        AssertEqual(expectedStatus, result.Status, $"[{id}] status");

        var expectedTagEl = testCase.GetProperty("expectedTag");
        var expectedTag = expectedTagEl.ValueKind == JsonValueKind.String ? expectedTagEl.GetString() : null;
        AssertEqual(expectedTag, result.Release?.TagName, $"[{id}] release tag");

        var expectedVerEl = testCase.GetProperty("expectedVersion");
        var expectedVer = expectedVerEl.ValueKind == JsonValueKind.String ? expectedVerEl.GetString() : null;
        AssertEqual(expectedVer, result.Release?.Version, $"[{id}] release version");
    }

    Assert(caseCount >= 11, $"expected at least 11 updater filter cases, got {caseCount}");
});

await RunTest("Shared fixture: antigravity-pool-and-filter validates poolKey deduplication, shared-pool merge, Claude/GPT filtering, and unaffected standalone Claude", async () =>
{
    var sharedDir = Path.Combine(AppContext.BaseDirectory, "SharedFixtures");
    var fixturePath = Path.Combine(sharedDir, "antigravity-pool-and-filter.json");
    Assert(File.Exists(fixturePath), $"missing shared fixture: {fixturePath}");
    using var doc = JsonDocument.Parse(File.ReadAllText(fixturePath, Encoding.UTF8));
    var root = doc.RootElement;
    var capturedAt = DateTimeOffset.Parse(root.GetProperty("capturedAtUtc").GetString()!, System.Globalization.CultureInfo.InvariantCulture);

    // 1. Same-name distinct pools stay distinct with distinct poolKeys
    var distinctSec = root.GetProperty("sameNameDistinctPools");
    var distinctSnap = AntigravityProvider.ParseUsageJson(distinctSec.GetProperty("usageJson").GetRawText(), capturedAt);
    var expectedDistinctKeys = distinctSec.GetProperty("expectedPoolKeys").EnumerateArray().Select(e => e.GetString()!).ToArray();
    var actualDistinctKeys = distinctSnap.Groups.Select(AntigravityProvider.GetPoolKey).ToArray();
    Assert(expectedDistinctKeys.SequenceEqual(actualDistinctKeys), $"distinct pool keys mismatch: {string.Join(", ", actualDistinctKeys)}");

    // 2. Shared pool merges out-of-order buckets, keeps non-bucket id fallback, and ViewModel filters out Antigravity Claude/GPT groups
    var mergeSec = root.GetProperty("sharedPoolMergeAndFilter");
    var mergeSnap = AntigravityProvider.ParseUsageJson(mergeSec.GetProperty("usageJson").GetRawText(), capturedAt);
    var expectedParsedKeys = mergeSec.GetProperty("expectedParsedPoolKeys").EnumerateArray().Select(e => e.GetString()!).ToArray();
    var actualParsedKeys = mergeSnap.Groups.Select(AntigravityProvider.GetPoolKey).ToArray();
    Assert(expectedParsedKeys.SequenceEqual(actualParsedKeys), $"parsed pool keys mismatch: {string.Join(", ", actualParsedKeys)}");
    AssertEqual(mergeSec.GetProperty("expectedMergedGroupName").GetString()!, mergeSnap.Groups[0].Name, "merged shared pool name");
    AssertEqual(mergeSec.GetProperty("expectedMergedWindowCount").GetInt32(), mergeSnap.Groups[0].Windows.Count, "merged shared pool window count");

    // 3. Standalone Claude stays completely intact
    var claudeSec = root.GetProperty("standaloneClaude");
    var tmp = CreateTempDir();
    try
    {
        var paths = new CreditShowPaths(
            Path.Combine(tmp, "data"),
            Path.Combine(tmp, "settings.json"),
            Path.Combine(tmp, ".claude.json"));
        File.WriteAllText(paths.ClaudeUserStatePath, claudeSec.GetProperty("userStateJson").GetRawText(), Encoding.UTF8);
        File.WriteAllText(paths.ClaudeSettingsPath, """{"statusLine":{"type":"command","command":"CreditShow.StatusLineBridge.exe"}}""", Encoding.UTF8);
        ClaudeStatusLineBridge.CaptureFromStdinBytes(
            Encoding.UTF8.GetBytes(claudeSec.GetProperty("statusLinePayloadJson").GetRawText()),
            paths,
            capturedAt,
            "shared-session");
        var claudeSnap = new ClaudeProvider(paths, () => "shared-session", () => cst).ReadSnapshot(capturedAt.AddMinutes(1));
        AssertEqual(ProviderState.Ok, claudeSnap.State, "standalone Claude state");
        AssertEqual(
            claudeSec.GetProperty("expectedFiveHourText").GetString()!,
            QuotaMath.FormatCell(claudeSnap.Groups[0].Windows.Single(w => w.WindowKind == QuotaWindowKind.FiveHour), claudeSnap.CapturedAtUtc, capturedAt.AddMinutes(1)).Text,
            "standalone Claude 5h");
        AssertEqual(
            claudeSec.GetProperty("expectedSevenDayText").GetString()!,
            QuotaMath.FormatCell(claudeSnap.Groups[0].Windows.Single(w => w.WindowKind == QuotaWindowKind.SevenDay), claudeSnap.CapturedAtUtc, capturedAt.AddMinutes(1)).Text,
            "standalone Claude 7d");

        var expectedDisplayedKeys = mergeSec.GetProperty("expectedDisplayedPoolKeys").EnumerateArray().Select(e => e.GetString()!).ToArray();
        var expectedExcludedKeys = mergeSec.GetProperty("expectedExcludedPoolKeys").EnumerateArray().Select(e => e.GetString()!).ToArray();
        var expectedAgyMin5h = mergeSec.GetProperty("expectedAntigravityMinFiveHourFraction").GetDouble();
        var expectedDistinctMin5h = distinctSec.GetProperty("expectedMinFiveHourFraction").GetDouble();

        await RunOnStaAsync(() =>
        {
            var distinctVm = new MainViewModel([ServiceId.Antigravity], () => capturedAt, () => cst);
            distinctVm.UpdateSnapshot(distinctSnap);
            AssertEqual(2, distinctVm.Discs.Count, "distinct same-name pools produce 2 discs");
            Assert(Math.Abs((distinctVm.TraySummary.MinFiveHourFraction ?? -1) - expectedDistinctMin5h) < 0.001, "distinct pools min 5h");

            var vm = new MainViewModel([ServiceId.Antigravity, ServiceId.Claude], () => capturedAt.AddMinutes(1), () => cst);
            vm.UpdateSnapshots([mergeSnap, claudeSnap]);

            var agyDiscKeys = vm.Discs
                .Where(d => d.Data.Key.Service == ServiceId.Antigravity)
                .Select(d => d.Data.Key.GroupId!)
                .ToArray();
            Assert(expectedDisplayedKeys.SequenceEqual(agyDiscKeys), $"displayed Antigravity keys mismatch: {string.Join(", ", agyDiscKeys)}");
            foreach (var excludedKey in expectedExcludedKeys)
            {
                Assert(!agyDiscKeys.Contains(excludedKey, StringComparer.OrdinalIgnoreCase), $"excluded Antigravity key must stay hidden: {excludedKey}");
            }

            var claudeDiscs = vm.Discs.Where(d => d.Data.Key.Service == ServiceId.Claude).ToArray();
            AssertEqual(1, claudeDiscs.Length, "standalone Claude disc remains visible");
            AssertEqual("70%", claudeDiscs[0].Data.Detail.Windows.Single(w => w.Label == "5 小时限额").ValueText, "standalone Claude detail 5h");
            Assert(Math.Abs((vm.TraySummary.MinFiveHourFraction ?? -1) - expectedAgyMin5h) < 0.001,
                $"tray min 5h should reflect visible Gemini (0.64) rather than hidden Claude/GPT pools, got {vm.TraySummary.MinFiveHourFraction}");
        });
    }
    finally
    {
        Directory.Delete(tmp, recursive: true);
    }
});

await RunTest("Shared fixture: placement-multiscreen validates previewEdge snapping and negative-Y / negative-X secondary screens", () =>
{
    var sharedDir = Path.Combine(AppContext.BaseDirectory, "SharedFixtures");
    var fixturePath = Path.Combine(sharedDir, "placement-multiscreen.json");
    Assert(File.Exists(fixturePath), $"missing shared fixture: {fixturePath}");
    using var doc = JsonDocument.Parse(File.ReadAllText(fixturePath, Encoding.UTF8));
    var root = doc.RootElement;

    static RectBounds ReadRect(JsonElement el) => new(
        el.GetProperty("left").GetDouble(),
        el.GetProperty("top").GetDouble(),
        el.GetProperty("width").GetDouble(),
        el.GetProperty("height").GetDouble());

    static DockEdge ParseEdge(string raw) => raw switch
    {
        "none" => DockEdge.None,
        "left" => DockEdge.Left,
        "right" => DockEdge.Right,
        "top" => DockEdge.Top,
        "bottom" => DockEdge.Bottom,
        _ => throw new InvalidOperationException($"Unknown edge: {raw}")
    };

    var areasObj = root.GetProperty("workAreas");
    var areasByKey = new Dictionary<string, RectBounds>(StringComparer.Ordinal);
    foreach (var prop in areasObj.EnumerateObject())
    {
        areasByKey[prop.Name] = ReadRect(prop.Value);
    }

    var primary = areasByKey["primary"];
    var allAreas = new[] { areasByKey["primary"], areasByKey["upperNegativeY"], areasByKey["leftNegativeX"] };
    var geom = root.GetProperty("windowGeometry");
    var vW = geom.GetProperty("verticalWidth").GetDouble();
    var vH = geom.GetProperty("verticalHeight").GetDouble();
    var hW = geom.GetProperty("horizontalWidth").GetDouble();
    var hH = geom.GetProperty("horizontalHeight").GetDouble();
    var bodyThickness = geom.GetProperty("bodyThickness").GetDouble();

    foreach (var c in root.GetProperty("dragPreviewCases").EnumerateArray())
    {
        var id = c.GetProperty("id").GetString()!;
        var cx = c.GetProperty("centerX").GetDouble();
        var cy = c.GetProperty("centerY").GetDouble();
        var currentPreview = ParseEdge(c.GetProperty("currentPreview").GetString()!);
        var currentlyHorizontal = c.GetProperty("currentlyHorizontal").GetBoolean();
        var snapToEdge = c.GetProperty("snapToEdge").GetBoolean();

        var preview = WindowPlacementHelper.DetectPreviewEdge(cx, cy, bodyThickness, currentPreview, allAreas, primary);
        AssertEqual(ParseEdge(c.GetProperty("expectedPreviewEdge").GetString()!), preview.Edge, $"[{id}] preview edge");
        Assert(Math.Abs(preview.Distance - c.GetProperty("expectedPreviewDistance").GetDouble()) < 0.01, $"[{id}] preview distance got {preview.Distance}");

        var snapped = WindowPlacementHelper.SnapAfterDragOriented(
            cx, cy, vW, vH, hW, hH, snapToEdge, currentlyHorizontal, allAreas, primary, preview.Edge);
        AssertEqual(ParseEdge(c.GetProperty("expectedSnapEdge").GetString()!), snapped.Edge, $"[{id}] snap edge");
        AssertEqual(c.GetProperty("expectedHorizontal").GetBoolean(), snapped.IsHorizontal, $"[{id}] snap horizontal");
        Assert(Math.Abs(snapped.Left - c.GetProperty("expectedLeft").GetDouble()) < 0.01, $"[{id}] snap left got {snapped.Left}");
        Assert(Math.Abs(snapped.Top - c.GetProperty("expectedTop").GetDouble()) < 0.01, $"[{id}] snap top got {snapped.Top}");
    }

    foreach (var c in root.GetProperty("resolveCases").EnumerateArray())
    {
        var id = c.GetProperty("id").GetString()!;
        var workAreas = c.GetProperty("workAreaKeys").EnumerateArray().Select(e => areasByKey[e.GetString()!]).ToArray();
        var resolved = WindowPlacementHelper.ResolvePlacement(
            c.GetProperty("savedLeft").GetDouble(),
            c.GetProperty("savedTop").GetDouble(),
            c.GetProperty("windowWidth").GetDouble(),
            c.GetProperty("windowHeight").GetDouble(),
            c.GetProperty("snapToEdge").GetBoolean(),
            ParseEdge(c.GetProperty("preferredEdge").GetString()!),
            workAreas,
            primary);
        AssertEqual(ParseEdge(c.GetProperty("expectedEdge").GetString()!), resolved.Edge, $"[{id}] resolved edge");
        Assert(Math.Abs(resolved.Left - c.GetProperty("expectedLeft").GetDouble()) < 0.01, $"[{id}] resolved left got {resolved.Left}");
        Assert(Math.Abs(resolved.Top - c.GetProperty("expectedTop").GetDouble()) < 0.01, $"[{id}] resolved top got {resolved.Top}");
    }

    return Task.CompletedTask;
});

await RunTest("Quota rings and detail bars apply 50%/25% semantic color bands, dim stale colors, tint 0% exhausted track, and keep tray monochrome", async () =>
{
    AssertEqual(QuotaColorBand.Normal, QuotaMath.ClassifyColorBand(1.0), "100% -> Normal");
    AssertEqual(QuotaColorBand.Normal, QuotaMath.ClassifyColorBand(0.50), "50% -> Normal");
    AssertEqual(QuotaColorBand.Normal, QuotaMath.ClassifyColorBand(0.495), "49.5% rounds to 50% -> Normal");
    AssertEqual(QuotaColorBand.Warning, QuotaMath.ClassifyColorBand(0.494), "49.4% rounds to 49% -> Warning");
    AssertEqual(QuotaColorBand.Warning, QuotaMath.ClassifyColorBand(0.25), "25% -> Warning");
    AssertEqual(QuotaColorBand.Warning, QuotaMath.ClassifyColorBand(0.245), "24.5% rounds to 25% -> Warning");
    AssertEqual(QuotaColorBand.Low, QuotaMath.ClassifyColorBand(0.244), "24.4% rounds to 24% -> Low");
    AssertEqual(QuotaColorBand.Low, QuotaMath.ClassifyColorBand(0.004), "<1% -> Low");
    AssertEqual(QuotaColorBand.Normal, QuotaMath.ClassifyColorBand(double.NaN), "NaN -> Normal fallback");
    AssertEqual(QuotaColorBand.Normal, QuotaMath.ClassifyColorBand(double.PositiveInfinity), "Infinity -> Normal fallback");

    await RunOnStaAsync(() =>
    {
        ProviderSnapshot MakeSnap(double? p5, double? p7, bool isStale = false, bool ex5 = false, bool ex7 = false) => new()
        {
            Service = ServiceId.Codex,
            DisplayName = "Codex",
            State = isStale ? ProviderState.Stale : ProviderState.Ok,
            IsStale = isStale,
            CapturedAtUtc = baseNow,
            Groups =
            [
                new QuotaGroupSnapshot
                {
                    Id = "default",
                    Windows =
                    [
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.FiveHour,
                            DurationMinutes = QuotaMath.FiveHourMinutes,
                            RemainingPercent = p5,
                            IsExhausted = ex5,
                            ResetsAtUtc = baseNow.AddHours(2)
                        },
                        new QuotaWindowSnapshot
                        {
                            WindowKind = QuotaWindowKind.SevenDay,
                            DurationMinutes = QuotaMath.SevenDayMinutes,
                            RemainingPercent = p7,
                            IsExhausted = ex7,
                            ResetsAtUtc = baseNow.AddDays(3)
                        }
                    ]
                }
            ]
        };

        var vm = new MainViewModel([ServiceId.Codex], () => baseNow, () => cst);

        // 1. 50%-100% stays original cool monochrome (including 49.6% which displays "50%")
        vm.UpdateSnapshot(MakeSnap(49.6, 50.0));
        var dNormal = vm.Discs.Single().Data;
        AssertEqual("50%", dNormal.Detail.Windows[0].ValueText, "49.6% displays as 50%");
        AssertEqual(MonoPalette.ArcOuter, dNormal.OuterRing.ArcBrush, "50% outer stays silver-white");
        AssertEqual(MonoPalette.ArcInner, dNormal.InnerRing.ArcBrush, "50% inner stays cool gray");
        AssertEqual(MonoPalette.ArcOuter, dNormal.Detail.Windows[0].Bar.ArcBrush, "50% detail bar matches outer");
        AssertEqual(MonoPalette.ArcInner, dNormal.Detail.Windows[1].Bar.ArcBrush, "50% detail bar matches inner");

        // 2. 25%-49% turns warm amber with outer-bright / inner-subdued hierarchy
        vm.UpdateSnapshot(MakeSnap(49.4, 24.6));
        var dWarn = vm.Discs.Single().Data;
        AssertEqual("49%", dWarn.Detail.Windows[0].ValueText, "49.4% displays as 49%");
        AssertEqual("25%", dWarn.Detail.Windows[1].ValueText, "24.6% displays as 25%");
        AssertEqual(MonoPalette.ArcOuterWarn, dWarn.OuterRing.ArcBrush, "49% outer uses warm amber");
        AssertEqual(MonoPalette.ArcInnerWarn, dWarn.InnerRing.ArcBrush, "25% inner uses deeper amber");
        AssertEqual(MonoPalette.ArcOuterWarn, dWarn.Detail.Windows[0].Bar.ArcBrush, "49% detail bar uses warm amber");
        AssertEqual(MonoPalette.ArcInnerWarn, dWarn.Detail.Windows[1].Bar.ArcBrush, "25% detail bar uses deeper amber");

        // 3. <25% turns coral red with outer-bright / inner-subdued hierarchy
        vm.UpdateSnapshot(MakeSnap(24.4, 0.4));
        var dLow = vm.Discs.Single().Data;
        AssertEqual("24%", dLow.Detail.Windows[0].ValueText, "24.4% displays as 24%");
        AssertEqual("<1%", dLow.Detail.Windows[1].ValueText, "0.4% displays as <1%");
        AssertEqual(MonoPalette.ArcOuterLow, dLow.OuterRing.ArcBrush, "24% outer uses coral red");
        AssertEqual(MonoPalette.ArcInnerLow, dLow.InnerRing.ArcBrush, "<1% inner uses deeper coral red");
        AssertEqual(MonoPalette.ArcOuterLow, dLow.Detail.Windows[0].Bar.ArcBrush, "24% detail bar uses coral red");
        AssertEqual(MonoPalette.ArcInnerLow, dLow.Detail.Windows[1].Bar.ArcBrush, "<1% detail bar uses deeper coral red");

        // 4. Stale snapshots preserve hue band while desaturating/dimming
        vm.UpdateSnapshot(MakeSnap(78.0, 35.0, isStale: true));
        var dStaleMix = vm.Discs.Single().Data;
        AssertEqual(MonoPalette.ArcOuterStale, dStaleMix.OuterRing.ArcBrush, "stale >=50% outer uses stale silver");
        AssertEqual(MonoPalette.ArcInnerWarnStale, dStaleMix.InnerRing.ArcBrush, "stale 25-49% inner uses stale amber");

        vm.UpdateSnapshot(MakeSnap(18.0, 12.0, isStale: true));
        var dStaleLow = vm.Discs.Single().Data;
        AssertEqual(MonoPalette.ArcOuterLowStale, dStaleLow.OuterRing.ArcBrush, "stale <25% outer uses stale red");
        AssertEqual(MonoPalette.ArcInnerLowStale, dStaleLow.InnerRing.ArcBrush, "stale <25% inner uses stale inner red");

        // 5. 0% exhausted uses dark-red depleted track (ring outer/inner vs detail bar vs stale)
        vm.UpdateSnapshot(MakeSnap(0.0, 0.0, isStale: false, ex5: true, ex7: true));
        var dEx = vm.Discs.Single().Data;
        AssertEqual(RingVisualMode.Exhausted, dEx.OuterRing.Mode, "0% outer mode");
        AssertEqual(MonoPalette.ExhaustedOuter, dEx.OuterRing.TrackBrush, "0% outer ring dark-red track");
        AssertEqual(MonoPalette.ExhaustedInner, dEx.InnerRing.TrackBrush, "0% inner ring dark-red track");
        AssertEqual(MonoPalette.ExhaustedDetail, dEx.Detail.Windows[0].Bar.TrackBrush, "0% detail bar dark-red track");

        vm.UpdateSnapshot(MakeSnap(0.0, 0.0, isStale: true, ex5: true, ex7: true));
        var dExStale = vm.Discs.Single().Data;
        AssertEqual(MonoPalette.ExhaustedStale, dExStale.OuterRing.TrackBrush, "stale 0% ring muted dark-red track");
        AssertEqual(MonoPalette.ExhaustedDetailStale, dExStale.Detail.Windows[0].Bar.TrackBrush, "stale 0% detail bar muted dark-red track");

        // 6. Real WPF pixel check on ConcentricQuotaRing (amber outer 38% + red inner 18%)
        vm.UpdateSnapshot(MakeSnap(38.0, 18.0));
        var dRender = vm.Discs.Single().Data;
        var ring = new ConcentricQuotaRing
        {
            Width = 42,
            Height = 42,
            OuterLayer = dRender.OuterRing,
            InnerLayer = dRender.InnerRing,
            Glyph = BrandGlyph.OpenAi,
            GlyphBrush = dRender.GlyphBrush
        };
        ring.Measure(new System.Windows.Size(42, 42));
        ring.Arrange(new System.Windows.Rect(0, 0, 42, 42));
        var ringRtb = new System.Windows.Media.Imaging.RenderTargetBitmap(42, 42, 96, 96, System.Windows.Media.PixelFormats.Pbgra32);
        ringRtb.Render(ring);
        var ringPixels = new byte[42 * 42 * 4];
        ringRtb.CopyPixels(ringPixels, 42 * 4, 0);
        (byte R, byte G, byte B, byte A) ReadRingPixel(int x, int y)
        {
            var idx = (y * 42 + x) * 4;
            return (ringPixels[idx + 2], ringPixels[idx + 1], ringPixels[idx], ringPixels[idx + 3]);
        }

        // Sample 30 deg clockwise from 12 o'clock on outer (r=19.3 -> 31,4) and inner (r=14.25 -> 28,9)
        var outerPx = ReadRingPixel(31, 4);
        var innerPx = ReadRingPixel(28, 9);
        Assert(outerPx.A > 140 && outerPx.R > outerPx.G && outerPx.G > outerPx.B + 30,
            $"38% outer ring pixel should render warm amber, got RGBA=({outerPx.R},{outerPx.G},{outerPx.B},{outerPx.A})");
        Assert(innerPx.A > 120 && innerPx.R > innerPx.G + 40 && innerPx.R > innerPx.B + 40,
            $"18% inner ring pixel should render coral red, got RGBA=({innerPx.R},{innerPx.G},{innerPx.B},{innerPx.A})");

        // 7. Tray icon bitmap stays strictly monochrome even when quotas are in <25% / 0% bands
        foreach (var isLightTaskbar in new[] { false, true })
        {
            using var trayBmp = TrayController.RenderTrayBitmap(
                new TrayRingSummary(0.18, 0.18, 0.0, TrayRingSeverity.Value, "CreditShow · 最低剩余 18%"),
                256,
                isLightTaskbar);
            var maxChroma = 0;
            for (var y = 0; y < trayBmp.Height; y += 2)
            {
                for (var x = 0; x < trayBmp.Width; x += 2)
                {
                    var c = trayBmp.GetPixel(x, y);
                    if (c.A < 20) continue;
                    var chroma = Math.Max(c.R, Math.Max(c.G, c.B)) - Math.Min(c.R, Math.Min(c.G, c.B));
                    if (chroma > maxChroma) maxChroma = chroma;
                }
            }

            Assert(maxChroma <= 32, $"tray icon (light={isLightTaskbar}) must remain pure monochrome, got maxChroma={maxChroma}");
        }
    });
});

Console.WriteLine($"SUMMARY: passed={passed}, failed={failed}");
return failed == 0 ? 0 : 1;

static string CreateTempDir()
{
    var dir = Path.Combine(Path.GetTempPath(), "CreditShowTests_" + Guid.NewGuid().ToString("N"));
    Directory.CreateDirectory(dir);
    return dir;
}

static (int X, int Y) SampleRingPoint(double logicalRadius, double angleDegrees)
{
    var rad = angleDegrees * Math.PI / 180.0;
    var x = (int)Math.Round((64.0 + logicalRadius * Math.Cos(rad)) * 2.0);
    var y = (int)Math.Round((64.0 + logicalRadius * Math.Sin(rad)) * 2.0);
    return (x, y);
}

static Task RunOnStaAsync(Action action)
{
    var tcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
    var thread = new Thread(() =>
    {
        try
        {
            action();
            tcs.SetResult();
        }
        catch (Exception ex)
        {
            tcs.SetException(ex);
        }
    });
    thread.SetApartmentState(ApartmentState.STA);
    thread.Start();
    return tcs.Task;
}

static byte[] BuildZipBytes(params (string EntryName, string Content)[] entries)
{
    using var ms = new MemoryStream();
    using (var archive = new ZipArchive(ms, ZipArchiveMode.Create, leaveOpen: true))
    {
        foreach (var (name, content) in entries)
        {
            var entry = archive.CreateEntry(name);
            using var writer = new StreamWriter(entry.Open(), Encoding.UTF8);
            writer.Write(content);
        }
    }
    return ms.ToArray();
}

sealed class StubProvider(ServiceId service, Func<DateTimeOffset, CancellationToken, Task<ProviderSnapshot>> handler) : IQuotaProvider
{
    public ServiceId Service => service;
    public string DisplayName => QuotaMath.GetDefaultDisplayName(service);
    public string SourceLabel => QuotaMath.GetDefaultSourceLabel(service);
    public bool IsPassiveEventSource => false;
    public Task<ProviderSnapshot> FetchAsync(DateTimeOffset nowUtc, CancellationToken cancellationToken) => handler(nowUtc, cancellationToken);
}

sealed class StubCodexClient(Func<CodexRpcExchangeResult> handler) : ICodexAppServerClient
{
    public Task<CodexRpcExchangeResult> ReadAccountAndRateLimitsAsync(TimeSpan timeout, CancellationToken cancellationToken) =>
        Task.FromResult(handler());
}

sealed class StubHttpHandler(Func<HttpRequestMessage, HttpResponseMessage> handler) : HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
        Task.FromResult(handler(request));
}

using System.ComponentModel;
using System.Diagnostics;
using System.Text;

namespace CreditShow.Core;

public sealed record ProcessRunResult(
    int ExitCode,
    string StdOut,
    string StdErr,
    bool TimedOut = false,
    bool NotFound = false,
    string? StartError = null);

public interface IProcessRunner
{
    Task<ProcessRunResult> RunAsync(
        string fileName,
        IReadOnlyList<string> arguments,
        TimeSpan timeout,
        CancellationToken cancellationToken);
}

public sealed class SystemProcessRunner(Action<ProcessStartInfo>? configure = null) : IProcessRunner
{
    public async Task<ProcessRunResult> RunAsync(
        string fileName,
        IReadOnlyList<string> arguments,
        TimeSpan timeout,
        CancellationToken cancellationToken)
    {
        var psi = ExecutableLocator.CreateStartInfo(fileName, arguments);
        configure?.Invoke(psi);
        using var process = new Process { StartInfo = psi };

        try
        {
            if (!process.Start())
            {
                return new ProcessRunResult(-1, string.Empty, string.Empty, StartError: $"无法启动 {Path.GetFileName(fileName)}");
            }
        }
        catch (Win32Exception ex) when (ex.NativeErrorCode is 2 or 3)
        {
            return new ProcessRunResult(-1, string.Empty, string.Empty, NotFound: true, StartError: ex.Message);
        }
        catch (FileNotFoundException ex)
        {
            return new ProcessRunResult(-1, string.Empty, string.Empty, NotFound: true, StartError: ex.Message);
        }
        catch (Exception ex)
        {
            return new ProcessRunResult(-1, string.Empty, string.Empty, StartError: ex.Message);
        }

        process.StandardInput.Close();
        var stdoutTask = process.StandardOutput.ReadToEndAsync(CancellationToken.None);
        var stderrTask = process.StandardError.ReadToEndAsync(CancellationToken.None);

        using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        linkedCts.CancelAfter(timeout);

        try
        {
            await process.WaitForExitAsync(linkedCts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            TryKillTree(process);
            return new ProcessRunResult(-1, await SafeReadAsync(stdoutTask).ConfigureAwait(false), await SafeReadAsync(stderrTask).ConfigureAwait(false), TimedOut: true);
        }
        catch (OperationCanceledException)
        {
            TryKillTree(process);
            throw;
        }

        var stdout = await SafeReadAsync(stdoutTask).ConfigureAwait(false);
        var stderr = await SafeReadAsync(stderrTask).ConfigureAwait(false);
        return new ProcessRunResult(process.ExitCode, stdout, stderr);
    }

    public static void TryKillTree(Process process)
    {
        try
        {
            if (!process.HasExited)
            {
                process.Kill(entireProcessTree: true);
            }
        }
        catch
        {
        }
    }

    private static async Task<string> SafeReadAsync(Task<string> task)
    {
        try
        {
            return await task.WaitAsync(TimeSpan.FromSeconds(1)).ConfigureAwait(false);
        }
        catch
        {
            return string.Empty;
        }
    }
}

public static class ExecutableLocator
{
    public static ProcessStartInfo CreateStartInfo(string fileName, IReadOnlyList<string> arguments)
    {
        var ext = Path.GetExtension(fileName);
        var psi = new ProcessStartInfo
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false),
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };

        if (OperatingSystem.IsWindows()
            && (ext.Equals(".cmd", StringComparison.OrdinalIgnoreCase) || ext.Equals(".bat", StringComparison.OrdinalIgnoreCase)))
        {
            var comSpec = Environment.GetEnvironmentVariable("ComSpec") ?? "cmd.exe";
            psi.FileName = comSpec;
            var cmdLine = BuildCmdLine(fileName, arguments);
            psi.Arguments = $"/d /s /c \"{cmdLine}\"";
        }
        else
        {
            psi.FileName = fileName;
            foreach (var arg in arguments)
            {
                psi.ArgumentList.Add(arg);
            }

            if (!OperatingSystem.IsWindows())
            {
                EnrichUnixPath(psi, Path.GetDirectoryName(fileName));
            }
        }

        return psi;
    }

    public static string? FindCodexExecutable(string? overridePath = null)
    {
        if (!string.IsNullOrWhiteSpace(overridePath))
        {
            var normalized = overridePath.Trim().Trim('"');
            return !string.IsNullOrWhiteSpace(normalized) && File.Exists(normalized) ? normalized : null;
        }

        if (!OperatingSystem.IsWindows())
        {
            var unixMatch = FindOnUnixSearchPaths("codex");
            if (unixMatch is not null)
            {
                return unixMatch;
            }

            var userHome = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string[] macCandidates =
            [
                "/Applications/Codex.app/Contents/Resources/codex",
                Path.Combine(userHome, "Applications", "Codex.app", "Contents", "Resources", "codex")
            ];
            return macCandidates.FirstOrDefault(File.Exists);
        }

        var fromPath = FindOnPath("codex", [".exe", ".cmd", ".bat"]);
        if (fromPath is not null)
        {
            var native = TryResolveNpmCodexNativeExe(fromPath);
            return native ?? fromPath;
        }

        var npmCmd = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "npm", "codex.cmd");
        if (File.Exists(npmCmd))
        {
            return TryResolveNpmCodexNativeExe(npmCmd) ?? npmCmd;
        }

        var desktopBinRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OpenAI", "Codex", "bin");
        if (Directory.Exists(desktopBinRoot))
        {
            var latest = Directory.EnumerateDirectories(desktopBinRoot)
                .Select(d => Path.Combine(d, "codex.exe"))
                .Where(File.Exists)
                .OrderByDescending(File.GetLastWriteTimeUtc)
                .FirstOrDefault();
            if (latest is not null)
            {
                return latest;
            }
        }

        return null;
    }

    public static string? FindAgyExecutable(string? overridePath = null)
    {
        if (!string.IsNullOrWhiteSpace(overridePath))
        {
            var normalized = overridePath.Trim().Trim('"');
            return !string.IsNullOrWhiteSpace(normalized) && File.Exists(normalized) ? normalized : null;
        }

        if (!OperatingSystem.IsWindows())
        {
            var unixMatch = FindOnUnixSearchPaths("agy");
            if (unixMatch is not null)
            {
                return unixMatch;
            }

            var userHome = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string[] unixCandidates =
            [
                Path.Combine(userHome, ".local", "bin", "agy"),
                Path.Combine(userHome, ".agy", "bin", "agy"),
                Path.Combine(userHome, "Library", "Application Support", "agy", "bin", "agy")
            ];
            return unixCandidates.FirstOrDefault(File.Exists);
        }

        var fromPath = FindOnPath("agy", [".exe", ".cmd", ".bat"]);
        if (fromPath is not null)
        {
            return fromPath;
        }

        var localAgy = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "agy", "bin", "agy.exe");
        return File.Exists(localAgy) ? localAgy : null;
    }

    public static bool IsAntigravityDesktopAppInstalled()
    {
        if (OperatingSystem.IsMacOS())
        {
            var userHome = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            return Directory.Exists("/Applications/Antigravity.app")
                || Directory.Exists(Path.Combine(userHome, "Applications", "Antigravity.app"));
        }

        if (!OperatingSystem.IsWindows())
        {
            return false;
        }

        var localPrograms = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Programs",
            "antigravity",
            "Antigravity.exe");
        if (File.Exists(localPrograms))
        {
            return true;
        }

        var programFiles = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            "Antigravity",
            "Antigravity.exe");
        return File.Exists(programFiles);
    }

    public static string? FindClaudeExecutable(string? overridePath = null)
    {
        if (!string.IsNullOrWhiteSpace(overridePath))
        {
            var normalized = overridePath.Trim().Trim('"');
            return !string.IsNullOrWhiteSpace(normalized) && File.Exists(normalized) ? normalized : null;
        }

        if (!OperatingSystem.IsWindows())
        {
            var unixMatch = FindOnUnixSearchPaths("claude");
            if (unixMatch is not null)
            {
                return unixMatch;
            }

            var userHome = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string[] unixCandidates =
            [
                Path.Combine(userHome, ".local", "bin", "claude"),
                Path.Combine(userHome, ".claude", "local", "claude")
            ];
            return unixCandidates.FirstOrDefault(File.Exists);
        }

        var fromPath = FindOnPath("claude", [".exe", ".cmd", ".bat"]);
        if (fromPath is not null)
        {
            return TryResolveNpmClaudeNativeExe(fromPath) ?? fromPath;
        }

        var localBin = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin", "claude.exe");
        if (File.Exists(localBin))
        {
            return localBin;
        }

        var npmCmd = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "npm", "claude.cmd");
        if (File.Exists(npmCmd))
        {
            return TryResolveNpmClaudeNativeExe(npmCmd) ?? npmCmd;
        }

        return null;
    }

    private static string? FindOnUnixSearchPaths(string commandName)
    {
        var fromPath = FindOnPath(commandName, [""]);
        if (fromPath is not null)
        {
            return fromPath;
        }

        foreach (var dir in GetDefaultUnixBinDirectories())
        {
            var candidate = Path.Combine(dir, commandName);
            if (File.Exists(candidate))
            {
                return candidate;
            }
        }

        return null;
    }

    private static IReadOnlyList<string> GetDefaultUnixBinDirectories()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var dirs = new List<string>
        {
            Path.Combine(home, ".local", "bin"),
            "/opt/homebrew/bin",
            "/usr/local/bin",
            Path.Combine(home, ".npm-global", "bin"),
            Path.Combine(home, ".volta", "bin"),
            Path.Combine(home, ".bun", "bin"),
            Path.Combine(home, ".cargo", "bin"),
            Path.Combine(home, ".asdf", "shims"),
            Path.Combine(home, ".local", "share", "mise", "shims"),
            Path.Combine(home, ".fnm", "aliases", "default", "bin")
        };

        var nvmDir = Path.Combine(home, ".nvm", "versions", "node");
        if (Directory.Exists(nvmDir))
        {
            try
            {
                var latestNodeBin = Directory.EnumerateDirectories(nvmDir)
                    .OrderByDescending(static d => d, StringComparer.OrdinalIgnoreCase)
                    .Select(d => Path.Combine(d, "bin"))
                    .FirstOrDefault(Directory.Exists);
                if (latestNodeBin is not null)
                {
                    dirs.Add(latestNodeBin);
                }
            }
            catch
            {
            }
        }

        return dirs;
    }

    private static void EnrichUnixPath(ProcessStartInfo psi, string? executableDirectory)
    {
        var existing = Environment.GetEnvironmentVariable("PATH") ?? string.Empty;
        var segments = existing.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList();
        var seen = new HashSet<string>(segments, StringComparer.Ordinal);

        if (!string.IsNullOrWhiteSpace(executableDirectory) && seen.Add(executableDirectory))
        {
            segments.Insert(0, executableDirectory);
        }

        foreach (var dir in GetDefaultUnixBinDirectories())
        {
            if (Directory.Exists(dir) && seen.Add(dir))
            {
                segments.Add(dir);
            }
        }

        psi.Environment["PATH"] = string.Join(Path.PathSeparator, segments);
    }

    public static string? FindOnPath(string commandName, IReadOnlyList<string> extensions)
    {
        var pathVar = Environment.GetEnvironmentVariable("PATH");
        if (string.IsNullOrWhiteSpace(pathVar))
        {
            return null;
        }

        foreach (var rawDir in pathVar.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            var dir = rawDir.Trim('"');
            if (string.IsNullOrEmpty(dir))
            {
                continue;
            }

            foreach (var ext in extensions)
            {
                var candidate = Path.Combine(dir, commandName + ext);
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }
        }

        return null;
    }

    private static string? TryResolveNpmCodexNativeExe(string wrapperPath)
    {
        var dir = Path.GetDirectoryName(wrapperPath);
        if (string.IsNullOrEmpty(dir))
        {
            return null;
        }

        var native = Path.Combine(dir, "node_modules", "@openai", "codex", "node_modules", "@openai", "codex-win32-x64", "vendor", "x86_64-pc-windows-msvc", "bin", "codex.exe");
        return File.Exists(native) ? native : null;
    }

    private static string? TryResolveNpmClaudeNativeExe(string wrapperPath)
    {
        var dir = Path.GetDirectoryName(wrapperPath);
        if (string.IsNullOrEmpty(dir))
        {
            return null;
        }

        var native = Path.Combine(dir, "node_modules", "@anthropic-ai", "claude-code", "bin", "claude.exe");
        return File.Exists(native) ? native : null;
    }

    private static string BuildCmdLine(string fileName, IReadOnlyList<string> arguments)
    {
        var parts = new List<string>(arguments.Count + 1) { QuoteIfNeeded(fileName) };
        foreach (var arg in arguments)
        {
            parts.Add(QuoteIfNeeded(arg));
        }

        return string.Join(' ', parts);
    }

    private static string QuoteIfNeeded(string value)
    {
        if (value.Length == 0)
        {
            return "\"\"";
        }

        return value.IndexOfAny([' ', '\t', '"', '&', '(', ')', '^']) >= 0
            ? $"\"{value.Replace("\"", "\\\"")}\""
            : value;
    }
}

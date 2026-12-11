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

public sealed class SystemProcessRunner : IProcessRunner
{
    public async Task<ProcessRunResult> RunAsync(
        string fileName,
        IReadOnlyList<string> arguments,
        TimeSpan timeout,
        CancellationToken cancellationToken)
    {
        var psi = ExecutableLocator.CreateStartInfo(fileName, arguments);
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

        if (ext.Equals(".cmd", StringComparison.OrdinalIgnoreCase) || ext.Equals(".bat", StringComparison.OrdinalIgnoreCase))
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
        }

        return psi;
    }

    public static string? FindCodexExecutable(string? overridePath = null)
    {
        if (!string.IsNullOrWhiteSpace(overridePath))
        {
            return File.Exists(overridePath) ? overridePath : null;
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
            return File.Exists(overridePath) ? overridePath : null;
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

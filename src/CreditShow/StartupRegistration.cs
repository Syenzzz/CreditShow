using System.IO;
using System.Security;
using Microsoft.Win32;

namespace CreditShow;

internal static class StartupRegistration
{
    public const string DefaultRunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public const string DefaultValueName = "CreditShow";

    public static string? ResolveExecutablePath(string? candidatePath = null)
    {
        var raw = (candidatePath ?? Environment.ProcessPath)?.Trim();
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        var fullPath = NormalizePath(raw);
        var fileName = Path.GetFileName(fullPath);
        if (string.IsNullOrWhiteSpace(fileName)
            || fileName.Equals("dotnet.exe", StringComparison.OrdinalIgnoreCase)
            || !fileName.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        return fullPath;
    }

    public static string FormatCommand(string executablePath) => $"\"{NormalizePath(executablePath)}\"";

    public static bool IsEnabled(
        string? executablePath,
        string runKeyPath = DefaultRunKeyPath,
        string valueName = DefaultValueName)
    {
        var resolved = ResolveExecutablePath(executablePath);
        if (resolved is null)
        {
            return false;
        }

        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(runKeyPath, writable: false);
            var registered = ExtractExecutablePath(key?.GetValue(valueName) as string);
            return registered is not null
                && string.Equals(registered, resolved, StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception ex) when (ex is SecurityException or UnauthorizedAccessException or IOException)
        {
            return false;
        }
    }

    public static bool TrySetEnabled(
        bool enabled,
        string? executablePath,
        out string? errorMessage,
        string runKeyPath = DefaultRunKeyPath,
        string valueName = DefaultValueName)
    {
        errorMessage = null;
        try
        {
            if (enabled)
            {
                var resolved = ResolveExecutablePath(executablePath);
                if (resolved is null)
                {
                    errorMessage = "当前启动方式不支持设置开机自启。";
                    return false;
                }

                var command = FormatCommand(resolved);
                using var readKey = Registry.CurrentUser.OpenSubKey(runKeyPath, writable: false);
                if (string.Equals(readKey?.GetValue(valueName) as string, command, StringComparison.Ordinal))
                {
                    return true;
                }

                using var writeKey = Registry.CurrentUser.CreateSubKey(runKeyPath, writable: true);
                if (writeKey is null)
                {
                    errorMessage = "无法打开 Windows 启动项注册表。";
                    return false;
                }

                writeKey.SetValue(valueName, command, RegistryValueKind.String);
                return true;
            }

            using (var readKey = Registry.CurrentUser.OpenSubKey(runKeyPath, writable: false))
            {
                if (readKey?.GetValue(valueName) is null)
                {
                    return true;
                }
            }

            using var key = Registry.CurrentUser.OpenSubKey(runKeyPath, writable: true);
            key?.DeleteValue(valueName, throwOnMissingValue: false);
            return true;
        }
        catch (Exception ex) when (ex is SecurityException or UnauthorizedAccessException or IOException)
        {
            errorMessage = $"无法更新开机自启设置：{ex.Message}";
            return false;
        }
    }

    private static string? ExtractExecutablePath(string? command)
    {
        var trimmed = command?.Trim();
        if (string.IsNullOrEmpty(trimmed))
        {
            return null;
        }

        if (trimmed[0] == '"')
        {
            var closingQuote = trimmed.IndexOf('"', 1);
            if (closingQuote <= 1)
            {
                return null;
            }

            trimmed = trimmed[1..closingQuote].Trim();
        }

        return string.IsNullOrEmpty(trimmed) ? null : NormalizePath(trimmed);
    }

    private static string NormalizePath(string path)
    {
        try
        {
            return Path.GetFullPath(path.Trim());
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException)
        {
            return path.Trim();
        }
    }
}

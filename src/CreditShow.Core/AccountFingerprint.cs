using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace CreditShow.Core;

public static class AccountFingerprint
{
    private const uint TokenQuery = 0x0008;
    private const int TokenStatisticsClass = 10;

    public static string? Compute(params string?[] parts)
    {
        var normalized = parts
            .Where(static p => !string.IsNullOrWhiteSpace(p))
            .Select(static p => p!.Trim().ToLowerInvariant())
            .ToArray();

        if (normalized.Length == 0)
        {
            return null;
        }

        var joined = string.Join("\u001f", normalized);
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(joined));
        return Convert.ToHexStringLower(hash.AsSpan(0, 16));
    }

    public static string? ComputeScoped(string scope, params string?[] parts)
    {
        if (string.IsNullOrWhiteSpace(scope) || !parts.Any(static p => !string.IsNullOrWhiteSpace(p)))
        {
            return null;
        }

        return Compute([scope, .. parts]);
    }

    public static string GetCurrentLogonSessionId()
    {
        if (!OperatingSystem.IsWindows())
        {
            return $"{Environment.UserDomainName}\\{Environment.UserName}";
        }

        if (!OpenProcessToken(GetCurrentProcess(), TokenQuery, out var tokenHandle))
        {
            return $"{Environment.UserDomainName}\\{Environment.UserName}";
        }

        try
        {
            var size = Marshal.SizeOf<TokenStatistics>();
            var buffer = Marshal.AllocHGlobal(size);
            try
            {
                if (GetTokenInformation(tokenHandle, TokenStatisticsClass, buffer, size, out _))
                {
                    var stats = Marshal.PtrToStructure<TokenStatistics>(buffer);
                    return $"{stats.AuthenticationIdHigh:x8}-{stats.AuthenticationIdLow:x8}";
                }
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
        }
        finally
        {
            CloseHandle(tokenHandle);
        }

        return $"{Environment.UserDomainName}\\{Environment.UserName}";
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TokenStatistics
    {
        public uint TokenIdLow;
        public int TokenIdHigh;
        public uint AuthenticationIdLow;
        public int AuthenticationIdHigh;
        public long ExpirationTime;
        public int TokenType;
        public int ImpersonationLevel;
        public uint DynamicCharged;
        public uint DynamicAvailable;
        public uint GroupCount;
        public uint PrivilegeCount;
        public uint ModifiedIdLow;
        public int ModifiedIdHigh;
    }

    [DllImport("kernel32.dll")]
    private static extern nint GetCurrentProcess();

    [DllImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseHandle(nint hObject);

    [DllImport("advapi32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool OpenProcessToken(nint processHandle, uint desiredAccess, out nint tokenHandle);

    [DllImport("advapi32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetTokenInformation(
        nint tokenHandle,
        int tokenInformationClass,
        nint tokenInformation,
        int tokenInformationLength,
        out int returnLength);
}

using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Net.Http.Headers;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace CreditShow.Core;

public enum UpdateCheckStatus
{
    UpToDate,
    UpdateAvailable,
    Failed
}

public sealed record ReleaseUpdateInfo(
    string TagName,
    string Version,
    string Title,
    string ReleaseNotes,
    string ReleasePageUrl,
    string? DownloadUrl,
    string? AssetName,
    long? AssetSizeBytes,
    string? ExpectedSha256,
    DateTimeOffset? PublishedAtUtc);

public sealed record UpdateCheckResult(
    UpdateCheckStatus Status,
    string CurrentVersion,
    ReleaseUpdateInfo? Release = null,
    string? ErrorMessage = null);

public sealed record UpdateDownloadProgress(
    long BytesReceived,
    long? TotalBytes,
    string Stage)
{
    public double? Fraction => TotalBytes is > 0 ? Math.Clamp((double)BytesReceived / TotalBytes.Value, 0.0, 1.0) : null;
}

public sealed record PreparedUpdate(
    string StagingDirectory,
    string TargetDirectory,
    string ExecutableName,
    string ScriptPath,
    string CleanupDirectory);

public readonly record struct AppVersion(
    int Major,
    int Minor,
    int Patch,
    string? PreRelease = null) : IComparable<AppVersion>
{
    public static bool TryParse(string? raw, out AppVersion version)
    {
        version = default;
        if (string.IsNullOrWhiteSpace(raw))
        {
            return false;
        }

        var text = raw.Trim();
        if (text.StartsWith('v') || text.StartsWith('V'))
        {
            text = text[1..];
        }

        var plusIndex = text.IndexOf('+');
        if (plusIndex >= 0)
        {
            text = text[..plusIndex];
        }

        string? preRelease = null;
        var dashIndex = text.IndexOf('-');
        if (dashIndex >= 0)
        {
            preRelease = text[(dashIndex + 1)..].Trim();
            if (string.IsNullOrEmpty(preRelease))
            {
                preRelease = null;
            }

            text = text[..dashIndex];
        }

        var parts = text.Split('.', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length is < 2 or > 4)
        {
            return false;
        }

        if (!int.TryParse(parts[0], out var major) || major < 0
            || !int.TryParse(parts[1], out var minor) || minor < 0)
        {
            return false;
        }

        var patch = 0;
        if (parts.Length >= 3 && (!int.TryParse(parts[2], out patch) || patch < 0))
        {
            return false;
        }

        version = new AppVersion(major, minor, patch, preRelease);
        return true;
    }

    public int CompareTo(AppVersion other)
    {
        var cmp = Major.CompareTo(other.Major);
        if (cmp != 0) return cmp;

        cmp = Minor.CompareTo(other.Minor);
        if (cmp != 0) return cmp;

        cmp = Patch.CompareTo(other.Patch);
        if (cmp != 0) return cmp;

        var thisPre = string.IsNullOrEmpty(PreRelease);
        var otherPre = string.IsNullOrEmpty(other.PreRelease);
        if (thisPre && otherPre) return 0;
        if (thisPre) return 1;
        if (otherPre) return -1;

        return ComparePreRelease(PreRelease!, other.PreRelease!);
    }

    private static int ComparePreRelease(string left, string right)
    {
        var leftParts = left.Split('.');
        var rightParts = right.Split('.');
        var len = Math.Min(leftParts.Length, rightParts.Length);
        for (var i = 0; i < len; i++)
        {
            var lIsNum = int.TryParse(leftParts[i], out var lNum);
            var rIsNum = int.TryParse(rightParts[i], out var rNum);
            int cmp;
            if (lIsNum && rIsNum)
            {
                cmp = lNum.CompareTo(rNum);
            }
            else if (lIsNum != rIsNum)
            {
                cmp = lIsNum ? -1 : 1;
            }
            else
            {
                cmp = StringComparer.OrdinalIgnoreCase.Compare(leftParts[i], rightParts[i]);
            }

            if (cmp != 0) return cmp;
        }

        return leftParts.Length.CompareTo(rightParts.Length);
    }

    public override string ToString() =>
        string.IsNullOrEmpty(PreRelease) ? $"{Major}.{Minor}.{Patch}" : $"{Major}.{Minor}.{Patch}-{PreRelease}";

    public string ToTag() => $"v{this}";
}

public sealed partial class AppUpdater
{
    public const string RepositoryOwner = "Syenzzz";
    public const string RepositoryName = "CreditShow";
    public const string RepositoryUrl = $"https://github.com/{RepositoryOwner}/{RepositoryName}";
    public const string LatestReleaseApiUrl = $"https://api.github.com/repos/{RepositoryOwner}/{RepositoryName}/releases/latest";
    public const string LatestReleaseManifestUrl = $"https://github.com/{RepositoryOwner}/{RepositoryName}/releases/latest/download/latest.json";
    public const string LatestReleaseWebUrl = $"https://github.com/{RepositoryOwner}/{RepositoryName}/releases/latest";

    [GeneratedRegex(@"<li\b[^>]*>.*?</li>", RegexOptions.IgnoreCase | RegexOptions.Singleline | RegexOptions.CultureInvariant)]
    private static partial Regex ListItemRegex();

    [GeneratedRegex(@"href\s*=\s*[""']([^""']+)[""']", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex HrefRegex();

    [GeneratedRegex(@"\bsha256:([0-9a-f]{64})\b", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Sha256Regex();

    private readonly HttpClient _http;
    private readonly string _apiUrl;
    private readonly string _webLatestUrl;
    private readonly string _latestManifestUrl;

    public AppUpdater(
        HttpClient? httpClient = null,
        string? apiUrl = null,
        string? webLatestUrl = null,
        string? latestManifestUrl = null)
    {
        _http = httpClient ?? CreateDefaultHttpClient();
        _apiUrl = apiUrl ?? LatestReleaseApiUrl;
        _webLatestUrl = webLatestUrl ?? LatestReleaseWebUrl;
        _latestManifestUrl = latestManifestUrl ?? LatestReleaseManifestUrl;
    }

    public static HttpClient CreateDefaultHttpClient()
    {
        var handler = new HttpClientHandler
        {
            AllowAutoRedirect = true,
            AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate
        };
        var client = new HttpClient(handler)
        {
            Timeout = Timeout.InfiniteTimeSpan
        };
        client.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("CreditShow", GetCurrentVersion()));
        client.DefaultRequestHeaders.Accept.Add(new MediaTypeWithQualityHeaderValue("application/vnd.github+json"));
        return client;
    }

    public static string GetCurrentVersion(Assembly? assembly = null)
    {
        assembly ??= Assembly.GetEntryAssembly() ?? typeof(AppUpdater).Assembly;
        var info = assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
        if (AppVersion.TryParse(info, out var parsedInfo))
        {
            return parsedInfo.ToString();
        }

        var ver = assembly.GetName().Version;
        if (ver is not null)
        {
            var patch = ver.Build >= 0 ? ver.Build : 0;
            return $"{ver.Major}.{ver.Minor}.{patch}";
        }

        return "1.0.0";
    }

    public static bool IsNewerVersion(string currentVersion, string candidateVersion) =>
        AppVersion.TryParse(currentVersion, out var current)
        && AppVersion.TryParse(candidateVersion, out var candidate)
        && candidate.CompareTo(current) > 0;

    public async Task<UpdateCheckResult> CheckForUpdatesAsync(
        string? currentVersion = null,
        CancellationToken cancellationToken = default)
    {
        var current = string.IsNullOrWhiteSpace(currentVersion) ? GetCurrentVersion() : currentVersion.Trim();
        if (!AppVersion.TryParse(current, out var parsedCurrent))
        {
            parsedCurrent = new AppVersion(1, 0, 0);
            current = parsedCurrent.ToString();
        }

        try
        {
            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeoutCts.CancelAfter(TimeSpan.FromSeconds(15));
            using var request = new HttpRequestMessage(HttpMethod.Get, _apiUrl);
            request.Headers.TryAddWithoutValidation("X-GitHub-Api-Version", "2022-11-28");
            using var response = await _http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeoutCts.Token);

            if (response.StatusCode is HttpStatusCode.Forbidden or HttpStatusCode.TooManyRequests)
            {
                return await TryCheckViaManifestAsync(parsedCurrent, timeoutCts.Token, cancellationToken)
                    ?? await CheckViaWebRedirectFallbackAsync(parsedCurrent, timeoutCts.Token, cancellationToken);
            }

            if (response.StatusCode == HttpStatusCode.NotFound)
            {
                return new UpdateCheckResult(UpdateCheckStatus.UpToDate, parsedCurrent.ToString());
            }

            if (!response.IsSuccessStatusCode)
            {
                return new UpdateCheckResult(
                    UpdateCheckStatus.Failed,
                    parsedCurrent.ToString(),
                    ErrorMessage: $"检查更新失败（HTTP {(int)response.StatusCode}）");
            }

            await using var stream = await response.Content.ReadAsStreamAsync(timeoutCts.Token);
            using var doc = await JsonDocument.ParseAsync(stream, cancellationToken: timeoutCts.Token);
            var release = ParseLatestReleaseJson(doc.RootElement);
            return BuildUpdateCheckResult(parsedCurrent, release);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or JsonException)
        {
            return new UpdateCheckResult(
                UpdateCheckStatus.Failed,
                parsedCurrent.ToString(),
                ErrorMessage: $"无法连接更新服务器：{ex.Message}");
        }
    }

    private static UpdateCheckResult BuildUpdateCheckResult(AppVersion current, ReleaseUpdateInfo? release)
    {
        if (release is null)
        {
            return new UpdateCheckResult(UpdateCheckStatus.UpToDate, current.ToString());
        }

        if (AppVersion.TryParse(release.Version, out var remoteVersion) && remoteVersion.CompareTo(current) > 0)
        {
            return new UpdateCheckResult(UpdateCheckStatus.UpdateAvailable, current.ToString(), release);
        }

        return new UpdateCheckResult(UpdateCheckStatus.UpToDate, current.ToString(), release);
    }

    private async Task<UpdateCheckResult?> TryCheckViaManifestAsync(
        AppVersion current,
        CancellationToken requestToken,
        CancellationToken outerCancellationToken)
    {
        if (string.IsNullOrWhiteSpace(_latestManifestUrl))
        {
            return null;
        }

        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, _latestManifestUrl);
            using var response = await _http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, requestToken);
            if (!response.IsSuccessStatusCode)
            {
                return null;
            }

            await using var stream = await response.Content.ReadAsStreamAsync(requestToken);
            using var doc = await JsonDocument.ParseAsync(stream, cancellationToken: requestToken);
            var release = ParseLatestReleaseJson(doc.RootElement);
            return release is null ? null : BuildUpdateCheckResult(current, release);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or JsonException
            && !outerCancellationToken.IsCancellationRequested)
        {
            return null;
        }
    }

    private async Task<UpdateCheckResult> CheckViaWebRedirectFallbackAsync(
        AppVersion current,
        CancellationToken requestToken,
        CancellationToken outerCancellationToken)
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, _webLatestUrl);
            using var response = await _http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, requestToken);
            var finalUri = response.RequestMessage?.RequestUri;
            if (!response.IsSuccessStatusCode || finalUri is null)
            {
                return new UpdateCheckResult(
                    UpdateCheckStatus.Failed,
                    current.ToString(),
                    ErrorMessage: "GitHub API 请求受限，且无法读取最新发布页。");
            }

            var tag = ExtractTagFromReleaseUri(finalUri);
            if (tag is null || !AppVersion.TryParse(tag, out var remoteVersion))
            {
                return new UpdateCheckResult(UpdateCheckStatus.UpToDate, current.ToString());
            }

            string? downloadUrl = null;
            string? assetName = null;
            string? expectedSha256 = null;
            if (remoteVersion.CompareTo(current) > 0)
            {
                (downloadUrl, assetName, expectedSha256) = await TryResolveExpandedAssetAsync(finalUri, tag, requestToken, outerCancellationToken);
            }

            var release = new ReleaseUpdateInfo(
                TagName: tag,
                Version: remoteVersion.ToString(),
                Title: $"CreditShow {tag}",
                ReleaseNotes: string.Empty,
                ReleasePageUrl: finalUri.AbsoluteUri,
                DownloadUrl: downloadUrl,
                AssetName: assetName,
                AssetSizeBytes: null,
                ExpectedSha256: expectedSha256,
                PublishedAtUtc: null);

            var status = remoteVersion.CompareTo(current) > 0
                ? UpdateCheckStatus.UpdateAvailable
                : UpdateCheckStatus.UpToDate;
            return new UpdateCheckResult(status, current.ToString(), release);
        }
        catch (OperationCanceledException) when (outerCancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            return new UpdateCheckResult(
                UpdateCheckStatus.Failed,
                current.ToString(),
                ErrorMessage: $"无法连接 GitHub：{ex.Message}");
        }
    }

    private async Task<(string? Url, string? Name, string? Sha256)> TryResolveExpandedAssetAsync(
        Uri releaseUri,
        string tag,
        CancellationToken requestToken,
        CancellationToken outerCancellationToken)
    {
        if (!releaseUri.Scheme.Equals(Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            return (null, null, null);
        }

        try
        {
            var expandedUri = new Uri(releaseUri, $"/{RepositoryOwner}/{RepositoryName}/releases/expanded_assets/{Uri.EscapeDataString(tag)}");
            using var request = new HttpRequestMessage(HttpMethod.Get, expandedUri);
            using var response = await _http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, requestToken);
            if (!response.IsSuccessStatusCode)
            {
                return (null, null, null);
            }

            var html = await response.Content.ReadAsStringAsync(requestToken);
            return ParseExpandedAssetsHtml(html, releaseUri, tag);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or UriFormatException
            && !outerCancellationToken.IsCancellationRequested)
        {
            return (null, null, null);
        }
    }

    internal static (string? Url, string? Name, string? Sha256) ParseExpandedAssetsHtml(string html, Uri releaseUri, string tag)
    {
        if (string.IsNullOrWhiteSpace(html)
            || !releaseUri.Scheme.Equals(Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            return (null, null, null);
        }

        var expectedPrefix = $"/{RepositoryOwner}/{RepositoryName}/releases/download/{Uri.EscapeDataString(tag)}/";
        (string? Url, string? Name, string? Sha256, int Score) best = (null, null, null, int.MinValue);

        foreach (Match itemMatch in ListItemRegex().Matches(html))
        {
            var itemHtml = itemMatch.Value;
            string? matchedUrl = null;
            string? matchedName = null;
            var matchedScore = int.MinValue;

            foreach (Match hrefMatch in HrefRegex().Matches(itemHtml))
            {
                var rawHref = WebUtility.HtmlDecode(hrefMatch.Groups[1].Value).Trim();
                if (!Uri.TryCreate(releaseUri, rawHref, out var assetUri)
                    || !assetUri.Scheme.Equals(Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
                    || !assetUri.Host.Equals(releaseUri.Host, StringComparison.OrdinalIgnoreCase)
                    || !assetUri.AbsolutePath.StartsWith(expectedPrefix, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                var relativeSegment = assetUri.AbsolutePath[expectedPrefix.Length..];
                if (string.IsNullOrEmpty(relativeSegment) || relativeSegment.Contains('/') || relativeSegment.Contains('\\'))
                {
                    continue;
                }

                var name = Uri.UnescapeDataString(relativeSegment);
                if (name.Contains('/') || name.Contains('\\') || !name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                var score = ScoreWindowsZipAsset(name);
                if (score > matchedScore)
                {
                    matchedUrl = assetUri.GetLeftPart(UriPartial.Path);
                    matchedName = name;
                    matchedScore = score;
                }
            }

            if (matchedScore > best.Score)
            {
                var shaMatch = Sha256Regex().Match(itemHtml);
                var sha256 = shaMatch.Success ? shaMatch.Groups[1].Value.ToLowerInvariant() : null;
                best = (matchedUrl, matchedName, sha256, matchedScore);
            }
        }

        return best.Score == int.MinValue ? (null, null, null) : (best.Url, best.Name, best.Sha256);
    }

    public static string? ExtractTagFromReleaseUri(Uri uri)
    {
        const string marker = "/releases/tag/";
        var path = uri.AbsolutePath;
        var index = path.IndexOf(marker, StringComparison.OrdinalIgnoreCase);
        if (index < 0)
        {
            return null;
        }

        var tag = Uri.UnescapeDataString(path[(index + marker.Length)..]).Trim('/');
        return string.IsNullOrWhiteSpace(tag) ? null : tag;
    }

    public static ReleaseUpdateInfo? ParseLatestReleaseJson(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object)
        {
            return null;
        }

        if (TryGetBool(root, "draft") == true || TryGetBool(root, "prerelease") == true)
        {
            return null;
        }

        var tagName = TryGetString(root, "tag_name")?.Trim();
        if (string.IsNullOrWhiteSpace(tagName) || !AppVersion.TryParse(tagName, out var parsed))
        {
            return null;
        }

        var title = TryGetString(root, "name")?.Trim();
        if (string.IsNullOrWhiteSpace(title))
        {
            title = $"CreditShow {tagName}";
        }

        var body = TryGetString(root, "body")?.Trim() ?? string.Empty;
        var htmlUrl = TryGetString(root, "html_url")?.Trim();
        if (string.IsNullOrWhiteSpace(htmlUrl))
        {
            htmlUrl = $"{RepositoryUrl}/releases/tag/{Uri.EscapeDataString(tagName)}";
        }

        DateTimeOffset? publishedAt = null;
        var publishedRaw = TryGetString(root, "published_at");
        if (!string.IsNullOrWhiteSpace(publishedRaw)
            && DateTimeOffset.TryParse(publishedRaw, out var parsedTime))
        {
            publishedAt = parsedTime.ToUniversalTime();
        }

        var (downloadUrl, assetName, assetSize, sha256) = SelectBestWindowsZipAsset(root);

        return new ReleaseUpdateInfo(
            TagName: tagName,
            Version: parsed.ToString(),
            Title: title,
            ReleaseNotes: body,
            ReleasePageUrl: htmlUrl,
            DownloadUrl: downloadUrl,
            AssetName: assetName,
            AssetSizeBytes: assetSize,
            ExpectedSha256: sha256,
            PublishedAtUtc: publishedAt);
    }

    private static (string? Url, string? Name, long? Size, string? Sha256) SelectBestWindowsZipAsset(JsonElement root)
    {
        if (!root.TryGetProperty("assets", out var assets) || assets.ValueKind != JsonValueKind.Array)
        {
            return (null, null, null, null);
        }

        (string? Url, string? Name, long? Size, string? Sha256, int Score) best = (null, null, null, null, int.MinValue);

        foreach (var asset in assets.EnumerateArray())
        {
            if (asset.ValueKind != JsonValueKind.Object)
            {
                continue;
            }

            var name = TryGetString(asset, "name")?.Trim();
            var url = TryGetString(asset, "browser_download_url")?.Trim();
            if (string.IsNullOrWhiteSpace(name) || string.IsNullOrWhiteSpace(url))
            {
                continue;
            }

            if (!name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            if (!Uri.TryCreate(url, UriKind.Absolute, out var uri)
                || !uri.Scheme.Equals(Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            var score = ScoreWindowsZipAsset(name);

            if (score > best.Score)
            {
                long? size = asset.TryGetProperty("size", out var sizeProp) && sizeProp.TryGetInt64(out var parsedSize)
                    ? parsedSize
                    : null;
                var digest = TryGetString(asset, "digest")?.Trim();
                string? sha256 = null;
                if (!string.IsNullOrWhiteSpace(digest)
                    && digest.StartsWith("sha256:", StringComparison.OrdinalIgnoreCase))
                {
                    sha256 = digest["sha256:".Length..].Trim();
                }

                best = (url, name, size, sha256, score);
            }
        }

        return best.Score == int.MinValue ? (null, null, null, null) : (best.Url, best.Name, best.Size, best.Sha256);
    }

    private static int ScoreWindowsZipAsset(string name)
    {
        var score = 0;
        if (name.Contains("win-x64", StringComparison.OrdinalIgnoreCase)) score += 100;
        else if (name.Contains("win", StringComparison.OrdinalIgnoreCase)) score += 50;
        if (name.Contains("creditshow", StringComparison.OrdinalIgnoreCase)) score += 20;
        if (name.Contains("framework", StringComparison.OrdinalIgnoreCase)) score -= 30;
        if (name.Contains("arm64", StringComparison.OrdinalIgnoreCase)) score -= 80;
        return score;
    }

    public async Task<PreparedUpdate> DownloadAndPrepareUpdateAsync(
        ReleaseUpdateInfo release,
        string updatesRootDirectory,
        string targetDirectory,
        string executableName = "CreditShow.exe",
        IProgress<UpdateDownloadProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(release.DownloadUrl)
            || !Uri.TryCreate(release.DownloadUrl, UriKind.Absolute, out var downloadUri)
            || !downloadUri.Scheme.Equals(Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException("当前发布版本未包含可自动下载的 Windows 压缩包，请打开发布页手动下载。");
        }

        var normalizedTarget = Path.GetFullPath(targetDirectory);
        EnsureDirectoryWritable(normalizedTarget);

        var safeTag = SanitizePathSegment(release.TagName);
        var tagDir = Path.Combine(Path.GetFullPath(updatesRootDirectory), safeTag);
        var zipPath = Path.Combine(tagDir, "package.zip");
        var tempZipPath = Path.Combine(tagDir, $"package.{Guid.NewGuid():N}.tmp");
        var stagingRoot = Path.Combine(tagDir, "staging");

        Directory.CreateDirectory(tagDir);

        try
        {
            progress?.Report(new UpdateDownloadProgress(0, release.AssetSizeBytes, "正在连接下载服务器…"));

            using (var request = new HttpRequestMessage(HttpMethod.Get, downloadUri))
            using (var response = await _http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken))
            {
                response.EnsureSuccessStatusCode();
                var totalBytes = response.Content.Headers.ContentLength ?? release.AssetSizeBytes;
                await using var input = await response.Content.ReadAsStreamAsync(cancellationToken);
                await using (var output = new FileStream(tempZipPath, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true))
                {
                    var buffer = new byte[81920];
                    long received = 0;
                    int read;
                    while ((read = await input.ReadAsync(buffer, cancellationToken)) > 0)
                    {
                        await output.WriteAsync(buffer.AsMemory(0, read), cancellationToken);
                        received += read;
                        progress?.Report(new UpdateDownloadProgress(received, totalBytes, "正在下载更新包…"));
                    }
                }
            }

            if (!string.IsNullOrWhiteSpace(release.ExpectedSha256))
            {
                progress?.Report(new UpdateDownloadProgress(1, 1, "正在校验文件完整性…"));
                var actualHash = ComputeFileSha256Hex(tempZipPath);
                if (!actualHash.Equals(release.ExpectedSha256.Trim(), StringComparison.OrdinalIgnoreCase))
                {
                    throw new InvalidDataException("更新包校验失败（SHA-256 不匹配），请重试或从发布页手动下载。");
                }
            }

            File.Move(tempZipPath, zipPath, overwrite: true);

            progress?.Report(new UpdateDownloadProgress(1, 1, "正在解压更新文件…"));
            if (Directory.Exists(stagingRoot))
            {
                Directory.Delete(stagingRoot, recursive: true);
            }

            Directory.CreateDirectory(stagingRoot);
            ExtractZipSafely(zipPath, stagingRoot);

            var payloadRoot = ResolvePayloadRoot(stagingRoot, executableName);
            if (payloadRoot is null)
            {
                throw new InvalidDataException($"更新包内未找到 {executableName}，请从发布页手动下载。");
            }

            var scriptPath = Path.Combine(Path.GetFullPath(updatesRootDirectory), "apply-update.ps1");
            WriteApplyUpdateScript(scriptPath);

            return new PreparedUpdate(payloadRoot, normalizedTarget, executableName, scriptPath, tagDir);
        }
        finally
        {
            if (File.Exists(tempZipPath))
            {
                try
                {
                    File.Delete(tempZipPath);
                }
                catch
                {
                }
            }
        }
    }

    public static void LaunchPreparedUpdate(PreparedUpdate prepared, int currentProcessId)
    {
        var psi = new ProcessStartInfo("powershell.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            WindowStyle = ProcessWindowStyle.Hidden
        };
        psi.ArgumentList.Add("-NoProfile");
        psi.ArgumentList.Add("-ExecutionPolicy");
        psi.ArgumentList.Add("Bypass");
        psi.ArgumentList.Add("-WindowStyle");
        psi.ArgumentList.Add("Hidden");
        psi.ArgumentList.Add("-File");
        psi.ArgumentList.Add(prepared.ScriptPath);
        psi.ArgumentList.Add("-OldPid");
        psi.ArgumentList.Add(currentProcessId.ToString());
        psi.ArgumentList.Add("-SourceDir");
        psi.ArgumentList.Add(prepared.StagingDirectory);
        psi.ArgumentList.Add("-TargetDir");
        psi.ArgumentList.Add(prepared.TargetDirectory);
        psi.ArgumentList.Add("-ExeName");
        psi.ArgumentList.Add(prepared.ExecutableName);
        psi.ArgumentList.Add("-CleanupDir");
        psi.ArgumentList.Add(prepared.CleanupDirectory);

        Process.Start(psi);
    }

    public static void ExtractZipSafely(string zipPath, string destinationDirectory)
    {
        var destRoot = Path.GetFullPath(destinationDirectory);
        if (!destRoot.EndsWith(Path.DirectorySeparatorChar))
        {
            destRoot += Path.DirectorySeparatorChar;
        }

        using var archive = ZipFile.OpenRead(zipPath);
        foreach (var entry in archive.Entries)
        {
            if (string.IsNullOrEmpty(entry.FullName))
            {
                continue;
            }

            var fullDestPath = Path.GetFullPath(Path.Combine(destRoot, entry.FullName));
            if (!fullDestPath.StartsWith(destRoot, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidDataException($"更新包包含非法路径：{entry.FullName}");
            }

            if (entry.FullName.EndsWith('/') || entry.FullName.EndsWith('\\'))
            {
                Directory.CreateDirectory(fullDestPath);
                continue;
            }

            var parentDir = Path.GetDirectoryName(fullDestPath);
            if (!string.IsNullOrEmpty(parentDir))
            {
                Directory.CreateDirectory(parentDir);
            }

            entry.ExtractToFile(fullDestPath, overwrite: true);
        }
    }

    public static string? ResolvePayloadRoot(string stagingRoot, string executableName)
    {
        if (File.Exists(Path.Combine(stagingRoot, executableName)))
        {
            return stagingRoot;
        }

        var subDirs = Directory.GetDirectories(stagingRoot);
        if (subDirs.Length == 1 && File.Exists(Path.Combine(subDirs[0], executableName)))
        {
            return subDirs[0];
        }

        return null;
    }

    public static string ComputeFileSha256Hex(string filePath)
    {
        using var stream = File.OpenRead(filePath);
        var hash = SHA256.HashData(stream);
        return Convert.ToHexString(hash).ToLowerInvariant();
    }

    private static void EnsureDirectoryWritable(string directory)
    {
        Directory.CreateDirectory(directory);
        var probe = Path.Combine(directory, $".creditshow-write-test-{Guid.NewGuid():N}.tmp");
        try
        {
            using (File.Create(probe))
            {
            }
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException)
        {
            throw new UnauthorizedAccessException("当前程序目录无写入权限，请打开发布页手动下载替换。", ex);
        }
        finally
        {
            if (File.Exists(probe))
            {
                try
                {
                    File.Delete(probe);
                }
                catch
                {
                }
            }
        }
    }

    private static void WriteApplyUpdateScript(string scriptPath)
    {
        const string script = """
param(
    [int]$OldPid,
    [string]$SourceDir,
    [string]$TargetDir,
    [string]$ExeName,
    [string]$CleanupDir
)

$ErrorActionPreference = 'Stop'

if ($OldPid -gt 0) {
    $deadline = [DateTime]::UtcNow.AddSeconds(20)
    while ([DateTime]::UtcNow -lt $deadline) {
        if (-not (Get-Process -Id $OldPid -ErrorAction SilentlyContinue)) {
            break
        }
        Start-Sleep -Milliseconds 200
    }
}

Start-Sleep -Milliseconds 350

$sourceFull = [System.IO.Path]::GetFullPath($SourceDir).TrimEnd('\', '/')
$targetFull = [System.IO.Path]::GetFullPath($TargetDir).TrimEnd('\', '/')

$maxAttempts = 8
for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
    try {
        foreach ($file in [System.IO.Directory]::GetFiles($sourceFull, '*', [System.IO.SearchOption]::AllDirectories)) {
            $rel = $file.Substring($sourceFull.Length).TrimStart('\', '/')
            $dest = Join-Path $targetFull $rel
            $destDir = [System.IO.Path]::GetDirectoryName($dest)
            if (-not [System.IO.Directory]::Exists($destDir)) {
                [System.IO.Directory]::CreateDirectory($destDir) | Out-Null
            }
            [System.IO.File]::Copy($file, $dest, $true)
        }
        break
    }
    catch {
        if ($attempt -eq $maxAttempts) {
            throw
        }
        Start-Sleep -Milliseconds 400
    }
}

$exePath = Join-Path $TargetDir $ExeName
if (Test-Path -LiteralPath $exePath) {
    Start-Process -FilePath $exePath -WorkingDirectory $TargetDir
}

if (-not [string]::IsNullOrWhiteSpace($CleanupDir) -and (Test-Path -LiteralPath $CleanupDir)) {
    try {
        Remove-Item -LiteralPath $CleanupDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    catch {
    }
}
""";
        var dir = Path.GetDirectoryName(scriptPath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        // Write UTF-8 with BOM so Windows PowerShell 5.1 decodes non-ASCII paths accurately.
        File.WriteAllText(scriptPath, script, new UTF8Encoding(encoderShouldEmitUTF8Identifier: true));
    }

    private static string SanitizePathSegment(string value)
    {
        var invalid = Path.GetInvalidFileNameChars();
        var sb = new StringBuilder(value.Length);
        foreach (var ch in value)
        {
            sb.Append(Array.IndexOf(invalid, ch) >= 0 || ch is '.' && sb.Length == 0 ? '_' : ch);
        }

        var result = sb.ToString().Trim();
        return string.IsNullOrEmpty(result) ? "latest" : result;
    }

    private static string? TryGetString(JsonElement obj, string propertyName) =>
        obj.TryGetProperty(propertyName, out var prop) && prop.ValueKind == JsonValueKind.String
            ? prop.GetString()
            : null;

    private static bool? TryGetBool(JsonElement obj, string propertyName) =>
        obj.TryGetProperty(propertyName, out var prop) && prop.ValueKind is JsonValueKind.True or JsonValueKind.False
            ? prop.GetBoolean()
            : null;
}

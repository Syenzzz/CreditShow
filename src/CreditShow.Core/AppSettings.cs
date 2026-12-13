using System.Text.Json;
using System.Text.Json.Serialization;

namespace CreditShow.Core;

public enum DockEdge
{
    None = 0,
    Left = 1,
    Right = 2,
    Top = 3,
    Bottom = 4
}

public sealed record CreditShowPaths
{
    public string DataDirectory { get; init; }
    public string SettingsPath => Path.Combine(DataDirectory, "settings.json");
    public string SnapshotsCachePath => Path.Combine(DataDirectory, "snapshots.json");
    public string ClaudeBridgeSnapshotPath => Path.Combine(DataDirectory, "claude-statusline-snapshot.json");
    public string UpdatesDirectory => Path.Combine(DataDirectory, "updates");
    public string ClaudeStatusLineBackupPath => ResolveClaudeStatusLineBackupPath();
    public string ClaudeSettingsPath { get; init; }
    public string ClaudeUserStatePath { get; init; }

    public CreditShowPaths(
        string? dataDirectory = null,
        string? claudeSettingsPath = null,
        string? claudeUserStatePath = null)
    {
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var claudeConfigDir = NormalizeDirectoryPath(Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR"));
        var defaultDataDir = OperatingSystem.IsMacOS()
            ? Path.Combine(userProfile, "Library", "Application Support", "CreditShow")
            : Path.Combine(localAppData, "CreditShow");
        DataDirectory = dataDirectory ?? defaultDataDir;
        ClaudeSettingsPath = claudeSettingsPath ?? (claudeConfigDir is not null
            ? Path.Combine(claudeConfigDir, "settings.json")
            : Path.Combine(userProfile, ".claude", "settings.json"));
        ClaudeUserStatePath = claudeUserStatePath ?? (claudeConfigDir is not null
            ? Path.Combine(claudeConfigDir, ".claude.json")
            : Path.Combine(userProfile, ".claude.json"));
    }

    private string ResolveClaudeStatusLineBackupPath()
    {
        var defaultSettings = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            ".claude",
            "settings.json");
        var normalizedCurrent = NormalizePathForComparison(ClaudeSettingsPath);
        var normalizedDefault = NormalizePathForComparison(defaultSettings);
        if (string.Equals(normalizedCurrent, normalizedDefault, StringComparison.OrdinalIgnoreCase))
        {
            return Path.Combine(DataDirectory, "claude-statusline-backup.json");
        }

        var scope = AccountFingerprint.ComputeScoped("claude-settings", normalizedCurrent) ?? "custom";
        return Path.Combine(DataDirectory, $"claude-statusline-backup-{scope}.json");
    }

    private static string? NormalizeDirectoryPath(string? raw)
    {
        var trimmed = raw?.Trim();
        if (string.IsNullOrEmpty(trimmed))
        {
            return null;
        }

        if (trimmed.Length >= 2 && trimmed[0] == '"' && trimmed[^1] == '"')
        {
            trimmed = trimmed[1..^1].Trim();
            if (string.IsNullOrEmpty(trimmed))
            {
                return null;
            }
        }

        return NormalizePathForComparison(trimmed);
    }

    private static string NormalizePathForComparison(string path)
    {
        try
        {
            return Path.TrimEndingDirectorySeparator(Path.GetFullPath(path.Trim()));
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException)
        {
            return Path.TrimEndingDirectorySeparator(path.Trim());
        }
    }
}

public sealed record AppSettings
{
    public static readonly ServiceId[] AllServices = [ServiceId.Codex, ServiceId.Antigravity, ServiceId.Claude];
    public static readonly ServiceId[] DefaultVisibleServices = [ServiceId.Codex, ServiceId.Antigravity];
    public static readonly string[] AntigravityPlanOptions = ["Free", "Plus", "Pro", "Ultra"];

    public double? WindowLeft { get; init; }
    public double? WindowTop { get; init; }
    public double WindowWidth { get; init; } = WindowPlacementHelper.DockWindowWidth;
    public bool Topmost { get; init; } = true;
    public bool SnapToEdge { get; init; } = true;
    public bool LaunchAtStartup { get; init; } = true;
    public DockEdge DockedEdge { get; init; } = DockEdge.Right;
    public int AutoRefreshMinutes { get; init; } = 5;
    public List<ServiceId>? VisibleServices { get; init; }
    public List<ServiceId>? ServiceOrder { get; init; }
    public string? AntigravityPlanLabel { get; init; }
    public string? IgnoredUpdateVersion { get; init; }

    public static IReadOnlyList<ServiceId> NormalizeServiceOrder(IReadOnlyList<ServiceId>? order)
    {
        var normalized = new List<ServiceId>(AllServices.Length);
        if (order is not null)
        {
            foreach (var service in order)
            {
                if (AllServices.Contains(service) && !normalized.Contains(service))
                {
                    normalized.Add(service);
                }
            }
        }

        foreach (var service in AllServices)
        {
            if (!normalized.Contains(service))
            {
                normalized.Add(service);
            }
        }

        return normalized;
    }

    public IReadOnlyList<ServiceId> GetNormalizedServiceOrder() => NormalizeServiceOrder(ServiceOrder);

    public static string? NormalizeAntigravityPlanLabel(string? raw)
    {
        var trimmed = raw?.Trim();
        if (string.IsNullOrEmpty(trimmed))
        {
            return null;
        }

        return AntigravityPlanOptions.FirstOrDefault(option => option.Equals(trimmed, StringComparison.OrdinalIgnoreCase));
    }

    public IReadOnlyList<ServiceId> GetNormalizedVisibleServices()
    {
        var order = GetNormalizedServiceOrder();
        IReadOnlyCollection<ServiceId> source = VisibleServices ?? (IReadOnlyCollection<ServiceId>)DefaultVisibleServices;
        var normalized = order
            .Where(source.Contains)
            .ToArray();
        return normalized.Length > 0 ? normalized : [order[0]];
    }

    public AppSettings WithServiceVisibility(ServiceId service, bool visible)
    {
        var current = GetNormalizedVisibleServices().ToList();
        if (visible)
        {
            if (!current.Contains(service))
            {
                current.Add(service);
            }
        }
        else if (current.Count > 1)
        {
            current.Remove(service);
        }

        var ordered = GetNormalizedServiceOrder().Where(current.Contains).ToList();
        return this with { VisibleServices = ordered };
    }

    public AppSettings WithServiceOrder(IReadOnlyList<ServiceId> order)
    {
        var normalizedOrder = NormalizeServiceOrder(order).ToList();
        IReadOnlyCollection<ServiceId> source = VisibleServices ?? (IReadOnlyCollection<ServiceId>)DefaultVisibleServices;
        var orderedVisible = normalizedOrder.Where(source.Contains).ToList();
        if (orderedVisible.Count == 0)
        {
            orderedVisible.Add(normalizedOrder[0]);
        }

        return this with
        {
            ServiceOrder = normalizedOrder,
            VisibleServices = orderedVisible
        };
    }
}

public readonly record struct RectBounds(double Left, double Top, double Width, double Height)
{
    public double Right => Left + Width;
    public double Bottom => Top + Height;
}

public static class WindowPlacementHelper
{
    public const double ShadowMargin = 20;
    public const double EdgeGap = 0;
    public const double DockCardWidth = 60;
    public const double DockWindowWidth = DockCardWidth + ShadowMargin * 2;
    public const double VerticalEdgeSnapThreshold = 78;
    public const double HorizontalEdgePreviewThreshold = 58;
    private const double PreviewHysteresis = 16;
    private const double Inset = EdgeGap - ShadowMargin;

    public static bool IsHorizontalEdge(DockEdge edge) => edge is DockEdge.Top or DockEdge.Bottom;

    public static (double Left, double Top, DockEdge Edge) ResolvePlacement(
        double? savedLeft,
        double? savedTop,
        double windowWidth,
        double windowHeight,
        bool snapToEdge,
        DockEdge preferredEdge,
        IReadOnlyList<RectBounds> workAreas,
        RectBounds primaryWorkArea)
    {
        var w = double.IsFinite(windowWidth) && windowWidth > 0 ? windowWidth : DockWindowWidth;
        var h = double.IsFinite(windowHeight) && windowHeight > 0 ? windowHeight : 162;

        if (!savedLeft.HasValue || !savedTop.HasValue || !double.IsFinite(savedLeft.Value) || !double.IsFinite(savedTop.Value))
        {
            var defaultLeft = Math.Max(primaryWorkArea.Left + Inset, primaryWorkArea.Right - w - Inset);
            var defaultTop = primaryWorkArea.Top + Math.Max(16, (primaryWorkArea.Height - h) * 0.28);
            return (defaultLeft, ClampY(defaultTop, h, primaryWorkArea), snapToEdge ? DockEdge.Right : DockEdge.None);
        }

        var target = FindBestWorkArea(savedLeft.Value, savedTop.Value, w, h, workAreas, primaryWorkArea);
        var minLeft = target.Left + Inset;
        var maxLeft = Math.Max(minLeft, target.Right - w - Inset);
        var left = Math.Clamp(savedLeft.Value, minLeft, maxLeft);
        var top = ClampY(savedTop.Value, h, target);

        if (!snapToEdge)
        {
            return (left, top, DockEdge.None);
        }

        return AnchorToEdge(left, top, w, h, preferredEdge, target);
    }

    public static (double Left, double Top, DockEdge Edge) SnapAfterDrag(
        double currentLeft,
        double currentTop,
        double windowWidth,
        double windowHeight,
        bool snapToEdge,
        IReadOnlyList<RectBounds> workAreas,
        RectBounds primaryWorkArea)
    {
        var w = double.IsFinite(windowWidth) && windowWidth > 0 ? windowWidth : DockWindowWidth;
        var h = double.IsFinite(windowHeight) && windowHeight > 0 ? windowHeight : 162;
        var target = FindBestWorkArea(currentLeft, currentTop, w, h, workAreas, primaryWorkArea);
        var minLeft = target.Left + Inset;
        var maxLeft = Math.Max(minLeft, target.Right - w - Inset);
        var left = Math.Clamp(currentLeft, minLeft, maxLeft);
        var top = ClampY(currentTop, h, target);

        return snapToEdge
            ? SnapToNearestEdge(left, top, w, h, target)
            : (left, top, DockEdge.None);
    }

    public static (DockEdge Edge, double Distance) DetectPreviewEdge(
        double centerX,
        double centerY,
        double bodyThickness,
        DockEdge currentPreview,
        IReadOnlyList<RectBounds> workAreas,
        RectBounds primaryWorkArea)
    {
        var half = Math.Max(10, bodyThickness / 2.0);
        var target = FindBestWorkArea(centerX - half, centerY - half, half * 2, half * 2, workAreas, primaryWorkArea);

        var distLeft = Math.Max(0, (centerX - half) - target.Left);
        var distRight = Math.Max(0, target.Right - (centerX + half));
        var distTop = Math.Max(0, (centerY - half) - target.Top);
        var distBottom = Math.Max(0, target.Bottom - (centerY + half));

        var vertThreshold = IsHorizontalEdge(currentPreview)
            ? VerticalEdgeSnapThreshold + PreviewHysteresis
            : VerticalEdgeSnapThreshold;
        var horizThreshold = currentPreview is DockEdge.Left or DockEdge.Right
            ? HorizontalEdgePreviewThreshold + PreviewHysteresis
            : HorizontalEdgePreviewThreshold;

        var minVert = Math.Min(distTop, distBottom);
        var minHoriz = Math.Min(distLeft, distRight);

        if (minVert <= vertThreshold && minVert <= minHoriz + (IsHorizontalEdge(currentPreview) ? 14 : 0))
        {
            return distTop <= distBottom ? (DockEdge.Top, distTop) : (DockEdge.Bottom, distBottom);
        }

        if (minHoriz <= horizThreshold)
        {
            return distLeft <= distRight ? (DockEdge.Left, distLeft) : (DockEdge.Right, distRight);
        }

        return (DockEdge.None, Math.Min(minVert, minHoriz));
    }

    public static (double Left, double Top, DockEdge Edge, bool IsHorizontal) SnapAfterDragOriented(
        double centerX,
        double centerY,
        double verticalWindowWidth,
        double verticalWindowHeight,
        double horizontalWindowWidth,
        double horizontalWindowHeight,
        bool snapToEdge,
        bool currentlyHorizontal,
        IReadOnlyList<RectBounds> workAreas,
        RectBounds primaryWorkArea)
    {
        var refW = currentlyHorizontal ? horizontalWindowWidth : verticalWindowWidth;
        var refH = currentlyHorizontal ? horizontalWindowHeight : verticalWindowHeight;
        var target = FindBestWorkArea(centerX - refW / 2.0, centerY - refH / 2.0, refW, refH, workAreas, primaryWorkArea);

        var bodyHalf = DockCardWidth / 2.0;
        var distLeft = Math.Max(0, (centerX - bodyHalf) - target.Left);
        var distRight = Math.Max(0, target.Right - (centerX + bodyHalf));
        var distTop = Math.Max(0, (centerY - bodyHalf) - target.Top);
        var distBottom = Math.Max(0, target.Bottom - (centerY + bodyHalf));
        var minVert = Math.Min(distTop, distBottom);
        var minHoriz = Math.Min(distLeft, distRight);

        var preferHorizontal = minVert <= VerticalEdgeSnapThreshold && minVert < minHoriz;
        if (!snapToEdge)
        {
            var freeW = preferHorizontal ? horizontalWindowWidth : verticalWindowWidth;
            var freeH = preferHorizontal ? horizontalWindowHeight : verticalWindowHeight;
            var freeLeft = ClampX(centerX - freeW / 2.0, freeW, target);
            var freeTop = ClampY(centerY - freeH / 2.0, freeH, target);
            return (freeLeft, freeTop, DockEdge.None, preferHorizontal);
        }

        DockEdge edge;
        if (preferHorizontal)
        {
            edge = distTop <= distBottom ? DockEdge.Top : DockEdge.Bottom;
        }
        else
        {
            edge = distLeft <= distRight ? DockEdge.Left : DockEdge.Right;
        }

        var isHorizontal = IsHorizontalEdge(edge);
        var w = isHorizontal ? horizontalWindowWidth : verticalWindowWidth;
        var h = isHorizontal ? horizontalWindowHeight : verticalWindowHeight;
        var rawLeft = ClampX(centerX - w / 2.0, w, target);
        var rawTop = ClampY(centerY - h / 2.0, h, target);
        var anchored = AnchorToEdge(rawLeft, rawTop, w, h, edge, target);
        return (anchored.Left, anchored.Top, anchored.Edge, isHorizontal);
    }

    private static (double Left, double Top, DockEdge Edge) AnchorToEdge(
        double left,
        double top,
        double w,
        double h,
        DockEdge edge,
        RectBounds target) => edge switch
    {
        DockEdge.Left => (target.Left + Inset, top, DockEdge.Left),
        DockEdge.Right => (Math.Max(target.Left + Inset, target.Right - w - Inset), top, DockEdge.Right),
        DockEdge.Top => (left, target.Top + Inset, DockEdge.Top),
        DockEdge.Bottom => (left, Math.Max(target.Top + Inset, target.Bottom - h - Inset), DockEdge.Bottom),
        _ => SnapToNearestEdge(left, top, w, h, target)
    };

    private static (double Left, double Top, DockEdge Edge) SnapToNearestEdge(
        double left,
        double top,
        double windowWidth,
        double windowHeight,
        RectBounds area)
    {
        var distLeft = Math.Abs(left - (area.Left + Inset));
        var distRight = Math.Abs((area.Right - windowWidth - Inset) - left);
        var distTop = Math.Abs(top - (area.Top + Inset));
        var distBottom = Math.Abs((area.Bottom - windowHeight - Inset) - top);

        var minHoriz = Math.Min(distLeft, distRight);
        var minVert = Math.Min(distTop, distBottom);

        if (minVert <= VerticalEdgeSnapThreshold && minVert < minHoriz)
        {
            return distTop <= distBottom
                ? (left, area.Top + Inset, DockEdge.Top)
                : (left, Math.Max(area.Top + Inset, area.Bottom - windowHeight - Inset), DockEdge.Bottom);
        }

        // Always anchor flush to the closer left/right desktop edge when snap-to-edge is enabled.
        return distLeft <= distRight
            ? (area.Left + Inset, top, DockEdge.Left)
            : (Math.Max(area.Left + Inset, area.Right - windowWidth - Inset), top, DockEdge.Right);
    }

    private static double ClampX(double left, double windowWidth, RectBounds area)
    {
        var minLeft = area.Left + Inset;
        var maxLeft = Math.Max(minLeft, area.Right - windowWidth - Inset);
        return Math.Clamp(left, minLeft, maxLeft);
    }

    private static double ClampY(double top, double windowHeight, RectBounds area)
    {
        var minTop = area.Top + Inset;
        var maxTop = Math.Max(minTop, area.Bottom - windowHeight - Inset);
        return Math.Clamp(top, minTop, maxTop);
    }

    private static RectBounds FindBestWorkArea(
        double left,
        double top,
        double width,
        double height,
        IReadOnlyList<RectBounds> workAreas,
        RectBounds primary)
    {
        if (workAreas.Count == 0)
        {
            return primary;
        }

        var cx = left + width / 2.0;
        var cy = top + height / 2.0;
        foreach (var area in workAreas)
        {
            if (cx >= area.Left && cx <= area.Right && cy >= area.Top && cy <= area.Bottom)
            {
                return area;
            }
        }

        var right = left + width;
        var bottom = top + height;
        RectBounds? bestOverlapArea = null;
        double maxOverlap = 0;

        foreach (var area in workAreas)
        {
            var ox = Math.Max(0, Math.Min(right, area.Right) - Math.Max(left, area.Left));
            var oy = Math.Max(0, Math.Min(bottom, area.Bottom) - Math.Max(top, area.Top));
            var overlap = ox * oy;
            if (overlap > maxOverlap)
            {
                maxOverlap = overlap;
                bestOverlapArea = area;
            }
        }

        return bestOverlapArea ?? primary;
    }
}

public static class AtomicJsonStore
{
    public static readonly JsonSerializerOptions SerializerOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) }
    };

    public static T? Load<T>(string path) where T : class
    {
        try
        {
            if (!File.Exists(path))
            {
                return null;
            }

            var json = File.ReadAllText(path);
            return JsonSerializer.Deserialize<T>(json, SerializerOptions);
        }
        catch
        {
            return null;
        }
    }

    public static void Save<T>(string path, T value)
    {
        var dir = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        var tempPath = $"{path}.{Environment.ProcessId}.{Guid.NewGuid():N}.tmp";
        try
        {
            var json = JsonSerializer.Serialize(value, SerializerOptions);
            File.WriteAllText(tempPath, json, new System.Text.UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
            File.Move(tempPath, path, overwrite: true);
        }
        finally
        {
            if (File.Exists(tempPath))
            {
                try
                {
                    File.Delete(tempPath);
                }
                catch
                {
                }
            }
        }
    }

    public static void SaveRawUtf8(string path, string content)
    {
        var dir = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        var tempPath = $"{path}.{Environment.ProcessId}.{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllText(tempPath, content, new System.Text.UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
            File.Move(tempPath, path, overwrite: true);
        }
        finally
        {
            if (File.Exists(tempPath))
            {
                try
                {
                    File.Delete(tempPath);
                }
                catch
                {
                }
            }
        }
    }
}

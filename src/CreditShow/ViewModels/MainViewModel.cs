using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using CreditShow.Controls;
using CreditShow.Core;
using CreditShow.Core.Providers;
using MediaBrush = System.Windows.Media.Brush;
using MediaColor = System.Windows.Media.Color;
using WpfOrientation = System.Windows.Controls.Orientation;

namespace CreditShow.ViewModels;

public enum TrayRingSeverity
{
    NoData,
    Value
}

public sealed record TrayRingSummary(
    double? MinRemainingFraction,
    double? MinFiveHourFraction,
    double? MinSevenDayFraction,
    TrayRingSeverity Severity,
    string TooltipText);

public sealed record DetailWindowViewModel(
    string Label,
    string ValueText,
    string? ResetText,
    RingLayerState Bar,
    MediaBrush ValueBrush)
{
    public Visibility BarVisibility => Bar.Mode == RingVisualMode.Hidden ? Visibility.Collapsed : Visibility.Visible;
}

public sealed record QuotaDetailViewModel
{
    public string Title { get; init; } = string.Empty;
    public string? PlanBadge { get; init; }
    public string? StatusBadge { get; init; }
    public string? StatusDetail { get; init; }
    public bool IsClaude { get; init; }
    public bool CanConnectClaude { get; init; }
    public bool CanInstallAntigravityCli { get; init; }
    public Visibility PlanBadgeVisibility => string.IsNullOrWhiteSpace(PlanBadge) ? Visibility.Collapsed : Visibility.Visible;
    public Visibility StatusDetailVisibility => string.IsNullOrWhiteSpace(StatusDetail) ? Visibility.Collapsed : Visibility.Visible;
    public Visibility ClaudeActionsVisibility => IsClaude ? Visibility.Visible : Visibility.Collapsed;
    public Visibility ClaudeConnectVisibility => CanConnectClaude ? Visibility.Visible : Visibility.Collapsed;
    public Visibility AntigravityInstallVisibility => CanInstallAntigravityCli ? Visibility.Visible : Visibility.Collapsed;
    public IReadOnlyList<DetailWindowViewModel> Windows { get; init; } = [];
    public Visibility BadgeVisibility => string.IsNullOrWhiteSpace(StatusBadge) ? Visibility.Collapsed : Visibility.Visible;
}

public sealed record RingDiscViewModel
{
    public (ServiceId Service, string? GroupId) Key { get; init; }
    public BrandGlyph Glyph { get; init; }
    public MediaBrush GlyphBrush { get; init; } = MonoPalette.GlyphActive;
    public RingLayerState OuterRing { get; init; } = MainViewModel.MissingOuterRing;
    public RingLayerState InnerRing { get; init; } = MainViewModel.MissingInnerRing;
    public Thickness VerticalItemMargin { get; init; }
    public Thickness HorizontalItemMargin { get; init; }
    public Visibility SeparatorVisibility { get; init; } = Visibility.Collapsed;
    public string TooltipText { get; init; } = string.Empty;
    public string AutomationName { get; init; } = string.Empty;
    public QuotaDetailViewModel Detail { get; init; } = new();
}

public sealed class RingDiscItem(RingDiscViewModel data) : INotifyPropertyChanged
{
    public RingDiscViewModel Data { get; private set; } = data;

    public void Update(RingDiscViewModel next)
    {
        var oldDetail = Data.Detail;
        var nextDetail = next.Detail;
        if (oldDetail == (nextDetail with { Windows = oldDetail.Windows }) && oldDetail.Windows.SequenceEqual(nextDetail.Windows))
        {
            next = next with { Detail = oldDetail };
        }

        if (Data != next)
        {
            Data = next;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Data)));
        }
    }

    public event PropertyChangedEventHandler? PropertyChanged;
}

public sealed class ServiceOrderItem(ServiceId service, string displayName) : INotifyPropertyChanged
{
    private bool _isVisible;
    private bool _isDragging;

    public ServiceId Service { get; } = service;
    public string DisplayName { get; } = displayName;

    public bool IsVisible
    {
        get => _isVisible;
        set
        {
            if (_isVisible != value)
            {
                _isVisible = value;
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsVisible)));
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(LabelOpacity)));
            }
        }
    }

    public double LabelOpacity => _isVisible ? 1.0 : 0.45;

    public bool IsDragging
    {
        get => _isDragging;
        set
        {
            if (_isDragging != value)
            {
                _isDragging = value;
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsDragging)));
            }
        }
    }

    public event PropertyChangedEventHandler? PropertyChanged;
}

public sealed class MainViewModel : INotifyPropertyChanged
{
    internal static readonly RingLayerState HiddenRing = new(RingVisualMode.Hidden, 0, MonoPalette.TrackOuter, MonoPalette.TrackOuter);
    internal static readonly RingLayerState MissingOuterRing = new(RingVisualMode.Missing, 0, MonoPalette.MissingOuter, MonoPalette.MissingOuter);
    internal static readonly RingLayerState MissingInnerRing = new(RingVisualMode.Missing, 0, MonoPalette.MissingInner, MonoPalette.MissingInner);

    private readonly Dictionary<ServiceId, ProviderSnapshot> _latest = new();
    private readonly Func<DateTimeOffset> _clock;
    private readonly Func<TimeZoneInfo> _timeZoneProvider;
    private IReadOnlyList<ServiceId> _serviceOrder = AppSettings.AllServices;
    private IReadOnlyList<ServiceId> _visibleServices = AppSettings.DefaultVisibleServices;
    private string? _antigravityPlanOverride;
    private bool _isRefreshing;
    private bool _isTopmost = true;
    private bool _isHorizontal;
    private QuotaDetailViewModel? _activeDetail;
    private (ServiceId Service, string? GroupId)? _activeDiscKey;

    public ObservableCollection<RingDiscItem> Discs { get; } = [];
    public event Action? DiscsRebuilt;
    public ObservableCollection<ServiceOrderItem> OrderItems { get; } = [];
    public TrayRingSummary TraySummary { get; private set; } = new(null, null, null, TrayRingSeverity.NoData, "CreditShow");
    public event Action<TrayRingSummary>? TraySummaryChanged;

    public IReadOnlyList<ServiceId> ServiceOrder => _serviceOrder;
    public IReadOnlyList<ServiceId> VisibleServices => _visibleServices;
    public string? AntigravityPlanOverride => _antigravityPlanOverride;

    public bool IsRefreshing
    {
        get => _isRefreshing;
        set
        {
            if (_isRefreshing != value)
            {
                _isRefreshing = value;
                OnPropertyChanged();
            }
        }
    }

    public bool IsTopmost
    {
        get => _isTopmost;
        set
        {
            if (_isTopmost != value)
            {
                _isTopmost = value;
                OnPropertyChanged();
            }
        }
    }

    public bool IsHorizontal
    {
        get => _isHorizontal;
        set
        {
            if (_isHorizontal != value)
            {
                _isHorizontal = value;
                OnPropertyChanged();
                OnPropertyChanged(nameof(DockOrientation));
            }
        }
    }

    public WpfOrientation DockOrientation => _isHorizontal ? WpfOrientation.Horizontal : WpfOrientation.Vertical;

    public QuotaDetailViewModel? ActiveDetail
    {
        get => _activeDetail;
        private set
        {
            if (!ReferenceEquals(_activeDetail, value))
            {
                _activeDetail = value;
                OnPropertyChanged();
            }
        }
    }

    public void SelectDetail(RingDiscViewModel? disc)
    {
        _activeDiscKey = disc?.Key;
        ActiveDetail = disc?.Detail;
    }

    public MainViewModel(
        IReadOnlyList<ServiceId>? visibleServices = null,
        Func<DateTimeOffset>? clock = null,
        Func<TimeZoneInfo>? timeZoneProvider = null,
        string? antigravityPlanOverride = null,
        IReadOnlyList<ServiceId>? serviceOrder = null)
    {
        if (serviceOrder is not null)
        {
            _serviceOrder = AppSettings.NormalizeServiceOrder(serviceOrder);
        }
        else if (visibleServices is { Count: > 0 })
        {
            _serviceOrder = AppSettings.NormalizeServiceOrder(visibleServices);
        }

        if (visibleServices is { Count: > 0 })
        {
            var normalized = serviceOrder is not null
                ? _serviceOrder.Where(visibleServices.Contains).ToArray()
                : NormalizeOrderedVisibleServices(visibleServices, _serviceOrder);
            _visibleServices = normalized.Length > 0 ? normalized : [_serviceOrder[0]];
        }
        else
        {
            _visibleServices = _serviceOrder.Where(AppSettings.DefaultVisibleServices.Contains).ToArray();
        }

        _clock = clock ?? (() => DateTimeOffset.UtcNow);
        _timeZoneProvider = timeZoneProvider ?? (() => TimeZoneInfo.Local);
        _antigravityPlanOverride = AppSettings.NormalizeAntigravityPlanLabel(antigravityPlanOverride);
        SyncOrderItems();
    }

    public void SetAntigravityPlanOverride(string? planLabel)
    {
        var normalized = AppSettings.NormalizeAntigravityPlanLabel(planLabel);
        if (!string.Equals(_antigravityPlanOverride, normalized, StringComparison.Ordinal))
        {
            _antigravityPlanOverride = normalized;
            RebuildDiscs();
        }
    }

    public void SetDisplayFilter(IReadOnlyList<ServiceId> services)
    {
        _visibleServices = NormalizeOrderedVisibleServices(services, _serviceOrder);
        SyncOrderItems();
        RebuildDiscs();
    }

    public void SetServiceOrder(IReadOnlyList<ServiceId> serviceOrder, IReadOnlyList<ServiceId>? visibleServices = null)
    {
        _serviceOrder = AppSettings.NormalizeServiceOrder(serviceOrder);
        var source = visibleServices ?? _visibleServices;
        var ordered = _serviceOrder.Where(source.Contains).ToArray();
        _visibleServices = ordered.Length > 0 ? ordered : [_serviceOrder[0]];
        SyncOrderItems();
        RebuildDiscs();
    }

    private static ServiceId[] NormalizeOrderedVisibleServices(IReadOnlyList<ServiceId> services, IReadOnlyList<ServiceId> fallbackOrder)
    {
        var result = new List<ServiceId>(AppSettings.AllServices.Length);
        foreach (var service in services)
        {
            if (AppSettings.AllServices.Contains(service) && !result.Contains(service))
            {
                result.Add(service);
            }
        }

        return result.Count > 0 ? [.. result] : [fallbackOrder[0]];
    }

    private void SyncOrderItems()
    {
        for (var index = 0; index < _serviceOrder.Count; index++)
        {
            var service = _serviceOrder[index];
            var existing = OrderItems.FirstOrDefault(item => item.Service == service);
            if (existing is null)
            {
                existing = new ServiceOrderItem(service, QuotaMath.GetDefaultDisplayName(service));
                OrderItems.Insert(index, existing);
            }
            else
            {
                var oldIndex = OrderItems.IndexOf(existing);
                if (oldIndex != index)
                {
                    OrderItems.Move(oldIndex, index);
                }
            }

            existing.IsVisible = _visibleServices.Contains(service);
        }
    }

    public void UpdateSnapshot(ProviderSnapshot snapshot)
    {
        _latest[snapshot.Service] = snapshot;
        RebuildDiscs();
    }

    public void UpdateSnapshots(IEnumerable<ProviderSnapshot> snapshots)
    {
        foreach (var snapshot in snapshots)
        {
            _latest[snapshot.Service] = snapshot;
        }

        RebuildDiscs();
    }

    public void RebuildDiscs()
    {
        var now = _clock().ToUniversalTime();
        var tz = _timeZoneProvider();

        var nextDiscs = new List<RingDiscViewModel>();
        ServiceId? previousService = null;

        foreach (var service in _visibleServices)
        {
            if (!_latest.TryGetValue(service, out var snapshot))
            {
                continue;
            }

            var groups = SelectDisplayedGroups(snapshot);
            if (groups.Count == 0)
            {
                nextDiscs.Add(BuildDisc(snapshot, null, previousService, groupCount: 1, now, tz));
                previousService = service;
                continue;
            }

            foreach (var group in groups)
            {
                nextDiscs.Add(BuildDisc(snapshot, group, previousService, groupCount: groups.Count, now, tz));
                previousService = service;
            }
        }

        for (var index = Discs.Count - 1; index >= 0; index--)
        {
            if (!nextDiscs.Any(next => next.Key == Discs[index].Data.Key))
            {
                Discs.RemoveAt(index);
            }
        }

        foreach (var next in nextDiscs)
        {
            var existing = Discs.FirstOrDefault(disc => disc.Data.Key == next.Key);
            existing?.Update(next);
        }

        for (var index = 0; index < nextDiscs.Count; index++)
        {
            var next = nextDiscs[index];
            var existing = Discs.FirstOrDefault(disc => disc.Data.Key == next.Key);
            if (existing is null)
            {
                Discs.Insert(index, new RingDiscItem(next));
                continue;
            }

            var oldIndex = Discs.IndexOf(existing);
            if (oldIndex != index)
            {
                Discs.Move(oldIndex, index);
            }
        }

        // Measure only after inserts, moves and the remaining items' margins have all settled.
        DiscsRebuilt?.Invoke();
        if (_activeDiscKey is { } activeKey)
        {
            SelectDetail(Discs.FirstOrDefault(disc => disc.Data.Key == activeKey)?.Data);
        }

        var nextTray = ComputeTraySummary(now);
        if (nextTray != TraySummary)
        {
            TraySummary = nextTray;
            TraySummaryChanged?.Invoke(nextTray);
        }
    }

    private static List<QuotaGroupSnapshot> SelectDisplayedGroups(ProviderSnapshot snapshot) =>
        snapshot.Groups.Where(group => group.Windows.Count > 0
            && (snapshot.Service != ServiceId.Antigravity
                || (!IsClaudeGptGroup(group.Id) && !IsClaudeGptGroup(group.Name)))).ToList();

    private static bool IsClaudeGptGroup(string? label) => label is not null
        && (label.Contains("claude", StringComparison.OrdinalIgnoreCase)
            || label.Contains("gpt", StringComparison.OrdinalIgnoreCase));

    private RingDiscViewModel BuildDisc(
        ProviderSnapshot snapshot,
        QuotaGroupSnapshot? group,
        ServiceId? previousService,
        int groupCount,
        DateTimeOffset nowUtc,
        TimeZoneInfo tz)
    {
        var w5 = group?.Windows.FirstOrDefault(w => w.WindowKind == QuotaWindowKind.FiveHour);
        var w7 = group?.Windows.FirstOrDefault(w => w.WindowKind == QuotaWindowKind.SevenDay);
        var customs = group?.Windows.Where(w => w.WindowKind == QuotaWindowKind.Custom).ToList() ?? [];
        var hasStandardOrEmpty = w5 is not null || w7 is not null || customs.Count == 0;

        var outer = hasStandardOrEmpty
            ? BuildRingLayer(w5, isOuterFiveHour: true, snapshot, nowUtc)
            : BuildRingLayer(customs[0], isOuterFiveHour: true, snapshot, nowUtc);
        var inner = hasStandardOrEmpty
            ? BuildRingLayer(w7, isOuterFiveHour: false, snapshot, nowUtc)
            : HiddenRing;

        var isSameServiceAsPrev = previousService == snapshot.Service;
        var hasGroupDivider = previousService.HasValue && !isSameServiceAsPrev && groupCount > 1;

        var subject = ResolveSubjectName(snapshot, group, groupCount);
        var glyph = ResolveGlyph(snapshot.Service, group?.Name);
        var badge = ResolveStatusBadge(snapshot, nowUtc, tz);

        var allExhausted = snapshot.HasQuotaData
            && outer.Mode == RingVisualMode.Exhausted
            && inner.Mode is RingVisualMode.Exhausted or RingVisualMode.Hidden or RingVisualMode.Missing;
        var glyphBrush = !snapshot.HasQuotaData || snapshot.IsStale
            ? MonoPalette.GlyphMuted
            : (allExhausted ? MonoPalette.GlyphDim : MonoPalette.GlyphActive);

        var tooltip = BuildTooltip(subject, badge, w5, w7, customs, snapshot, nowUtc);
        var detail = BuildDiscDetail(subject, badge, snapshot, _antigravityPlanOverride, w5, w7, customs, nowUtc);

        var itemGap = !previousService.HasValue
            ? 0.0
            : (hasGroupDivider ? 6.0 : (isSameServiceAsPrev ? 6.0 : 8.0));

        return new RingDiscViewModel
        {
            Key = (snapshot.Service, snapshot.Service == ServiceId.Antigravity && group is not null
                ? AntigravityProvider.GetPoolKey(group) : group?.Id),
            Glyph = glyph,
            GlyphBrush = glyphBrush,
            OuterRing = outer,
            InnerRing = inner,
            SeparatorVisibility = hasGroupDivider ? Visibility.Visible : Visibility.Collapsed,
            VerticalItemMargin = new Thickness(0, itemGap, 0, 0),
            HorizontalItemMargin = new Thickness(itemGap, 0, 0, 0),
            TooltipText = tooltip,
            AutomationName = tooltip,
            Detail = detail
        };
    }

    private static string ResolveSubjectName(ProviderSnapshot snapshot, QuotaGroupSnapshot? group, int groupCount)
    {
        if (string.IsNullOrWhiteSpace(group?.Name))
        {
            return snapshot.DisplayName;
        }

        if (snapshot.Service == ServiceId.Antigravity && (groupCount <= 1 || IsGeminiModelsGroup(group.Name)))
        {
            return snapshot.DisplayName;
        }

        return $"{snapshot.DisplayName} · {group.Name}";
    }

    private static bool IsGeminiModelsGroup(string label) =>
        label.Trim().Equals("gemini models", StringComparison.OrdinalIgnoreCase);

    internal static string? FormatPlanBadge(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        var trimmed = raw.Trim();
        if (trimmed.Equals("unknown", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        var hasUpper = trimmed.Any(char.IsUpper);
        var hasLower = trimmed.Any(char.IsLower);
        if (hasUpper && hasLower && !trimmed.Contains('_'))
        {
            return trimmed;
        }

        var parts = trimmed.Split(['_', '-', ' '], StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 0)
        {
            return null;
        }

        for (var i = 0; i < parts.Length; i++)
        {
            var part = parts[i];
            if (part.Any(char.IsUpper) && part.Any(char.IsLower))
            {
                continue;
            }

            parts[i] = part.ToLowerInvariant() switch
            {
                "ai" => "AI",
                "gpt" => "GPT",
                var word when word.Length == 1 => word.ToUpperInvariant(),
                var word => char.ToUpperInvariant(word[0]) + word[1..]
            };
        }

        return string.Join(' ', parts);
    }

    private static BrandGlyph ResolveGlyph(ServiceId service, string? groupName)
    {
        if (!string.IsNullOrWhiteSpace(groupName))
        {
            var lower = groupName.ToLowerInvariant();
            if (lower.Contains("gemini"))
            {
                return BrandGlyph.Gemini;
            }

            if (lower.Contains("claude"))
            {
                return BrandGlyph.Anthropic;
            }

            if (lower.Contains("gpt") || lower.Contains("codex") || lower.Contains("openai"))
            {
                return BrandGlyph.OpenAi;
            }
        }

        return service switch
        {
            ServiceId.Codex => BrandGlyph.OpenAi,
            ServiceId.Antigravity => BrandGlyph.Gemini,
            ServiceId.Claude => BrandGlyph.Anthropic,
            _ => BrandGlyph.None
        };
    }

    private static string BuildTooltip(
        string subject,
        string? badge,
        QuotaWindowSnapshot? w5,
        QuotaWindowSnapshot? w7,
        List<QuotaWindowSnapshot> customs,
        ProviderSnapshot snapshot,
        DateTimeOffset nowUtc)
    {
        if (!snapshot.HasQuotaData)
        {
            return string.IsNullOrWhiteSpace(badge) ? subject : $"{subject} · {badge}";
        }

        var parts = new List<string> { subject };
        if (w5 is not null)
        {
            parts.Add($"5 小时限额 {QuotaMath.FormatCell(w5, snapshot.CapturedAtUtc, nowUtc).Text}");
        }

        if (w7 is not null)
        {
            parts.Add($"周限额 {QuotaMath.FormatCell(w7, snapshot.CapturedAtUtc, nowUtc).Text}");
        }

        foreach (var custom in customs)
        {
            parts.Add($"{QuotaMath.GetWindowTitle(custom)} {QuotaMath.FormatCell(custom, snapshot.CapturedAtUtc, nowUtc).Text}");
        }

        if (!string.IsNullOrWhiteSpace(badge))
        {
            parts.Add(badge);
        }

        return string.Join(" · ", parts);
    }

    private static QuotaDetailViewModel BuildDiscDetail(
        string title,
        string? badge,
        ProviderSnapshot snapshot,
        string? antigravityPlanOverride,
        QuotaWindowSnapshot? w5,
        QuotaWindowSnapshot? w7,
        List<QuotaWindowSnapshot> customs,
        DateTimeOffset nowUtc)
    {
        var windowRows = new List<DetailWindowViewModel>();
        if (w5 is not null || w7 is not null || customs.Count == 0)
        {
            windowRows.Add(BuildDetailWindow("5 小时限额", w5, isOuterFiveHour: true, snapshot, nowUtc));
            windowRows.Add(BuildDetailWindow("周限额", w7, isOuterFiveHour: false, snapshot, nowUtc));
        }

        foreach (var custom in customs)
        {
            windowRows.Add(BuildDetailWindow(QuotaMath.GetWindowTitle(custom), custom, isOuterFiveHour: true, snapshot, nowUtc));
        }

        var rawPlan = snapshot.PlanLabel ?? (snapshot.Service == ServiceId.Antigravity ? antigravityPlanOverride : null);
        return new QuotaDetailViewModel
        {
            Title = NormalizeSingleLine(title),
            PlanBadge = snapshot.State == ProviderState.NotSignedIn ? null : FormatPlanBadge(rawPlan),
            StatusBadge = badge,
            StatusDetail = !snapshot.HasQuotaData ? snapshot.DetailMessage : null,
            IsClaude = snapshot.Service == ServiceId.Claude,
            CanConnectClaude = snapshot.Service == ServiceId.Claude && snapshot.State == ProviderState.NotConfigured,
            CanInstallAntigravityCli = snapshot.Service == ServiceId.Antigravity
                && snapshot.State == ProviderState.Unavailable
                && string.Equals(snapshot.StatusBadge, "未安装", StringComparison.Ordinal),
            Windows = windowRows
        };
    }

    private static DetailWindowViewModel BuildDetailWindow(
        string label,
        QuotaWindowSnapshot? window,
        bool isOuterFiveHour,
        ProviderSnapshot snapshot,
        DateTimeOffset nowUtc)
    {
        var formatted = QuotaMath.FormatCell(window, snapshot.CapturedAtUtc, nowUtc);
        string? resetText = null;
        if (window?.ResetsAtUtc is { } reset && !formatted.IsPendingReset)
        {
            var countdown = QuotaMath.FormatCountdown(reset, nowUtc);
            resetText = countdown == "已过重置时间" ? countdown : $"{countdown}后重置";
        }
        var valueText = window is { ValueKind: QuotaValueKind.Count, TotalCount: > 0 and var total } && !formatted.IsPendingReset
            ? $"{formatted.Text} / {total}"
            : formatted.Text;

        var isCountWithoutPositiveTotal = window is { ValueKind: QuotaValueKind.Count } && window.TotalCount is not > 0;
        var bar = isCountWithoutPositiveTotal && !formatted.IsMissing
            ? HiddenRing
            : BuildLayerState(formatted, isOuterFiveHour, snapshot, forDetailBar: true);
        var valueBrush = formatted.IsMissing
            ? MonoPalette.TextMuted
            : (formatted.IsPendingReset || snapshot.IsStale || formatted.IsExhausted
                ? MonoPalette.TextSecondary
                : MonoPalette.TextPrimary);

        return new DetailWindowViewModel(NormalizeSingleLine(label), valueText, resetText, bar, valueBrush);
    }

    private static string NormalizeSingleLine(string text)
    {
        if (text.IndexOfAny(['\r', '\n', '\v', '\f', '\u0085', '\u2028', '\u2029']) < 0)
        {
            return text;
        }

        var normalized = text.Replace("\r\n", " ", StringComparison.Ordinal);
        return string.Create(normalized.Length, normalized, static (span, src) =>
        {
            for (var i = 0; i < src.Length; i++)
            {
                var ch = src[i];
                span[i] = ch is '\r' or '\n' or '\v' or '\f' or '\u0085' or '\u2028' or '\u2029' ? ' ' : ch;
            }
        });
    }

    private TrayRingSummary ComputeTraySummary(DateTimeOffset nowUtc)
    {
        double? minFraction = null;
        double? minFiveHour = null;
        double? minSevenDay = null;
        foreach (var service in _visibleServices)
        {
            if (!_latest.TryGetValue(service, out var snapshot) || !snapshot.HasQuotaData)
            {
                continue;
            }

            foreach (var group in SelectDisplayedGroups(snapshot))
            {
                foreach (var window in group.Windows)
                {
                    var cell = QuotaMath.FormatCell(window, snapshot.CapturedAtUtc, nowUtc);
                    if (cell.ProgressFraction is { } ratio && !cell.IsPendingReset)
                    {
                        var clamped = Math.Clamp(ratio, 0.0, 1.0);
                        minFraction = minFraction.HasValue ? Math.Min(minFraction.Value, clamped) : clamped;
                        if (window.WindowKind == QuotaWindowKind.FiveHour)
                        {
                            minFiveHour = minFiveHour.HasValue ? Math.Min(minFiveHour.Value, clamped) : clamped;
                        }
                        else if (window.WindowKind == QuotaWindowKind.SevenDay)
                        {
                            minSevenDay = minSevenDay.HasValue ? Math.Min(minSevenDay.Value, clamped) : clamped;
                        }
                    }
                }
            }
        }

        if (!minFraction.HasValue)
        {
            return new TrayRingSummary(null, null, null, TrayRingSeverity.NoData, "CreditShow");
        }

        var value = minFraction.Value;
        var pctLabel = value == 0.0 ? "0%" : (value < 0.01 ? "<1%" : $"{Math.Round(value * 100.0, 0, MidpointRounding.AwayFromZero):0}%");
        return new TrayRingSummary(value, minFiveHour, minSevenDay, TrayRingSeverity.Value, $"CreditShow · 最低剩余 {pctLabel}");
    }

    private static RingLayerState BuildRingLayer(
        QuotaWindowSnapshot? window,
        bool isOuterFiveHour,
        ProviderSnapshot snapshot,
        DateTimeOffset nowUtc)
    {
        var formatted = QuotaMath.FormatCell(window, snapshot.CapturedAtUtc, nowUtc);
        return BuildLayerState(formatted, isOuterFiveHour, snapshot, forDetailBar: false);
    }

    private static RingLayerState BuildLayerState(
        FormattedQuotaCell formatted,
        bool isOuterFiveHour,
        ProviderSnapshot snapshot,
        bool forDetailBar)
    {
        if (formatted.IsMissing)
        {
            return isOuterFiveHour ? MissingOuterRing : MissingInnerRing;
        }

        if (formatted.IsPendingReset)
        {
            return new RingLayerState(RingVisualMode.PendingReset, 0, MonoPalette.PendingRing, MonoPalette.PendingRing);
        }

        var track = isOuterFiveHour ? MonoPalette.TrackOuter : MonoPalette.TrackInner;
        if (formatted.IsExhausted)
        {
            var exhaustedBrush = MonoPalette.ResolveExhaustedBrush(isOuterFiveHour, snapshot.IsStale, forDetailBar);
            return new RingLayerState(RingVisualMode.Exhausted, 0, exhaustedBrush, exhaustedBrush);
        }

        if (!formatted.ProgressFraction.HasValue)
        {
            return forDetailBar
                ? HiddenRing
                : (isOuterFiveHour ? MissingOuterRing : MissingInnerRing);
        }

        var band = QuotaMath.ClassifyColorBand(formatted.ProgressFraction.Value);
        var arc = MonoPalette.ResolveArcBrush(band, isOuterFiveHour, snapshot.IsStale);

        return new RingLayerState(RingVisualMode.Value, formatted.ProgressFraction.Value, arc, track);
    }

    private static string? ResolveStatusBadge(ProviderSnapshot snapshot, DateTimeOffset nowUtc, TimeZoneInfo tz)
    {
        if (snapshot.CapturedAtUtc.HasValue && (snapshot.IsStale || snapshot.IsPassiveEventSource))
        {
            return QuotaMath.FormatCapturedBadge(snapshot.CapturedAtUtc.Value, nowUtc, tz);
        }

        return snapshot.StatusBadge;
    }

    public event PropertyChangedEventHandler? PropertyChanged;
    private void OnPropertyChanged([CallerMemberName] string? name = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

internal static class MonoPalette
{
    public static readonly MediaBrush TextPrimary = Freeze(0xFF, 0xEC, 0xEF, 0xF4);
    public static readonly MediaBrush TextSecondary = Freeze(0xFF, 0xA0, 0xA6, 0xB1);
    public static readonly MediaBrush TextMuted = Freeze(0xFF, 0x72, 0x78, 0x83);

    public static readonly MediaBrush GlyphActive = Freeze(0xE8, 0xE2, 0xE6, 0xEC);
    public static readonly MediaBrush GlyphMuted = Freeze(0xA4, 0x9B, 0xA2, 0xAE);
    public static readonly MediaBrush GlyphDim = Freeze(0x52, 0x9B, 0xA2, 0xAE);

    // Luminous crisp monochrome grays (50%-100%) + restrained warm amber (25%-49%) + coral red (<25%)
    public static readonly MediaBrush ArcOuter = Freeze(0xF5, 0xE6, 0xEA, 0xF0);
    public static readonly MediaBrush ArcInner = Freeze(0xE2, 0x86, 0x8E, 0x9B);
    public static readonly MediaBrush ArcOuterStale = Freeze(0xA4, 0x9C, 0xA4, 0xB0);
    public static readonly MediaBrush ArcInnerStale = Freeze(0x88, 0x67, 0x6E, 0x7A);

    public static readonly MediaBrush ArcOuterWarn = Freeze(0xF5, 0xEA, 0xB9, 0x5E);
    public static readonly MediaBrush ArcInnerWarn = Freeze(0xE2, 0xAD, 0x87, 0x48);
    public static readonly MediaBrush ArcOuterWarnStale = Freeze(0x9E, 0xB4, 0x94, 0x5B);
    public static readonly MediaBrush ArcInnerWarnStale = Freeze(0x82, 0x84, 0x6E, 0x4A);

    public static readonly MediaBrush ArcOuterLow = Freeze(0xF5, 0xEE, 0x6B, 0x6B);
    public static readonly MediaBrush ArcInnerLow = Freeze(0xE2, 0xC4, 0x5C, 0x5E);
    public static readonly MediaBrush ArcOuterLowStale = Freeze(0xA3, 0xC4, 0x6E, 0x6F);
    public static readonly MediaBrush ArcInnerLowStale = Freeze(0x8A, 0x9B, 0x56, 0x58);

    public static readonly MediaBrush TrackOuter = Freeze(0x26, 0xFF, 0xFF, 0xFF);
    public static readonly MediaBrush TrackInner = Freeze(0x1B, 0xFF, 0xFF, 0xFF);
    public static readonly MediaBrush ExhaustedOuter = Freeze(0x59, 0xE8, 0x5E, 0x5E);
    public static readonly MediaBrush ExhaustedInner = Freeze(0x47, 0xD8, 0x56, 0x56);
    public static readonly MediaBrush ExhaustedStale = Freeze(0x3D, 0xB8, 0x5A, 0x5A);
    public static readonly MediaBrush ExhaustedDetail = Freeze(0x47, 0xE8, 0x5E, 0x5E);
    public static readonly MediaBrush ExhaustedDetailStale = Freeze(0x34, 0xB8, 0x5A, 0x5A);
    public static readonly MediaBrush MissingOuter = Freeze(0x2A, 0xFF, 0xFF, 0xFF);
    public static readonly MediaBrush MissingInner = Freeze(0x1C, 0xFF, 0xFF, 0xFF);
    public static readonly MediaBrush PendingRing = Freeze(0x78, 0xAC, 0xB4, 0xC0);

    public static MediaBrush ResolveArcBrush(QuotaColorBand band, bool isOuterFiveHour, bool isStale) => (band, isStale, isOuterFiveHour) switch
    {
        (QuotaColorBand.Warning, false, true) => ArcOuterWarn,
        (QuotaColorBand.Warning, false, false) => ArcInnerWarn,
        (QuotaColorBand.Warning, true, true) => ArcOuterWarnStale,
        (QuotaColorBand.Warning, true, false) => ArcInnerWarnStale,
        (QuotaColorBand.Low, false, true) => ArcOuterLow,
        (QuotaColorBand.Low, false, false) => ArcInnerLow,
        (QuotaColorBand.Low, true, true) => ArcOuterLowStale,
        (QuotaColorBand.Low, true, false) => ArcInnerLowStale,
        (_, true, true) => ArcOuterStale,
        (_, true, false) => ArcInnerStale,
        (_, false, true) => ArcOuter,
        (_, false, false) => ArcInner
    };

    public static MediaBrush ResolveExhaustedBrush(bool isOuterFiveHour, bool isStale, bool forDetailBar)
    {
        if (forDetailBar)
        {
            return isStale ? ExhaustedDetailStale : ExhaustedDetail;
        }

        if (isStale)
        {
            return ExhaustedStale;
        }

        return isOuterFiveHour ? ExhaustedOuter : ExhaustedInner;
    }

    private static SolidColorBrush Freeze(byte a, byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(MediaColor.FromArgb(a, r, g, b));
        brush.Freeze();
        return brush;
    }
}

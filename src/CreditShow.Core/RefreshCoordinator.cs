using CreditShow.Core.Providers;

namespace CreditShow.Core;

public sealed record SnapshotCacheEnvelope
{
    public int Version { get; init; } = 1;
    public List<ProviderSnapshot> Snapshots { get; init; } = [];
}

public sealed class RefreshCoordinator
{
    private readonly IReadOnlyDictionary<ServiceId, IQuotaProvider> _providers;
    private readonly string _cachePath;
    private readonly Func<DateTimeOffset> _clock;
    private readonly Func<string> _logonSessionProvider;
    private readonly Func<TimeZoneInfo> _timeZoneProvider;
    private readonly object _stateLock = new();
    private readonly Dictionary<ServiceId, ProviderSnapshot> _snapshots = new();
    private readonly Dictionary<ServiceId, Task<ProviderSnapshot>> _inFlight = new();
    private readonly Dictionary<ServiceId, long> _inFlightGenerations = new();
    private long _nextGeneration;

    public event Action<ProviderSnapshot>? SnapshotUpdated;

    public RefreshCoordinator(
        IEnumerable<IQuotaProvider> providers,
        string cachePath,
        Func<DateTimeOffset>? clock = null,
        Func<string>? logonSessionProvider = null,
        Func<TimeZoneInfo>? timeZoneProvider = null,
        bool loadCache = true)
    {
        _providers = providers.ToDictionary(static p => p.Service);
        _cachePath = cachePath;
        _clock = clock ?? (() => DateTimeOffset.UtcNow);
        _logonSessionProvider = logonSessionProvider ?? AccountFingerprint.GetCurrentLogonSessionId;
        _timeZoneProvider = timeZoneProvider ?? (() => TimeZoneInfo.Local);

        var now = _clock().ToUniversalTime();
        foreach (var provider in _providers.Values)
        {
            _snapshots[provider.Service] = new ProviderSnapshot
            {
                Service = provider.Service,
                DisplayName = provider.DisplayName,
                SourceLabel = provider.SourceLabel,
                State = ProviderState.Loading,
                IsPassiveEventSource = provider.IsPassiveEventSource,
                StatusBadge = "刷新中",
                LastAttemptAtUtc = now
            };
        }

        if (loadCache)
        {
            LoadPersistedCache();
        }
    }

    public IReadOnlyDictionary<ServiceId, ProviderSnapshot> GetSnapshots()
    {
        lock (_stateLock)
        {
            return new Dictionary<ServiceId, ProviderSnapshot>(_snapshots);
        }
    }

    public ProviderSnapshot? GetSnapshot(ServiceId service)
    {
        lock (_stateLock)
        {
            return _snapshots.TryGetValue(service, out var snap) ? snap : null;
        }
    }

    public bool IsRefreshing(ServiceId service)
    {
        lock (_stateLock)
        {
            return _inFlight.TryGetValue(service, out var task) && !task.IsCompleted;
        }
    }

    public Task<ProviderSnapshot[]> RefreshAllAsync(CancellationToken cancellationToken = default) =>
        RefreshServicesAsync(_providers.Keys, cancellationToken);

    public Task<ProviderSnapshot[]> RefreshServicesAsync(IEnumerable<ServiceId> services, CancellationToken cancellationToken = default)
    {
        var tasks = services.Where(_providers.ContainsKey).Distinct().Select(id => RefreshAsync(id, cancellationToken)).ToArray();
        return Task.WhenAll(tasks);
    }

    public Task<ProviderSnapshot> RefreshAsync(ServiceId service, CancellationToken cancellationToken = default)
    {
        if (!_providers.TryGetValue(service, out var provider))
        {
            throw new ArgumentOutOfRangeException(nameof(service), service, "未注册的服务采集器。");
        }

        // Coalesce concurrent requests for the same provider without leaking completed synchronous tasks.
        lock (_stateLock)
        {
            if (_inFlight.TryGetValue(service, out var existing) && !existing.IsCompleted)
            {
                return existing;
            }

            var generation = ++_nextGeneration;
            var task = Task.Run(() => ExecuteRefreshCoreAsync(provider, generation, cancellationToken), CancellationToken.None);
            _inFlight[service] = task;
            _inFlightGenerations[service] = generation;
            return task;
        }
    }

    private async Task<ProviderSnapshot> ExecuteRefreshCoreAsync(IQuotaProvider provider, long generation, CancellationToken cancellationToken)
    {
        try
        {
            var now = _clock().ToUniversalTime();
            ProviderSnapshot? previous;
            lock (_stateLock)
            {
                _snapshots.TryGetValue(provider.Service, out previous);
            }

            if (!provider.IsPassiveEventSource && previous?.RetryAfterUtc is { } retryUntil && retryUntil > now)
            {
                var tz = _timeZoneProvider();
                var waitText = $"已触发限流，将于 {QuotaMath.FormatLocalTimestamp(retryUntil, now, timeZone: tz)} 后重试。";
                var detail = string.IsNullOrWhiteSpace(previous.DetailMessage)
                    ? waitText
                    : (previous.DetailMessage.Contains("后重试", StringComparison.Ordinal)
                        ? previous.DetailMessage
                        : $"{previous.DetailMessage}（{waitText}）");
                var throttled = previous with
                {
                    State = ProviderState.RateLimited,
                    IsStale = previous.HasQuotaData,
                    StatusBadge = previous.HasQuotaData && previous.CapturedAtUtc.HasValue
                        ? QuotaMath.FormatCapturedBadge(previous.CapturedAtUtc.Value, now, tz)
                        : "已限流",
                    DetailMessage = detail,
                    LastAttemptAtUtc = now
                };
                CommitSnapshot(throttled);
                return throttled;
            }

            ProviderSnapshot incoming;
            try
            {
                incoming = await provider.FetchAsync(now, cancellationToken).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception ex)
            {
                incoming = new ProviderSnapshot
                {
                    Service = provider.Service,
                    DisplayName = provider.DisplayName,
                    SourceLabel = provider.SourceLabel,
                    State = ProviderState.Error,
                    IsPassiveEventSource = provider.IsPassiveEventSource,
                    StatusBadge = "查询失败",
                    DetailMessage = ProviderDiagnostics.SanitizeSummary(ex.Message),
                    LogonSessionId = _logonSessionProvider(),
                    LastAttemptAtUtc = now,
                    Groups = []
                };
            }

            ProviderSnapshot merged;
            lock (_stateLock)
            {
                _snapshots.TryGetValue(provider.Service, out previous);
                merged = MergeSnapshot(previous, incoming, _clock().ToUniversalTime(), _timeZoneProvider());
                _snapshots[provider.Service] = merged;
                PersistCacheUnsafe();
            }

            SnapshotUpdated?.Invoke(merged);
            return merged;
        }
        finally
        {
            lock (_stateLock)
            {
                if (_inFlightGenerations.TryGetValue(provider.Service, out var currentGen) && currentGen == generation)
                {
                    _inFlight.Remove(provider.Service);
                }
            }
        }
    }

    public static ProviderSnapshot MergeSnapshot(
        ProviderSnapshot? previous,
        ProviderSnapshot incoming,
        DateTimeOffset nowUtc,
        TimeZoneInfo? timeZone = null)
    {
        var tz = timeZone ?? TimeZoneInfo.Local;

        if (incoming.IsPassiveEventSource)
        {
            // Passive sources (Claude statusLine) own their exact capture timestamps and clearing semantics.
            return incoming;
        }

        if (incoming.State == ProviderState.NotSignedIn)
        {
            // Clear stale cached values immediately on sign-out.
            return incoming with { Groups = [], CapturedAtUtc = null, IsStale = false };
        }

        var accountChanged = previous is not null
            && previous.HasQuotaData
            && HasConfirmedAccountChanged(previous, incoming);

        if (incoming.State == ProviderState.Ok)
        {
            // Replace groups wholly so windows removed by the provider do not linger.
            return incoming with { IsStale = false, RetryAfterUtc = null };
        }

        var unverifiedSessionChanged = previous is not null
            && previous.HasQuotaData
            && !(incoming.IsAccountConfirmed && !string.IsNullOrWhiteSpace(incoming.AccountKey))
            && !string.IsNullOrWhiteSpace(previous.LogonSessionId)
            && !string.IsNullOrWhiteSpace(incoming.LogonSessionId)
            && !string.Equals(previous.LogonSessionId, incoming.LogonSessionId, StringComparison.Ordinal);

        var isTransientFailure = incoming.State is ProviderState.Error or ProviderState.RateLimited or ProviderState.Unavailable;
        if (isTransientFailure && previous is not null && previous.HasQuotaData && !accountChanged && !unverifiedSessionChanged && previous.CapturedAtUtc.HasValue)
        {
            var captured = previous.CapturedAtUtc.Value;
            return previous with
            {
                State = incoming.State == ProviderState.RateLimited ? ProviderState.RateLimited : ProviderState.Stale,
                IsStale = true,
                StatusBadge = QuotaMath.FormatCapturedBadge(captured, nowUtc, tz),
                DetailMessage = incoming.DetailMessage,
                LastAttemptAtUtc = nowUtc,
                RetryAfterUtc = incoming.RetryAfterUtc ?? previous.RetryAfterUtc
            };
        }

        return incoming with { Groups = [], CapturedAtUtc = null, IsStale = false };
    }

    public static bool HasConfirmedAccountChanged(ProviderSnapshot previous, ProviderSnapshot incoming)
    {
        var previousConfirmed = previous.IsAccountConfirmed && !string.IsNullOrWhiteSpace(previous.AccountKey);
        var incomingConfirmed = incoming.IsAccountConfirmed && !string.IsNullOrWhiteSpace(incoming.AccountKey);

        if (previousConfirmed && incomingConfirmed)
        {
            return !string.Equals(previous.AccountKey, incoming.AccountKey, StringComparison.Ordinal);
        }

        if (!previousConfirmed && incomingConfirmed)
        {
            return true;
        }

        return false;
    }

    private void CommitSnapshot(ProviderSnapshot snapshot)
    {
        lock (_stateLock)
        {
            _snapshots[snapshot.Service] = snapshot;
            PersistCacheUnsafe();
        }

        SnapshotUpdated?.Invoke(snapshot);
    }

    private void LoadPersistedCache()
    {
        var envelope = AtomicJsonStore.Load<SnapshotCacheEnvelope>(_cachePath);
        if (envelope?.Snapshots is null)
        {
            return;
        }

        var now = _clock().ToUniversalTime();
        var tz = _timeZoneProvider();

        foreach (var cached in envelope.Snapshots)
        {
            if (!_providers.ContainsKey(cached.Service) || !cached.HasQuotaData || !cached.CapturedAtUtc.HasValue)
            {
                continue;
            }

            // Never reuse cached data across login sessions when account identity is unconfirmed.
            if (!cached.IsAccountConfirmed || string.IsNullOrWhiteSpace(cached.AccountKey))
            {
                continue;
            }

            _snapshots[cached.Service] = cached with
            {
                State = ProviderState.Stale,
                IsStale = true,
                StatusBadge = QuotaMath.FormatCapturedBadge(cached.CapturedAtUtc.Value, now, tz)
            };
        }
    }

    private void PersistCacheUnsafe()
    {
        try
        {
            var persistable = _snapshots.Values
                .Where(static s => s.HasQuotaData && s.CapturedAtUtc.HasValue && s.IsAccountConfirmed && !string.IsNullOrWhiteSpace(s.AccountKey))
                .ToList();
            AtomicJsonStore.Save(_cachePath, new SnapshotCacheEnvelope { Version = 1, Snapshots = persistable });
        }
        catch
        {
        }
    }
}

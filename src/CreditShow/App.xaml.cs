using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Threading;
using CreditShow.Core;
using CreditShow.Core.Providers;
using CreditShow.ViewModels;
using WpfApplication = System.Windows.Application;
using WpfMessageBox = System.Windows.MessageBox;

namespace CreditShow;

public partial class App : WpfApplication
{
    private Mutex? _singleInstanceMutex;
    private EventWaitHandle? _activateEvent;
    private CancellationTokenSource? _shutdownCts;
    private RefreshCoordinator? _coordinator;
    private MainViewModel? _viewModel;
    private MainWindow? _mainWindow;
    private TrayController? _tray;
    private DispatcherTimer? _autoRefreshTimer;
    private DispatcherTimer? _uiTickTimer;
    private DispatcherTimer? _claudeWatcherDebounce;
    private DispatcherTimer? _startupUpdateTimer;
    private DispatcherTimer? _periodicUpdateTimer;
    private FileSystemWatcher? _claudeWatcher;
    private CreditShowPaths _paths = new();
    private AppSettings _settings = new();
    private AppUpdater? _updater;
    private string _currentVersion = "1.0.3";
    private ReleaseUpdateInfo? _availableUpdate;
    private string? _notifiedUpdateTag;
    private UpdateWindow? _updateWindow;
    private int _isCheckingUpdates;
    private string? _executablePath;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        var dataDir = Environment.GetEnvironmentVariable("CREDITSHOW_DATA_DIR");
        var claudeSettings = Environment.GetEnvironmentVariable("CREDITSHOW_CLAUDE_SETTINGS");
        var claudeUserState = Environment.GetEnvironmentVariable("CREDITSHOW_CLAUDE_USER_STATE");
        _paths = new CreditShowPaths(
            string.IsNullOrWhiteSpace(dataDir) ? null : dataDir,
            string.IsNullOrWhiteSpace(claudeSettings) ? null : claudeSettings,
            string.IsNullOrWhiteSpace(claudeUserState) ? null : claudeUserState);

        if (TryHandleCliCommand(e.Args, _paths, out var exitCode))
        {
            Shutdown(exitCode);
            return;
        }

        var instanceKey = AccountFingerprint.Compute("creditshow-instance", _paths.DataDirectory) ?? "default";
        _singleInstanceMutex = new Mutex(initiallyOwned: true, $"Local\\CreditShow_{instanceKey}", out var createdNew);
        _activateEvent = new EventWaitHandle(false, EventResetMode.AutoReset, $"Local\\CreditShow_Wake_{instanceKey}");
        if (!createdNew)
        {
            _activateEvent.Set();
            Shutdown(0);
            return;
        }

        _shutdownCts = new CancellationTokenSource();
        Directory.CreateDirectory(_paths.DataDirectory);

        _settings = AtomicJsonStore.Load<AppSettings>(_paths.SettingsPath) ?? new AppSettings();
        _executablePath = StartupRegistration.ResolveExecutablePath();
        _currentVersion = AppUpdater.GetCurrentVersion();
        _updater = new AppUpdater();
        if (string.IsNullOrWhiteSpace(dataDir))
        {
            StartupRegistration.TrySetEnabled(_settings.LaunchAtStartup, _executablePath, out _);
        }

        var serviceOrder = _settings.GetNormalizedServiceOrder();
        var visibleServices = _settings.GetNormalizedVisibleServices();

        var agyPath = Environment.GetEnvironmentVariable("CREDITSHOW_AGY_PATH");
        var providers = new IQuotaProvider[]
        {
            new CodexProvider(),
            new ClaudeProvider(_paths),
            new AntigravityProvider(overrideExecutablePath: string.IsNullOrWhiteSpace(agyPath) ? null : agyPath)
        };

        _coordinator = new RefreshCoordinator(providers, _paths.SnapshotsCachePath);
        _viewModel = new MainViewModel(visibleServices, antigravityPlanOverride: _settings.AntigravityPlanLabel, serviceOrder: serviceOrder);
        _viewModel.UpdateSnapshots(_coordinator.GetSnapshots().Values);

        _coordinator.SnapshotUpdated += snapshot =>
        {
            Dispatcher.BeginInvoke(() => _viewModel.UpdateSnapshot(snapshot));
        };

        _mainWindow = new MainWindow(
            _viewModel,
            _settings,
            SaveSettings,
            TriggerRefreshVisibleAsync,
            SetServiceVisibility,
            SetAntigravityPlan,
            () => Shutdown(0),
            SetClaudeConnectionAsync,
            GetUpdateMenuLabel,
            () => CheckForUpdatesAsync(manual: true),
            SetServiceOrder);
        MainWindow = _mainWindow;

        _tray = new TrayController(
            isSnapToEdge: () => _mainWindow.CurrentSettings.SnapToEdge,
            isLaunchAtStartup: IsLaunchAtStartupEnabled,
            getServiceOrder: () => _viewModel.ServiceOrder,
            getVisibleServices: () => _viewModel.VisibleServices,
            onSetServiceVisibility: SetServiceVisibility,
            getAntigravityPlan: () => _viewModel.AntigravityPlanOverride,
            onSetAntigravityPlan: SetAntigravityPlan,
            onShowWindow: () => _mainWindow.ShowAndBringToFront(),
            onRefresh: () => _ = TriggerRefreshVisibleAsync(),
            onOpenCustomOrder: () =>
            {
                _mainWindow.ShowAndBringToFront();
                Dispatcher.BeginInvoke(DispatcherPriority.Input, _mainWindow.OpenOrderPopup);
            },
            onToggleSnapToEdge: () => _mainWindow.SetSnapToEdge(!_mainWindow.CurrentSettings.SnapToEdge),
            onToggleLaunchAtStartup: ToggleLaunchAtStartup,
            getUpdateMenuLabel: GetUpdateMenuLabel,
            onCheckUpdates: () => _ = CheckForUpdatesAsync(manual: true),
            onExit: () => Shutdown(0));

        _tray.UpdateRing(_viewModel.TraySummary);
        _viewModel.TraySummaryChanged += summary => _tray?.UpdateRing(summary);

        StartActivationListener(_shutdownCts.Token);
        StartClaudeSnapshotWatcher();

        var intervalMinutes = Math.Clamp(_settings.AutoRefreshMinutes, 1, 60);
        _autoRefreshTimer = new DispatcherTimer { Interval = TimeSpan.FromMinutes(intervalMinutes) };
        _autoRefreshTimer.Tick += (_, _) => _ = TriggerRefreshVisibleAsync();
        _autoRefreshTimer.Start();

        _uiTickTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
        _uiTickTimer.Tick += (_, _) => _viewModel.RebuildDiscs();
        _uiTickTimer.Start();

        StartUpdateCheckTimers();

        _mainWindow.Show();
        _ = TriggerRefreshVisibleAsync();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        try
        {
            _shutdownCts?.Cancel();
            _activateEvent?.Set();
            _mainWindow?.PersistPlacement();
            _updateWindow?.Close();
        }
        catch
        {
        }

        _autoRefreshTimer?.Stop();
        _uiTickTimer?.Stop();
        _claudeWatcherDebounce?.Stop();
        _startupUpdateTimer?.Stop();
        _periodicUpdateTimer?.Stop();
        _claudeWatcher?.Dispose();
        _tray?.Dispose();
        _shutdownCts?.Dispose();
        _activateEvent?.Dispose();
        _singleInstanceMutex?.Dispose();
        base.OnExit(e);
    }

    private void SetServiceVisibility(ServiceId service, bool visible)
    {
        if (_viewModel is null || _mainWindow is null)
        {
            return;
        }

        var updated = _mainWindow.CurrentSettings.WithServiceVisibility(service, visible);
        var normalized = updated.GetNormalizedVisibleServices();
        var wasVisible = _viewModel.VisibleServices.Contains(service);
        _viewModel.SetDisplayFilter(normalized);
        _mainWindow.ApplyVisibilitySettings(updated);

        if (visible && !wasVisible && _coordinator is not null && _shutdownCts is not null)
        {
            _ = _coordinator.RefreshAsync(service, _shutdownCts.Token);
        }
    }

    private void SetServiceOrder(IReadOnlyList<ServiceId> order)
    {
        if (_viewModel is null || _mainWindow is null)
        {
            return;
        }

        var updated = _mainWindow.CurrentSettings.WithServiceOrder(order);
        _viewModel.SetServiceOrder(updated.GetNormalizedServiceOrder(), updated.GetNormalizedVisibleServices());
        _mainWindow.ApplyServiceOrderSettings(updated);
    }

    private void SetAntigravityPlan(string? planLabel)
    {
        if (_viewModel is null || _mainWindow is null)
        {
            return;
        }

        var normalized = AppSettings.NormalizeAntigravityPlanLabel(planLabel);
        _viewModel.SetAntigravityPlanOverride(normalized);
        var updated = _mainWindow.CurrentSettings with { AntigravityPlanLabel = normalized };
        _mainWindow.ApplyAntigravityPlan(normalized);
        SaveSettings(updated);
    }

    private async Task SetClaudeConnectionAsync(bool enabled)
    {
        if (_coordinator is null || _shutdownCts is null)
        {
            return;
        }

        BridgeOperationResult result;
        try
        {
            result = enabled
                ? ClaudeStatusLineBridge.Install(_paths, Path.Combine(AppContext.BaseDirectory, ClaudeStatusLineBridge.BridgeExecutableName))
                : ClaudeStatusLineBridge.Uninstall(_paths);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            result = new BridgeOperationResult(false, ex.Message);
        }

        if (!result.Success)
        {
            WpfMessageBox.Show(result.Message, "Claude 状态栏", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }

        if (enabled && _viewModel?.VisibleServices.Contains(ServiceId.Claude) == false)
        {
            SetServiceVisibility(ServiceId.Claude, true);
        }

        await _coordinator.RefreshAsync(ServiceId.Claude, _shutdownCts.Token);
    }

    private async Task TriggerRefreshVisibleAsync()
    {
        if (_coordinator is null || _viewModel is null || _shutdownCts is null)
        {
            return;
        }

        _viewModel.IsRefreshing = true;
        try
        {
            await _coordinator.RefreshServicesAsync(_viewModel.VisibleServices, _shutdownCts.Token);
        }
        catch (OperationCanceledException)
        {
        }
        finally
        {
            _viewModel.IsRefreshing = false;
        }
    }

    private bool IsLaunchAtStartupEnabled() =>
        _settings.LaunchAtStartup && StartupRegistration.IsEnabled(_executablePath);

    private void ToggleLaunchAtStartup()
    {
        var target = !IsLaunchAtStartupEnabled();
        if (!StartupRegistration.TrySetEnabled(target, _executablePath, out var error))
        {
            WpfMessageBox.Show(error ?? "无法更新开机自启设置。", "开机自启", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }

        var updated = (_mainWindow?.CurrentSettings ?? _settings) with { LaunchAtStartup = target };
        _mainWindow?.ApplyLaunchAtStartup(target);
        SaveSettings(updated);
    }

    private void SaveSettings(AppSettings settings)
    {
        _settings = settings;
        try
        {
            AtomicJsonStore.Save(_paths.SettingsPath, settings);
        }
        catch
        {
        }
    }

    private string GetUpdateMenuLabel() =>
        _availableUpdate is { } update
            ? $"更新至 {update.TagName}"
            : $"检查更新 (v{_currentVersion})";

    private void StartUpdateCheckTimers()
    {
        if (!string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("CREDITSHOW_DISABLE_UPDATE_CHECK")))
        {
            return;
        }

        _startupUpdateTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
        _startupUpdateTimer.Tick += (_, _) =>
        {
            _startupUpdateTimer.Stop();
            _ = CheckForUpdatesAsync(manual: false);
        };
        _startupUpdateTimer.Start();

        _periodicUpdateTimer = new DispatcherTimer { Interval = TimeSpan.FromHours(6) };
        _periodicUpdateTimer.Tick += (_, _) => _ = CheckForUpdatesAsync(manual: false);
        _periodicUpdateTimer.Start();
    }

    private async Task CheckForUpdatesAsync(bool manual)
    {
        if (_updater is null || _shutdownCts is null || _shutdownCts.IsCancellationRequested)
        {
            return;
        }

        if (Interlocked.CompareExchange(ref _isCheckingUpdates, 1, 0) != 0)
        {
            if (manual && _availableUpdate is { } cached)
            {
                ShowUpdateWindow(cached, activate: true);
            }

            return;
        }

        try
        {
            var result = await _updater.CheckForUpdatesAsync(_currentVersion, _shutdownCts.Token);
            if (_shutdownCts.IsCancellationRequested)
            {
                return;
            }

            if (result.Status == UpdateCheckStatus.UpdateAvailable && result.Release is { } release)
            {
                _availableUpdate = release;
                if (manual)
                {
                    ShowUpdateWindow(release, activate: true);
                    return;
                }

                if (IsVersionIgnored(release) || string.Equals(_notifiedUpdateTag, release.TagName, StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }

                _notifiedUpdateTag = release.TagName;
                _tray?.ShowBalloon(
                    $"CreditShow 发现新版本 {release.TagName}",
                    "点击查看更新内容并一键升级",
                    () => Dispatcher.BeginInvoke(() => ShowUpdateWindow(release, activate: true)));

                if (_mainWindow?.IsVisible == true)
                {
                    ShowUpdateWindow(release, activate: false);
                }

                return;
            }

            if (result.Status == UpdateCheckStatus.UpToDate)
            {
                _availableUpdate = null;
                if (manual)
                {
                    WpfMessageBox.Show(
                        $"当前已是最新版本 v{_currentVersion}。",
                        "检查更新",
                        MessageBoxButton.OK,
                        MessageBoxImage.Information);
                }

                return;
            }

            if (manual)
            {
                var answer = WpfMessageBox.Show(
                    $"{result.ErrorMessage ?? "检查更新失败。"}\n\n是否打开 GitHub 发布页查看？",
                    "检查更新",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Warning);
                if (answer == MessageBoxResult.Yes)
                {
                    OpenUrlInBrowser(AppUpdater.LatestReleaseWebUrl);
                }
            }
        }
        catch (OperationCanceledException)
        {
        }
        finally
        {
            Interlocked.Exchange(ref _isCheckingUpdates, 0);
        }
    }

    private bool IsVersionIgnored(ReleaseUpdateInfo release)
    {
        var ignored = _settings.IgnoredUpdateVersion?.Trim();
        if (string.IsNullOrWhiteSpace(ignored))
        {
            return false;
        }

        if (AppVersion.TryParse(ignored, out var ignoredVer) && AppVersion.TryParse(release.Version, out var releaseVer))
        {
            return ignoredVer.CompareTo(releaseVer) == 0;
        }

        return string.Equals(ignored, release.Version, StringComparison.OrdinalIgnoreCase)
            || string.Equals(ignored, release.TagName, StringComparison.OrdinalIgnoreCase);
    }

    private void ShowUpdateWindow(ReleaseUpdateInfo release, bool activate)
    {
        if (_updater is null)
        {
            return;
        }

        if (_updateWindow is not null)
        {
            _updateWindow.UpdateRelease(release);
            if (!_updateWindow.IsVisible)
            {
                _updateWindow.Show();
            }

            if (activate)
            {
                _updateWindow.Activate();
            }

            return;
        }

        var window = new UpdateWindow(
            _updater,
            _currentVersion,
            release,
            _paths.UpdatesDirectory,
            _executablePath,
            SkipUpdateVersion,
            () => Shutdown(0))
        {
            ShowActivated = activate
        };
        window.Closed += (_, _) =>
        {
            if (ReferenceEquals(_updateWindow, window))
            {
                _updateWindow = null;
            }
        };
        _updateWindow = window;
        window.Show();
        if (activate)
        {
            window.Activate();
        }
    }

    private void SkipUpdateVersion(string version)
    {
        var updated = (_mainWindow?.CurrentSettings ?? _settings) with { IgnoredUpdateVersion = version };
        _mainWindow?.ApplyIgnoredUpdateVersion(version);
        SaveSettings(updated);
    }

    private static void OpenUrlInBrowser(string url)
    {
        try
        {
            using var _ = Process.Start(new ProcessStartInfo(url)
            {
                UseShellExecute = true
            });
        }
        catch
        {
        }
    }

    private void StartActivationListener(CancellationToken token)
    {
        if (_activateEvent is null)
        {
            return;
        }

        var waitHandle = _activateEvent;
        Task.Run(() =>
        {
            while (!token.IsCancellationRequested)
            {
                waitHandle.WaitOne();
                if (token.IsCancellationRequested)
                {
                    break;
                }

                Dispatcher.BeginInvoke(() => _mainWindow?.ShowAndBringToFront());
            }
        }, CancellationToken.None);
    }

    private void StartClaudeSnapshotWatcher()
    {
        try
        {
            _claudeWatcherDebounce = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(200) };
            _claudeWatcherDebounce.Tick += (_, _) =>
            {
                _claudeWatcherDebounce.Stop();
                if (_coordinator is not null && _shutdownCts is not null && !_shutdownCts.IsCancellationRequested
                    && (_viewModel?.VisibleServices.Contains(ServiceId.Claude) ?? false))
                {
                    _ = _coordinator.RefreshAsync(ServiceId.Claude, _shutdownCts.Token);
                }
            };

            var fileName = Path.GetFileName(_paths.ClaudeBridgeSnapshotPath);
            _claudeWatcher = new FileSystemWatcher(_paths.DataDirectory, fileName)
            {
                NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.CreationTime | NotifyFilters.Size,
                EnableRaisingEvents = true
            };

            void OnChanged(object _, FileSystemEventArgs __) =>
                Dispatcher.BeginInvoke(() =>
                {
                    _claudeWatcherDebounce.Stop();
                    _claudeWatcherDebounce.Start();
                });

            _claudeWatcher.Changed += OnChanged;
            _claudeWatcher.Created += OnChanged;
            _claudeWatcher.Renamed += (_, e) => OnChanged(this, e);
            _claudeWatcher.Deleted += OnChanged;
        }
        catch
        {
        }
    }

    private static bool TryHandleCliCommand(string[] args, CreditShowPaths paths, out int exitCode)
    {
        foreach (var arg in args)
        {
            if (arg.Equals("--install-claude-bridge", StringComparison.OrdinalIgnoreCase))
            {
                var bridgeExe = Path.Combine(AppContext.BaseDirectory, ClaudeStatusLineBridge.BridgeExecutableName);
                var result = ClaudeStatusLineBridge.Install(paths, bridgeExe);
                exitCode = result.Success ? 0 : 1;
                return true;
            }

            if (arg.Equals("--uninstall-claude-bridge", StringComparison.OrdinalIgnoreCase))
            {
                var result = ClaudeStatusLineBridge.Uninstall(paths);
                exitCode = result.Success ? 0 : 1;
                return true;
            }
        }

        exitCode = 0;
        return false;
    }
}

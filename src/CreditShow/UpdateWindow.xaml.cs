using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Input;
using CreditShow.Core;
using WpfKeyEventArgs = System.Windows.Input.KeyEventArgs;

namespace CreditShow;

public partial class UpdateWindow : Window
{
    private readonly AppUpdater _updater;
    private readonly string _currentVersion;
    private readonly string _updatesRootDirectory;
    private readonly string? _executablePath;
    private readonly Action<string> _onSkipVersion;
    private readonly Action _onShutdownForUpdate;
    private ReleaseUpdateInfo _release;
    private CancellationTokenSource? _downloadCts;
    private bool _isUpdating;

    public UpdateWindow(
        AppUpdater updater,
        string currentVersion,
        ReleaseUpdateInfo release,
        string updatesRootDirectory,
        string? executablePath,
        Action<string> onSkipVersion,
        Action onShutdownForUpdate)
    {
        _updater = updater;
        _currentVersion = currentVersion;
        _release = release;
        _updatesRootDirectory = updatesRootDirectory;
        _executablePath = executablePath;
        _onSkipVersion = onSkipVersion;
        _onShutdownForUpdate = onShutdownForUpdate;

        InitializeComponent();
        BindRelease(release);
        Closed += (_, _) => _downloadCts?.Cancel();
    }

    public void UpdateRelease(ReleaseUpdateInfo release)
    {
        if (_isUpdating)
        {
            return;
        }

        _release = release;
        BindRelease(release);
    }

    private void BindRelease(ReleaseUpdateInfo release)
    {
        var targetDir = string.IsNullOrWhiteSpace(_executablePath) ? null : Path.GetDirectoryName(_executablePath);
        var package = AppUpdater.ResolvePackageForDirectory(release, targetDir);
        var sizeSuffix = package.SizeBytes is > 0
            ? $" · {FormatBytes(package.SizeBytes.Value)}"
            : string.Empty;

        TitleText.Text = $"发现新版本 {release.TagName}";
        VersionTransitionText.Text = $"v{_currentVersion} → {release.TagName}{sizeSuffix}";
        ReleaseNotesText.Text = string.IsNullOrWhiteSpace(release.ReleaseNotes)
            ? "暂无更新说明。"
            : release.ReleaseNotes.Trim();

        ErrorText.Visibility = Visibility.Collapsed;
        ErrorText.Text = string.Empty;

        var canAutoUpdate = !string.IsNullOrWhiteSpace(package.DownloadUrl)
            && !string.IsNullOrWhiteSpace(_executablePath);

        if (canAutoUpdate)
        {
            UpdateNowButton.Visibility = Visibility.Visible;
            OpenReleaseButton.Style = (Style)Resources["UpdateSecondaryButtonStyle"];
        }
        else
        {
            UpdateNowButton.Visibility = Visibility.Collapsed;
            OpenReleaseButton.Style = (Style)Resources["UpdatePrimaryButtonStyle"];
        }
    }

    private void Card_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ButtonState == MouseButtonState.Pressed)
        {
            try
            {
                DragMove();
            }
            catch
            {
            }
        }
    }

    private void Window_KeyDown(object sender, WpfKeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            CloseWindowOrCancel();
            e.Handled = true;
        }
    }

    private void CloseButton_Click(object sender, RoutedEventArgs e) => CloseWindowOrCancel();

    private void CloseWindowOrCancel()
    {
        if (_isUpdating)
        {
            _downloadCts?.Cancel();
            return;
        }

        Close();
    }

    private void SkipButton_Click(object sender, RoutedEventArgs e)
    {
        if (_isUpdating)
        {
            return;
        }

        _onSkipVersion(_release.Version);
        Close();
    }

    private void OpenReleaseButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            using var _ = Process.Start(new ProcessStartInfo(_release.ReleasePageUrl)
            {
                UseShellExecute = true
            });
        }
        catch (Exception ex)
        {
            ShowError($"无法打开浏览器：{ex.Message}");
        }
    }

    private async void UpdateNowButton_Click(object sender, RoutedEventArgs e)
    {
        if (_isUpdating || string.IsNullOrWhiteSpace(_executablePath))
        {
            return;
        }

        var targetDir = Path.GetDirectoryName(_executablePath);
        var exeName = Path.GetFileName(_executablePath);
        if (string.IsNullOrWhiteSpace(targetDir) || string.IsNullOrWhiteSpace(exeName))
        {
            ShowError("无法定位当前程序目录，请打开发布页手动下载。");
            return;
        }

        _isUpdating = true;
        _downloadCts?.Dispose();
        _downloadCts = new CancellationTokenSource();

        ErrorText.Visibility = Visibility.Collapsed;
        ProgressPanel.Visibility = Visibility.Visible;
        ProgressStageText.Text = "正在准备更新…";
        ProgressPercentText.Text = string.Empty;
        ProgressFill.Width = 0;

        UpdateNowButton.IsEnabled = false;
        SkipButton.IsEnabled = false;
        UpdateNowButton.Content = "更新中…";

        var progress = new Progress<UpdateDownloadProgress>(p =>
        {
            ProgressStageText.Text = p.Stage;
            var speedSuffix = p.BytesPerSecond is >= 1.0
                ? $" · {FormatBytes((long)Math.Round(p.BytesPerSecond.Value))}/s"
                : string.Empty;
            if (p.Fraction is { } fraction)
            {
                var clamped = Math.Clamp(fraction, 0.0, 1.0);
                var trackWidth = ProgressPanel.ActualWidth > 0 ? ProgressPanel.ActualWidth : 328.0;
                ProgressFill.Width = Math.Round(trackWidth * clamped, 1);
                var pct = (int)Math.Round(clamped * 100.0);
                ProgressPercentText.Text = p.TotalBytes is > 1024
                    ? $"{pct}% · {FormatBytes(p.BytesReceived)} / {FormatBytes(p.TotalBytes.Value)}{speedSuffix}"
                    : $"{pct}%";
            }
            else if (p.BytesReceived > 0)
            {
                ProgressPercentText.Text = $"{FormatBytes(p.BytesReceived)}{speedSuffix}";
            }
        });

        try
        {
            var prepared = await _updater.DownloadAndPrepareUpdateAsync(
                _release,
                _updatesRootDirectory,
                targetDir,
                exeName,
                progress,
                _downloadCts.Token);

            ProgressStageText.Text = "更新已就绪，正在重启…";
            ProgressPercentText.Text = "100%";
            ProgressFill.Width = ProgressPanel.ActualWidth > 0 ? ProgressPanel.ActualWidth : 328.0;

            AppUpdater.LaunchPreparedUpdate(prepared, Environment.ProcessId);
            _onShutdownForUpdate();
        }
        catch (OperationCanceledException)
        {
            ProgressPanel.Visibility = Visibility.Collapsed;
            ShowError("已取消下载。");
            ResetButtons();
        }
        catch (Exception ex)
        {
            ProgressPanel.Visibility = Visibility.Collapsed;
            ShowError(ex.Message);
            ResetButtons();
        }
    }

    private void ResetButtons()
    {
        _isUpdating = false;
        UpdateNowButton.IsEnabled = true;
        SkipButton.IsEnabled = true;
        UpdateNowButton.Content = "重试更新";
    }

    private void ShowError(string message)
    {
        ErrorText.Text = message;
        ErrorText.Visibility = Visibility.Visible;
    }

    private static string FormatBytes(long bytes)
    {
        const double kb = 1024.0;
        const double mb = kb * 1024.0;
        if (bytes >= mb)
        {
            return $"{bytes / mb:0.0} MB";
        }

        if (bytes >= kb)
        {
            return $"{bytes / kb:0.0} KB";
        }

        return $"{bytes} B";
    }
}

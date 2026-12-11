using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using CreditShow.Core;
using CreditShow.ViewModels;
using Microsoft.Win32;
using Forms = System.Windows.Forms;

namespace CreditShow;

public sealed class TrayController : IDisposable
{
    private readonly Forms.NotifyIcon _notifyIcon;
    private readonly Forms.ToolStripMenuItem _snapItem;
    private readonly Forms.ToolStripMenuItem _launchAtStartupItem;
    private readonly Forms.ToolStripMenuItem _checkUpdatesItem;
    private readonly Dictionary<ServiceId, Forms.ToolStripMenuItem> _serviceItems = new();
    private readonly List<(string? Plan, Forms.ToolStripMenuItem Item)> _antigravityPlanItems = [];
    private Action? _pendingBalloonAction;
    private Icon _icon;
    private nint _hIcon;
    private TrayRingSummary _lastSummary = new(null, null, null, TrayRingSeverity.NoData, "CreditShow");
    private bool _isLightTaskbar;
    private bool _disposed;

    public TrayController(
        Func<bool> isSnapToEdge,
        Func<bool> isLaunchAtStartup,
        Func<IReadOnlyList<ServiceId>> getServiceOrder,
        Func<IReadOnlyList<ServiceId>> getVisibleServices,
        Action<ServiceId, bool> onSetServiceVisibility,
        Func<string?> getAntigravityPlan,
        Action<string?> onSetAntigravityPlan,
        Action onShowWindow,
        Action onRefresh,
        Action onOpenCustomOrder,
        Action onToggleSnapToEdge,
        Action onToggleLaunchAtStartup,
        Func<string> getUpdateMenuLabel,
        Action onCheckUpdates,
        Action onExit)
    {
        _isLightTaskbar = ReadIsLightTaskbar();
        (_icon, _hIcon) = CreateRingTrayIcon(_lastSummary, _isLightTaskbar);
        SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;

        var menu = new Forms.ContextMenuStrip();
        foreach (var service in AppSettings.AllServices)
        {
            var captured = service;
            var label = QuotaMath.GetDefaultDisplayName(service);
            var item = new Forms.ToolStripMenuItem(label);
            item.Click += (_, _) => onSetServiceVisibility(captured, !item.Checked);
            _serviceItems[service] = item;
            menu.Items.Add(item);
        }

        menu.Items.Add(new Forms.ToolStripSeparator());
        var planMenu = new Forms.ToolStripMenuItem("Google 订阅");
        var nonePlanItem = new Forms.ToolStripMenuItem("不显示", null, (_, _) => onSetAntigravityPlan(null));
        _antigravityPlanItems.Add((null, nonePlanItem));
        planMenu.DropDownItems.Add(nonePlanItem);
        planMenu.DropDownItems.Add(new Forms.ToolStripSeparator());
        foreach (var option in AppSettings.AntigravityPlanOptions)
        {
            var capturedPlan = option;
            var optionItem = new Forms.ToolStripMenuItem(option, null, (_, _) => onSetAntigravityPlan(capturedPlan));
            _antigravityPlanItems.Add((capturedPlan, optionItem));
            planMenu.DropDownItems.Add(optionItem);
        }

        menu.Items.Add(planMenu);

        var refreshItem = new Forms.ToolStripMenuItem("立即刷新", null, (_, _) => onRefresh());
        var customOrderItem = new Forms.ToolStripMenuItem("自定义排序", null, (_, _) => onOpenCustomOrder());
        _snapItem = new Forms.ToolStripMenuItem("贴边吸附", null, (_, _) => onToggleSnapToEdge());
        _launchAtStartupItem = new Forms.ToolStripMenuItem("开机自启", null, (_, _) => onToggleLaunchAtStartup());
        _checkUpdatesItem = new Forms.ToolStripMenuItem(getUpdateMenuLabel(), null, (_, _) => onCheckUpdates());
        var exitItem = new Forms.ToolStripMenuItem("退出", null, (_, _) => onExit());

        menu.Items.AddRange(
        [
            new Forms.ToolStripSeparator(),
            refreshItem,
            customOrderItem,
            _snapItem,
            _launchAtStartupItem,
            _checkUpdatesItem,
            new Forms.ToolStripSeparator(),
            exitItem
        ]);
        menu.Opening += (_, _) =>
        {
            var order = getServiceOrder();
            var visible = getVisibleServices();
            for (var targetIndex = 0; targetIndex < order.Count; targetIndex++)
            {
                var service = order[targetIndex];
                if (!_serviceItems.TryGetValue(service, out var item))
                {
                    continue;
                }

                var currentIndex = menu.Items.IndexOf(item);
                if (currentIndex >= 0 && currentIndex != targetIndex)
                {
                    menu.Items.RemoveAt(currentIndex);
                    menu.Items.Insert(targetIndex, item);
                }

                var isShown = visible.Contains(service);
                item.Checked = isShown;
                item.Enabled = !isShown || visible.Count > 1;
            }

            var currentPlan = getAntigravityPlan();
            foreach (var (plan, item) in _antigravityPlanItems)
            {
                item.Checked = string.Equals(plan, currentPlan, StringComparison.OrdinalIgnoreCase);
            }

            _snapItem.Checked = isSnapToEdge();
            _launchAtStartupItem.Checked = isLaunchAtStartup();
            _checkUpdatesItem.Text = getUpdateMenuLabel();
        };

        _notifyIcon = new Forms.NotifyIcon
        {
            Icon = _icon,
            Text = "CreditShow",
            Visible = true,
            ContextMenuStrip = menu
        };
        _notifyIcon.MouseClick += (_, e) =>
        {
            if (e.Button == Forms.MouseButtons.Left)
            {
                onShowWindow();
            }
        };
        _notifyIcon.BalloonTipClicked += (_, _) =>
        {
            var action = _pendingBalloonAction;
            _pendingBalloonAction = null;
            action?.Invoke();
        };
    }

    public void ShowBalloon(string title, string text, Action? onClick = null)
    {
        if (_disposed)
        {
            return;
        }

        _pendingBalloonAction = onClick;
        _notifyIcon.ShowBalloonTip(5000, title, text, Forms.ToolTipIcon.Info);
    }

    public void UpdateRing(TrayRingSummary summary)
    {
        if (_disposed)
        {
            return;
        }

        _lastSummary = summary;
        var (nextIcon, nextHandle) = CreateRingTrayIcon(summary, _isLightTaskbar);
        var oldIcon = _icon;
        var oldHandle = _hIcon;
        _icon = nextIcon;
        _hIcon = nextHandle;
        _notifyIcon.Icon = nextIcon;
        _notifyIcon.Text = summary.TooltipText.Length <= 63 ? summary.TooltipText : summary.TooltipText[..63];
        oldIcon.Dispose();
        if (oldHandle != nint.Zero)
        {
            DestroyIcon(oldHandle);
        }
    }

    private void OnUserPreferenceChanged(object? sender, UserPreferenceChangedEventArgs e)
    {
        if (_disposed || e.Category is not (UserPreferenceCategory.General or UserPreferenceCategory.Desktop))
        {
            return;
        }

        var nextLight = ReadIsLightTaskbar();
        if (nextLight != _isLightTaskbar)
        {
            var dispatcher = System.Windows.Application.Current?.Dispatcher;
            if (dispatcher is not null && !dispatcher.CheckAccess())
            {
                dispatcher.BeginInvoke(() =>
                {
                    if (!_disposed && nextLight != _isLightTaskbar)
                    {
                        _isLightTaskbar = nextLight;
                        UpdateRing(_lastSummary);
                    }
                });
                return;
            }

            _isLightTaskbar = nextLight;
            UpdateRing(_lastSummary);
        }
    }

    private static bool ReadIsLightTaskbar()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (key?.GetValue("SystemUsesLightTheme") is int value)
            {
                return value != 0;
            }
        }
        catch
        {
        }

        return false;
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }

        _disposed = true;
        SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged;
        _notifyIcon.Visible = false;
        _notifyIcon.ContextMenuStrip?.Dispose();
        _notifyIcon.Dispose();
        _icon.Dispose();
        if (_hIcon != nint.Zero)
        {
            DestroyIcon(_hIcon);
        }
    }

    private static (Icon Icon, nint Handle) CreateRingTrayIcon(TrayRingSummary summary, bool isLightTaskbar)
    {
        var sysSize = Forms.SystemInformation.SmallIconSize;
        var targetSize = Math.Clamp(Math.Max(sysSize.Width, sysSize.Height), 16, 64);
        using var bmp = RenderTrayBitmap(summary, targetSize, isLightTaskbar);
        var hIcon = bmp.GetHicon();
        return (Icon.FromHandle(hIcon), hIcon);
    }

    internal static (double? OuterRatio, double? InnerRatio) ResolveRingRatios(TrayRingSummary summary)
    {
        if (summary.Severity != TrayRingSeverity.Value)
        {
            return (null, null);
        }

        var outerRatio = summary.MinFiveHourFraction
            ?? (summary.MinSevenDayFraction.HasValue ? null : summary.MinRemainingFraction);
        return (outerRatio, summary.MinSevenDayFraction);
    }

    internal static Bitmap RenderTrayBitmap(TrayRingSummary summary, int targetSize, bool isLightTaskbar)
    {
        const int hi = 256;
        using var canvas = new Bitmap(hi, hi, PixelFormat.Format32bppPArgb);
        using (var g = Graphics.FromImage(canvas))
        {
            g.SmoothingMode = SmoothingMode.HighQuality;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.CompositingQuality = CompositingQuality.HighQuality;
            g.Clear(Color.Transparent);
            g.ScaleTransform(hi / 128f, hi / 128f);

            var hasData = summary.Severity == TrayRingSeverity.Value;
            var (outerRatio, innerRatio) = ResolveRingRatios(summary);

            var fgOuter = isLightTaskbar ? Color.FromArgb(245, 22, 25, 32) : Color.FromArgb(248, 240, 244, 250);
            var fgInner = isLightTaskbar ? Color.FromArgb(196, 76, 84, 98) : Color.FromArgb(204, 154, 162, 176);
            var trackNormal = isLightTaskbar ? Color.FromArgb(64, 22, 25, 32) : Color.FromArgb(72, 255, 255, 255);
            var trackExhausted = isLightTaskbar ? Color.FromArgb(100, 52, 58, 68) : Color.FromArgb(104, 200, 208, 220);
            var coreColor = hasData
                ? fgOuter
                : (isLightTaskbar ? Color.FromArgb(164, 48, 54, 66) : Color.FromArgb(174, 210, 218, 230));

            DrawGaugeRing(g, new RectangleF(13f, 13f, 102f, 102f), 12.8f, outerRatio, fgOuter, trackNormal, trackExhausted);
            DrawGaugeRing(g, new RectangleF(38.5f, 38.5f, 51f, 51f), 10.8f, innerRatio, fgInner, trackNormal, trackExhausted);

            using var coreBrush = new SolidBrush(coreColor);
            g.FillEllipse(coreBrush, 54.5f, 54.5f, 19f, 19f);
        }

        if (targetSize == hi)
        {
            return (Bitmap)canvas.Clone();
        }

        var output = new Bitmap(targetSize, targetSize, PixelFormat.Format32bppArgb);
        using (var gOut = Graphics.FromImage(output))
        {
            gOut.CompositingMode = CompositingMode.SourceCopy;
            gOut.CompositingQuality = CompositingQuality.HighQuality;
            gOut.InterpolationMode = InterpolationMode.HighQualityBicubic;
            gOut.SmoothingMode = SmoothingMode.HighQuality;
            gOut.PixelOffsetMode = PixelOffsetMode.HighQuality;
            gOut.DrawImage(canvas, new Rectangle(0, 0, targetSize, targetSize), new Rectangle(0, 0, hi, hi), GraphicsUnit.Pixel);
        }

        return output;
    }

    private static void DrawGaugeRing(
        Graphics g,
        RectangleF rect,
        float thickness,
        double? fraction,
        Color arcColor,
        Color trackColor,
        Color exhaustedColor)
    {
        var isExhausted = fraction.HasValue && fraction.Value <= 0.0;
        using (var trackPen = new Pen(isExhausted ? exhaustedColor : trackColor, thickness))
        {
            g.DrawEllipse(trackPen, rect);
        }

        if (fraction is > 0.0 and var ratio)
        {
            var clamped = Math.Clamp(ratio, 0.0, 1.0);
            using var arcPen = new Pen(arcColor, thickness + 0.2f)
            {
                StartCap = LineCap.Round,
                EndCap = LineCap.Round
            };
            if (clamped >= 0.999)
            {
                g.DrawEllipse(arcPen, rect);
            }
            else
            {
                var sweep = (float)Math.Max(18.0, clamped * 360.0);
                g.DrawArc(arcPen, rect, -90f, sweep);
            }
        }
    }

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DestroyIcon(nint hIcon);
}

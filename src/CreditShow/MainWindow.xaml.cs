using System.Collections.Specialized;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using CreditShow.Controls;
using CreditShow.Core;
using CreditShow.ViewModels;
using Forms = System.Windows.Forms;
using WpfKeyEventArgs = System.Windows.Input.KeyEventArgs;
using WpfMenuItem = System.Windows.Controls.MenuItem;
using WpfMouseEventArgs = System.Windows.Input.MouseEventArgs;
using WpfPoint = System.Windows.Point;
using WpfSize = System.Windows.Size;

namespace CreditShow;

public partial class MainWindow : Window
{
    private const double DragThresholdDips = 5.0;
    private const double DetachDistanceDips = 24.0;
    private const double MaxPullStretchDips = 6.5;
    private const double BulgeStartGapDips = 32.0;
    private const double BridgeAttachGapDips = 20.0;
    private const double BridgeDetachGapDips = 26.0;
    private const double WallFlushToleranceDips = 1.6;
    private const double WallAnchorRampGapDips = 16.0;
    private const double DetachTetherDurationSeconds = 0.090;
    private const double DetachFollowRampSeconds = 0.095;
    private const double DetachInitialFollowRate = 12.0;
    private const double FreeDragFollowRate = 48.0;
    private const double NormalReboundRatio = 0.15;
    private const double MaxNormalImpactSpeedDips = 750.0;
    private const double DiscSizeDips = 46.0;
    private const double DividerSpanDips = 7.0;
    private const double MajorPaddingTotal = 18.0;

    private enum MotionMode
    {
        Idle,
        Peeling,
        FreeDrag,
        Settling
    }

    private readonly MainViewModel _viewModel;
    private readonly Action<AppSettings> _saveSettings;
    private readonly Func<Task> _refreshAction;
    private readonly Action<ServiceId, bool> _setServiceVisibilityAction;
    private readonly Action<IReadOnlyList<ServiceId>>? _setServiceOrderAction;
    private readonly Action<string?> _setAntigravityPlanAction;
    private readonly Action _exitAction;
    private readonly Func<bool, Task> _setClaudeConnection;
    private readonly Func<string>? _getUpdateMenuLabel;
    private readonly Func<Task>? _checkUpdatesAction;

    private AppSettings _currentSettings;
    private DockEdge _currentEdge;
    private DockEdge _surfaceEdge;
    private DockEdge _previewEdge;
    private DockEdge _bridgeEdge;
    private bool _bridgeConnected;
    private double _bridgeAmount;
    private double _bridgeVel;
    private double _bridgeTarget;
    private double _bridgeBulge;
    private double _bridgeBulgeTarget;
    private double _bridgeShear;
    private double _wallGap = double.PositiveInfinity;
    private WpfPoint? _lastPopupTargetCenter;
    private bool _allowWallClip;
    private double _flowAngleDeg;
    private double _flowStretch = 1.0;
    private bool _isHorizontal;

    private MotionMode _motionMode = MotionMode.Idle;
    private bool _dragPending;
    private bool _didDrag;
    private ServiceId? _draggingOrderService;
    private double _dragOrderStartY;
    private double _dragOrderGrabOffsetY;
    private double _dragOrderRowStride;
    private double[] _dragOrderSlotTops = [];
    private double _dragOrderOffsetY;
    private bool _isDraggingOrderRow;
    private bool _isHovered;
    private bool _renderHooked;
    private bool _snapImpactPlayed;
    private DispatcherTimer? _copyAgyResetTimer;
    private long _lastRenderTicks;
    private TimeSpan _lastRenderingTime = TimeSpan.MinValue;
    private nint _hwnd;

    // Cached monitor geometry and pixel bounds to avoid per-frame GDI/DPI enumeration and redundant SetWindowPos.
    private List<RectBounds>? _dragWorkAreas;
    private RectBounds _dragPrimaryWorkArea;
    private Matrix _cachedToDevice = Matrix.Identity;
    private Matrix _cachedFromDevice = Matrix.Identity;
    private bool _hasCachedTransform;
    private int _lastPxX = int.MinValue;
    private int _lastPxY = int.MinValue;
    private int _lastPxW = int.MinValue;
    private int _lastPxH = int.MinValue;

    // Anchor and cursor state in DIP coordinates
    private WpfPoint _pressCursorDip;
    private DockEdge _anchorEdge;
    private double _anchorLeft;
    private double _anchorTop;
    private RectBounds _anchorWorkArea;
    private double _winX;
    private double _winY;
    private double _winVelX;
    private double _winVelY;
    private double _smoothVelX;
    private double _smoothVelY;
    private double _targetX;
    private double _targetY;
    private double _winW = WindowPlacementHelper.DockWindowWidth;
    private double _winH = 158.0;

    // Liquid spring values
    private double _adhesion;
    private double _adhesionVel;
    private double _adhesionTarget;
    private double _wallAnchor;
    private double _wallAnchorVel;
    private double _wallAnchorTarget;
    private double _wallTether;
    private double _wallTetherTarget;
    private double _detachElapsed = DetachFollowRampSeconds;
    private double _pullStretch;
    private double _pullVel;
    private double _pullTarget;
    private double _collapse;
    private double _collapseVel;
    private double _collapseTarget;
    private double _scaleX = 1.0;
    private double _scaleY = 1.0;
    private double _scaleVelX;
    private double _scaleVelY;
    private double _scaleTargetX = 1.0;
    private double _scaleTargetY = 1.0;
    private double _shadowElevation;
    private double _shadowTarget;
    private double _flowPhase;
    private double _breath;
    private WpfPoint _specPos = new(0.28, 0.24);
    private WpfPoint _specTarget = new(0.28, 0.24);
    private double _specIntensity;
    private double _shimmerProgress = -1.0;

    public MainWindow(
        MainViewModel viewModel,
        AppSettings initialSettings,
        Action<AppSettings> saveSettings,
        Func<Task> refreshAction,
        Action<ServiceId, bool> setServiceVisibilityAction,
        Action<string?> setAntigravityPlanAction,
        Action exitAction,
        Func<bool, Task> setClaudeConnection,
        Func<string>? getUpdateMenuLabel = null,
        Func<Task>? checkUpdatesAction = null,
        Action<IReadOnlyList<ServiceId>>? setServiceOrderAction = null)
    {
        _viewModel = viewModel;
        _currentSettings = initialSettings;
        _currentEdge = initialSettings.SnapToEdge ? initialSettings.DockedEdge : DockEdge.None;
        _surfaceEdge = _currentEdge;
        _allowWallClip = _currentEdge != DockEdge.None;
        _adhesion = _adhesionTarget = _currentEdge == DockEdge.None ? 0.0 : 1.0;
        _wallAnchor = _wallAnchorTarget = _allowWallClip ? 1.0 : 0.0;
        _wallTether = _wallTetherTarget = _allowWallClip ? 1.0 : 0.0;
        _shadowElevation = _shadowTarget = _currentEdge == DockEdge.None ? 0.65 : 0.0;
        _saveSettings = saveSettings;
        _refreshAction = refreshAction;
        _setServiceVisibilityAction = setServiceVisibilityAction;
        _setServiceOrderAction = setServiceOrderAction;
        _setAntigravityPlanAction = setAntigravityPlanAction;
        _exitAction = exitAction;
        _setClaudeConnection = setClaudeConnection;
        _getUpdateMenuLabel = getUpdateMenuLabel;
        _checkUpdatesAction = checkUpdatesAction;

        DataContext = _viewModel;
        InitializeComponent();

        _viewModel.IsTopmost = initialSettings.Topmost;
        ApplyOrientation(WindowPlacementHelper.IsHorizontalEdge(_currentEdge), updateWindowBounds: true);
        UpdateTransformOrigin(_surfaceEdge, _wallAnchor);
        PushSurfaceVisuals();

        _viewModel.Discs.CollectionChanged += Discs_CollectionChanged;
        _viewModel.PropertyChanged += ViewModel_PropertyChanged;

        Loaded += (_, _) => ApplyResolvedPlacement(animate: false);
        Closed += (_, _) =>
        {
            ResetCopyAgyInstallFeedback();
            StopRenderLoop();
            _viewModel.Discs.CollectionChanged -= Discs_CollectionChanged;
            _viewModel.PropertyChanged -= ViewModel_PropertyChanged;
        };
    }

    public AppSettings CurrentSettings => _currentSettings;

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        _hwnd = new WindowInteropHelper(this).Handle;
        HideFromAltTab();
    }

    private void HideFromAltTab()
    {
        if (_hwnd == nint.Zero)
        {
            return;
        }

        var exStyle = GetWindowLongPtr(_hwnd, GwlExStyle).ToInt64();
        exStyle |= WsExToolWindow;
        exStyle &= ~WsExAppWindow;
        SetWindowLongPtr(_hwnd, GwlExStyle, (nint)exStyle);
    }

    /// <summary>
    /// Sets static geometry and sheen parameters directly (used by offline visual snapshots).
    /// </summary>
    public void SetLiquidPreviewState(
        DockEdge edge,
        double adhesion,
        double pullStretch,
        double shimmerProgress = -1.0,
        double specularIntensity = 0.0,
        double specularX = 0.28,
        double specularY = 0.24,
        double scaleX = 1.0,
        double scaleY = 1.0,
        double collapse = 0.0,
        DockEdge bridgeEdge = DockEdge.None,
        double bridgeAmount = 0.0,
        double bridgeBulge = 0.0,
        double wallGap = double.PositiveInfinity,
        double flowAngleDeg = 0.0,
        double flowStretch = 1.0,
        double bridgeShear = 0.0)
    {
        StopRenderLoop();
        _motionMode = MotionMode.Idle;
        _currentEdge = adhesion > 0.05 ? edge : DockEdge.None;
        _surfaceEdge = edge;
        _allowWallClip = edge != DockEdge.None && adhesion > 0.05;
        _wallAnchor = _wallAnchorTarget = _allowWallClip ? 1.0 : 0.0;
        _wallAnchorVel = 0.0;
        _wallTether = _wallTetherTarget = _allowWallClip ? 1.0 : 0.0;
        _bridgeEdge = bridgeEdge;
        _bridgeConnected = bridgeAmount > 0.5;
        _bridgeAmount = _bridgeTarget = bridgeAmount;
        _bridgeBulge = _bridgeBulgeTarget = bridgeBulge;
        _bridgeShear = bridgeShear;
        _wallGap = wallGap;
        _flowAngleDeg = flowAngleDeg;
        _flowStretch = flowStretch;
        ApplyOrientation(WindowPlacementHelper.IsHorizontalEdge(edge), updateWindowBounds: true);
        _adhesion = _adhesionTarget = adhesion;
        _pullStretch = _pullTarget = pullStretch;
        _collapse = _collapseTarget = collapse;
        _shimmerProgress = shimmerProgress;
        _specIntensity = specularIntensity;
        _specPos = _specTarget = new WpfPoint(specularX, specularY);
        _breath = adhesion > 0.05 ? 0.45 : 0.0;
        _scaleX = _scaleTargetX = scaleX;
        _scaleY = _scaleTargetY = scaleY;
        _shadowElevation = _shadowTarget = Math.Max(collapse, 1.0 - Math.Clamp(adhesion, 0.0, 1.0));
        UpdateTransformOrigin(edge, _wallAnchor);
        PushSurfaceVisuals();
    }

    public void ApplyExternalSettings(AppSettings updated)
    {
        _currentSettings = updated;
        _viewModel.IsTopmost = updated.Topmost;
        Topmost = updated.Topmost;

        if (!IsLoaded)
        {
            var nextEdge = updated.SnapToEdge ? updated.DockedEdge : DockEdge.None;
            _currentEdge = nextEdge;
            _surfaceEdge = nextEdge;
            _allowWallClip = nextEdge != DockEdge.None;
            _adhesion = _adhesionTarget = nextEdge == DockEdge.None ? 0.0 : 1.0;
            _wallAnchor = _wallAnchorTarget = _allowWallClip ? 1.0 : 0.0;
            _wallAnchorVel = 0.0;
            _wallTether = _wallTetherTarget = _allowWallClip ? 1.0 : 0.0;
            ApplyOrientation(WindowPlacementHelper.IsHorizontalEdge(nextEdge), updateWindowBounds: true);
            UpdateTransformOrigin(_surfaceEdge, _wallAnchor);
            PushSurfaceVisuals();
            return;
        }

        if (updated.SnapToEdge)
        {
            BeginSnapSettle(persistAfter: false, animate: true);
        }
        else
        {
            ReleaseDockedState();
        }
    }

    public void ShowAndBringToFront()
    {
        if (!IsVisible)
        {
            Show();
        }

        if (WindowState == WindowState.Minimized)
        {
            WindowState = WindowState.Normal;
        }

        ApplyResolvedPlacement(animate: false);
        Activate();
    }

    public void HideToTray()
    {
        DetailPopup.IsOpen = false;
        OrderPopup.IsOpen = false;
        _dragPending = false;
        if (_motionMode is MotionMode.Peeling or MotionMode.FreeDrag)
        {
            EndInteractiveDrag();
        }

        _isHovered = false;
        _specIntensity = _breath = 0;
        _flowStretch = 1;
        _shimmerProgress = -1;
        ApplyResolvedPlacement(animate: false);
        StopRenderLoop();
        Hide();
    }

    public void ApplyVisibilitySettings(AppSettings settings)
    {
        _currentSettings = _currentSettings with { VisibleServices = settings.VisibleServices };
        PersistPlacement();
    }

    public void ApplyServiceOrderSettings(AppSettings settings)
    {
        _currentSettings = _currentSettings with
        {
            ServiceOrder = settings.ServiceOrder,
            VisibleServices = settings.VisibleServices
        };
        if (IsLoaded && double.IsFinite(_winX) && double.IsFinite(_winY))
        {
            PersistPlacement();
            return;
        }

        _saveSettings(_currentSettings);
    }

    public void ApplyAntigravityPlan(string? planLabel)
    {
        _currentSettings = _currentSettings with { AntigravityPlanLabel = planLabel };
    }

    public void ApplyLaunchAtStartup(bool launchAtStartup)
    {
        _currentSettings = _currentSettings with { LaunchAtStartup = launchAtStartup };
    }

    public void ApplyIgnoredUpdateVersion(string? ignoredUpdateVersion)
    {
        _currentSettings = _currentSettings with { IgnoredUpdateVersion = ignoredUpdateVersion };
    }

    private void ViewModel_PropertyChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(MainViewModel.ActiveDetail) && _viewModel.ActiveDetail is null)
        {
            DetailPopup.IsOpen = false;
        }
    }

    public void SetTopmost(bool topmost)
    {
        _currentSettings = _currentSettings with { Topmost = topmost };
        _viewModel.IsTopmost = topmost;
        Topmost = topmost;
        PersistPlacement();
    }

    public void SetSnapToEdge(bool snapToEdge)
    {
        _currentSettings = _currentSettings with { SnapToEdge = snapToEdge };
        if (IsLoaded)
        {
            if (snapToEdge)
            {
                BeginSnapSettle(persistAfter: true, animate: true);
                return;
            }

            ReleaseDockedState();
        }

        PersistPlacement();
    }

    private void ReleaseDockedState()
    {
        _currentEdge = DockEdge.None;
        _allowWallClip = false;
        _adhesionTarget = 0.0;
        _pullTarget = 0.0;
        _wallAnchorTarget = 0.0;
        _wallTetherTarget = 0.0;
        _shadowTarget = 0.72;
        _currentSettings = _currentSettings with { DockedEdge = DockEdge.None };
        if (SystemParameters.ClientAreaAnimation)
        {
            TriggerShimmer();
            EnsureRenderLoop();
            return;
        }

        _adhesion = _adhesionVel = 0.0;
        _pullStretch = _pullVel = 0.0;
        _wallAnchor = _wallAnchorVel = 0.0;
        _wallTether = 0.0;
        _shadowElevation = _shadowTarget;
        _surfaceEdge = DockEdge.None;
        ClearBridgeState(immediate: true);
        PushSurfaceVisuals();
    }

    public void PersistPlacement()
    {
        if (!IsLoaded || !double.IsFinite(_winX) || !double.IsFinite(_winY))
        {
            return;
        }

        _currentSettings = _currentSettings with
        {
            WindowLeft = Math.Round(_winX, 1),
            WindowTop = Math.Round(_winY, 1),
            WindowWidth = Math.Round(_winW, 1),
            Topmost = _viewModel.IsTopmost,
            DockedEdge = _currentEdge,
            VisibleServices = _viewModel.VisibleServices.ToList(),
            ServiceOrder = _viewModel.ServiceOrder.ToList(),
            AntigravityPlanLabel = _viewModel.AntigravityPlanOverride
        };
        _saveSettings(_currentSettings);
    }

    public void ApplyDockChrome(DockEdge edge)
    {
        _surfaceEdge = edge;
        _allowWallClip = edge != DockEdge.None;
        _adhesion = _adhesionTarget = edge == DockEdge.None ? 0.0 : 1.0;
        _wallAnchor = _wallAnchorTarget = _allowWallClip ? 1.0 : 0.0;
        _wallAnchorVel = 0.0;
        _wallTether = _wallTetherTarget = _allowWallClip ? 1.0 : 0.0;
        _pullStretch = _pullTarget = 0.0;
        ApplyOrientation(WindowPlacementHelper.IsHorizontalEdge(edge), updateWindowBounds: true);
        UpdateTransformOrigin(edge, _wallAnchor);
        PushSurfaceVisuals();
    }

    private void Discs_CollectionChanged(object? sender, NotifyCollectionChangedEventArgs e)
    {
        var size = ComputeWindowSize(_isHorizontal);
        if (Math.Abs(size.Width - _winW) < 0.1 && Math.Abs(size.Height - _winH) < 0.1)
        {
            return;
        }

        _winW = size.Width;
        _winH = size.Height;
        Width = _winW;
        Height = _winH;

        if (IsLoaded && _motionMode == MotionMode.Idle)
        {
            ReanchorPreservingEdge();
            if (SystemParameters.ClientAreaAnimation)
            {
                if (_isHorizontal)
                {
                    _scaleVelX += 0.65;
                    _scaleVelY -= 0.28;
                }
                else
                {
                    _scaleVelX -= 0.28;
                    _scaleVelY += 0.65;
                }

                TriggerShimmer();
                EnsureRenderLoop();
            }
        }
        else
        {
            PushSurfaceVisuals();
        }
    }

    private WpfSize ComputeWindowSize(bool horizontal)
    {
        var margin2 = WindowPlacementHelper.ShadowMargin * 2.0;
        double span = 0;
        foreach (var disc in _viewModel.Discs)
        {
            if (disc.Data.SeparatorVisibility == Visibility.Visible)
            {
                span += DividerSpanDips;
            }

            span += horizontal ? disc.Data.HorizontalItemMargin.Left : disc.Data.VerticalItemMargin.Top;
            span += DiscSizeDips;
        }

        var majorBody = span > 0 ? MajorPaddingTotal + span : 64.0;
        var minorBody = WindowPlacementHelper.DockCardWidth;
        return horizontal
            ? new WpfSize(majorBody + margin2, minorBody + margin2)
            : new WpfSize(minorBody + margin2, majorBody + margin2);
    }

    private void ApplyOrientation(bool horizontal, bool updateWindowBounds)
    {
        _isHorizontal = horizontal;
        _viewModel.IsHorizontal = horizontal;
        DiscHost.Margin = horizontal ? new Thickness(9, 7, 9, 7) : new Thickness(7, 9, 7, 9);

        var next = ComputeWindowSize(horizontal);
        _winW = next.Width;
        _winH = next.Height;
        if (updateWindowBounds)
        {
            Width = _winW;
            Height = _winH;
        }
    }

    private void ApplyResolvedPlacement(bool animate)
    {
        var desiredEdge = _currentSettings.SnapToEdge ? _currentSettings.DockedEdge : DockEdge.None;
        ApplyOrientation(WindowPlacementHelper.IsHorizontalEdge(desiredEdge), updateWindowBounds: true);

        var (areas, primary) = GetWorkAreasInDips();
        var (left, top, edge) = WindowPlacementHelper.ResolvePlacement(
            _currentSettings.WindowLeft,
            _currentSettings.WindowTop,
            _winW,
            _winH,
            _currentSettings.SnapToEdge,
            _currentSettings.DockedEdge,
            areas,
            primary);

        var edgeHorizontal = WindowPlacementHelper.IsHorizontalEdge(edge);
        if (edgeHorizontal != _isHorizontal)
        {
            ApplyOrientation(edgeHorizontal, updateWindowBounds: true);
            (left, top, edge) = WindowPlacementHelper.ResolvePlacement(
                _currentSettings.WindowLeft,
                _currentSettings.WindowTop,
                _winW,
                _winH,
                _currentSettings.SnapToEdge,
                edge,
                areas,
                primary);
        }

        _currentEdge = edge;
        _surfaceEdge = edge;
        _previewEdge = edge;
        _allowWallClip = edge != DockEdge.None && !animate;
        ClearBridgeState(immediate: !animate);
        _targetX = left;
        _targetY = top;
        _adhesionTarget = edge == DockEdge.None ? 0.0 : 1.0;
        _wallAnchorTarget = edge == DockEdge.None ? 0.0 : 1.0;
        _wallTetherTarget = _allowWallClip ? 1.0 : 0.0;
        _pullTarget = 0.0;
        _shadowTarget = edge == DockEdge.None ? 0.70 : 0.0;
        UpdateTransformOrigin(edge, animate ? _wallAnchor : _wallAnchorTarget);

        if (animate)
        {
            _motionMode = MotionMode.Settling;
            _snapImpactPlayed = false;
            EnsureRenderLoop();
        }
        else
        {
            _motionMode = MotionMode.Idle;
            _winX = left;
            _winY = top;
            _winVelX = 0;
            _winVelY = 0;
            _adhesion = _adhesionTarget;
            _adhesionVel = 0;
            _wallAnchor = _wallAnchorTarget;
            _wallAnchorVel = 0;
            _wallTether = _wallTetherTarget;
            _detachElapsed = DetachFollowRampSeconds;
            _pullStretch = 0;
            _pullVel = 0;
            _collapse = _collapseTarget = 0;
            _collapseVel = 0;
            _scaleX = _scaleY = _scaleTargetX = _scaleTargetY = 1.0;
            _scaleVelX = _scaleVelY = 0;
            _shadowElevation = _shadowTarget;
            Left = left;
            Top = top;
            PushSurfaceVisuals();
        }
    }

    private void ReanchorPreservingEdge()
    {
        var (areas, primary) = GetWorkAreasInDips();
        var (left, top, edge) = WindowPlacementHelper.ResolvePlacement(
            _winX,
            _winY,
            _winW,
            _winH,
            _currentSettings.SnapToEdge,
            _currentEdge,
            areas,
            primary);

        _winX = _targetX = left;
        _winY = _targetY = top;
        _currentEdge = edge;
        Left = left;
        Top = top;
        UpdateTransformOrigin(_surfaceEdge, _wallAnchor);
        PushSurfaceVisuals();
    }

    private void Window_MouseEnter(object sender, WpfMouseEventArgs e)
    {
        _isHovered = true;
        UpdateSpecularFromWindowPoint(e.GetPosition(this));
        EnsureRenderLoop();
    }

    private void Window_MouseLeave(object sender, WpfMouseEventArgs e)
    {
        _isHovered = false;
        if (_motionMode == MotionMode.Idle)
        {
            EnsureRenderLoop();
        }
    }

    private void Window_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if ((DetailPopup.IsOpen && DetailPopup.Child is DependencyObject popupRoot && IsDescendantOf(e.OriginalSource as DependencyObject, popupRoot))
            || (OrderPopup.IsOpen && OrderPopup.Child is DependencyObject orderRoot && IsDescendantOf(e.OriginalSource as DependencyObject, orderRoot)))
        {
            return;
        }

        _dragPending = true;
        _didDrag = false;
        _pressCursorDip = GetCursorDip();

        UpdateSpecularFromWindowPoint(e.GetPosition(this));
        // Gentle tactile liquid press cushion
        _scaleVelX -= 0.45;
        _scaleVelY -= 0.45;
        EnsureRenderLoop();
    }

    private void Window_PreviewMouseMove(object sender, WpfMouseEventArgs e)
    {
        if (_motionMode is MotionMode.Peeling or MotionMode.FreeDrag)
        {
            if (e.LeftButton != MouseButtonState.Pressed)
            {
                EndInteractiveDrag();
            }

            // Position & specular updates are sampled once per compositor frame in OnCompositionRendering.
            return;
        }

        UpdateSpecularFromWindowPoint(e.GetPosition(this));
        EnsureRenderLoop();

        if (!_dragPending || e.LeftButton != MouseButtonState.Pressed)
        {
            return;
        }

        var cursorDip = GetCursorDip();
        var dx = cursorDip.X - _pressCursorDip.X;
        var dy = cursorDip.Y - _pressCursorDip.Y;
        if (dx * dx + dy * dy < DragThresholdDips * DragThresholdDips)
        {
            return;
        }

        BeginInteractiveDrag(cursorDip);
        e.Handled = true;
    }

    private void Window_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        var wasPendingClick = _dragPending && !_didDrag;
        _dragPending = false;
        if (_motionMode is MotionMode.Peeling or MotionMode.FreeDrag)
        {
            UpdateDragTargets(GetCursorDip());
            EndInteractiveDrag();
            e.Handled = true;
        }
        else if (wasPendingClick && SystemParameters.ClientAreaAnimation)
        {
            _scaleVelX += 0.34;
            _scaleVelY += 0.34;
            EnsureRenderLoop();
        }
    }

    private void Window_LostMouseCapture(object sender, WpfMouseEventArgs e)
    {
        _dragPending = false;
        if (_motionMode is MotionMode.Peeling or MotionMode.FreeDrag)
        {
            EndInteractiveDrag();
        }
    }

    private void BeginInteractiveDrag(WpfPoint cursorDip)
    {
        _dragPending = false;
        _didDrag = true;
        DetailPopup.IsOpen = false;
        OrderPopup.IsOpen = false;
        _winX = Left;
        _winY = Top;
        _winVelX = 0;
        _winVelY = 0;
        _smoothVelX = 0;
        _smoothVelY = 0;
        _lastPxX = int.MinValue;
        RefreshCachedDpiAndWorkAreas();

        CaptureMouse();

        if (_currentEdge != DockEdge.None && _currentSettings.SnapToEdge)
        {
            _motionMode = MotionMode.Peeling;
            _anchorEdge = _currentEdge;
            _surfaceEdge = _currentEdge;
            _previewEdge = _currentEdge;
            _allowWallClip = true;
            _wallAnchor = _wallAnchorTarget = 1.0;
            _wallAnchorVel = 0.0;
            _wallTether = _wallTetherTarget = 1.0;
            ClearBridgeState(immediate: true);
            _anchorLeft = _winX;
            _anchorTop = _winY;
            _anchorWorkArea = FindWorkArea(_winX + _winW / 2.0, _winY + _winH / 2.0, _dragWorkAreas!, _dragPrimaryWorkArea);
            UpdateTransformOrigin(_anchorEdge, 1.0);
        }
        else
        {
            _motionMode = MotionMode.FreeDrag;
            _previewEdge = DockEdge.None;
            _allowWallClip = false;
            _adhesion = _adhesionTarget = 0.0;
            _wallAnchor = _wallAnchorTarget = 0.0;
            _wallAnchorVel = 0.0;
            _wallTether = _wallTetherTarget = 0.0;
            _detachElapsed = DetachFollowRampSeconds;
            _pullTarget = 0.0;
            _collapseTarget = 1.0;
            _shadowTarget = 1.0;
            UpdateTransformOrigin(DockEdge.None, 0.0);
            TriggerShimmer();
        }

        UpdateDragTargets(cursorDip);
        EnsureRenderLoop();
    }

    private void RefreshCachedDpiAndWorkAreas()
    {
        var (areas, primary) = GetWorkAreasInDips();
        _dragWorkAreas = areas;
        _dragPrimaryWorkArea = primary;
        var source = PresentationSource.FromVisual(this);
        if (source?.CompositionTarget is { } ct)
        {
            _cachedToDevice = ct.TransformToDevice;
            _cachedFromDevice = ct.TransformFromDevice;
            _hasCachedTransform = true;
        }
        else
        {
            _hasCachedTransform = false;
        }
    }

    private void UpdateDragTargets(WpfPoint cursorDip)
    {
        var margin = WindowPlacementHelper.ShadowMargin;
        var inset = WindowPlacementHelper.EdgeGap - margin;

        if (_motionMode == MotionMode.Peeling)
        {
            var dx = cursorDip.X - _pressCursorDip.X;
            var dy = cursorDip.Y - _pressCursorDip.Y;
            var outward = _anchorEdge switch
            {
                DockEdge.Right => -dx,
                DockEdge.Left => dx,
                DockEdge.Top => dy,
                DockEdge.Bottom => -dy,
                _ => Math.Sqrt(dx * dx + dy * dy)
            };

            if (outward >= DetachDistanceDips)
            {
                DetachFromAnchorEdge(cursorDip);
                return;
            }

            var positiveOut = Math.Max(0.0, outward);
            var ratio = Math.Clamp(positiveOut / DetachDistanceDips, 0.0, 1.0);
            var easedStretch = 1.0 - Math.Pow(1.0 - ratio, 1.85);
            var lateTension = ratio > 0.7 ? (ratio - 0.7) / 0.3 : 0.0;
            var lateEase = lateTension * lateTension;
            var stretch = easedStretch * MaxPullStretchDips;
            _pullTarget = stretch;
            _adhesionTarget = 1.0 - 0.12 * ratio - 0.08 * lateEase;
            _collapseTarget = 0.07 * ratio + 0.13 * lateEase;
            _shadowTarget = ratio * 0.28 + lateEase * 0.12;

            var axisStretch = 1.0 + 0.024 * easedStretch + 0.012 * lateEase;
            var crossSquish = 1.0 / Math.Sqrt(axisStretch);
            if (WindowPlacementHelper.IsHorizontalEdge(_anchorEdge))
            {
                var minX = _anchorWorkArea.Left + inset;
                var maxX = Math.Max(minX, _anchorWorkArea.Right - _winW - inset);
                _targetX = Math.Clamp(_anchorLeft + dx, minX, maxX);
                _targetY = _anchorEdge == DockEdge.Top ? _anchorTop + stretch : _anchorTop - stretch;
                _scaleTargetX = crossSquish;
                _scaleTargetY = axisStretch;
            }
            else
            {
                var minY = _anchorWorkArea.Top + inset;
                var maxY = Math.Max(minY, _anchorWorkArea.Bottom - _winH - inset);
                _targetX = _anchorEdge == DockEdge.Left ? _anchorLeft + stretch : _anchorLeft - stretch;
                _targetY = Math.Clamp(_anchorTop + dy, minY, maxY);
                _scaleTargetX = axisStretch;
                _scaleTargetY = crossSquish;
            }

            return;
        }

        // Free drag: keep the condensed orb centered cleanly under the cursor inside the active work area
        var areas = _dragWorkAreas;
        var primary = _dragPrimaryWorkArea;
        if (areas is null)
        {
            RefreshCachedDpiAndWorkAreas();
            areas = _dragWorkAreas!;
            primary = _dragPrimaryWorkArea;
        }

        var host = FindWorkArea(cursorDip.X, cursorDip.Y, areas, primary);
        var orbHalf = LiquidGlassSurface.OrbDiameter / 2.0;
        var centerX = Math.Clamp(cursorDip.X, host.Left + orbHalf, Math.Max(host.Left + orbHalf, host.Right - orbHalf));
        var centerY = Math.Clamp(cursorDip.Y, host.Top + orbHalf, Math.Max(host.Top + orbHalf, host.Bottom - orbHalf));

        var (preview, distance) = WindowPlacementHelper.DetectPreviewEdge(
            centerX,
            centerY,
            LiquidGlassSurface.OrbDiameter,
            _previewEdge,
            areas,
            primary);

        _previewEdge = preview;
        var wantHorizontal = WindowPlacementHelper.IsHorizontalEdge(preview);
        // Pivot the underlying window orientation only once rounded and centered into an orb so there is zero visual snap.
        if (wantHorizontal != _isHorizontal && _collapse >= 0.55 && _wallAnchor < 0.15)
        {
            SwapOrientationUnderOrb(wantHorizontal, centerX, centerY);
        }

        _targetX = centerX - _winW / 2.0;
        _targetY = centerY - _winH / 2.0;
        _pullTarget = 0.0;
        _collapseTarget = 1.0;
        _shadowTarget = 1.0;
        _adhesionTarget = 0.0;
        _allowWallClip = false;

        // Real physical-bezel capillary liquid attraction & snap-bridge with hysteresis.
        if (_currentSettings.SnapToEdge && preview != DockEdge.None)
        {
            var wasConnectedToSame = _bridgeConnected && _bridgeEdge == preview;
            if (wasConnectedToSame)
            {
                if (distance > BridgeDetachGapDips)
                {
                    _bridgeConnected = false;
                    _bridgeTarget = 0.0;
                    _bridgeVel = -5.8;
                    ApplyEdgePulse(preview, normalKick: -0.46, tangentKick: 0.38);
                    TriggerShimmer();
                }
            }
            else if (_collapse >= 0.84 && _adhesion <= 0.08 && _wallAnchor <= 0.08 && distance <= BridgeAttachGapDips)
            {
                _bridgeEdge = preview;
                _bridgeConnected = true;
                _bridgeTarget = 1.0;
                _bridgeVel = 6.6;
                ApplyEdgePulse(preview, normalKick: 0.42, tangentKick: -0.34);
                TriggerShimmer();
            }

            if (_bridgeConnected && _bridgeEdge == preview)
            {
                _bridgeBulgeTarget = 1.0;
                var closeness = 1.0 - Math.Clamp(distance / BridgeDetachGapDips, 0.0, 1.0);
                var pullIn = Math.Min(distance, 3.8 * (0.35 + 0.65 * closeness));
                if (preview == DockEdge.Left) _targetX -= pullIn;
                else if (preview == DockEdge.Right) _targetX += pullIn;
                else if (preview == DockEdge.Top) _targetY -= pullIn;
                else if (preview == DockEdge.Bottom) _targetY += pullIn;
                _shadowTarget = 1.0 - 0.35 * closeness;
            }
            else if (distance <= BulgeStartGapDips)
            {
                if (_bridgeAmount < 0.04)
                {
                    _bridgeEdge = preview;
                }

                _bridgeTarget = 0.0;
                var approach = 1.0 - Math.Clamp((distance - BridgeAttachGapDips) / (BulgeStartGapDips - BridgeAttachGapDips), 0.0, 1.0);
                _bridgeBulgeTarget = approach;
                var subtlePull = 1.8 * approach * approach;
                if (preview == DockEdge.Left) _targetX -= subtlePull;
                else if (preview == DockEdge.Right) _targetX += subtlePull;
                else if (preview == DockEdge.Top) _targetY -= subtlePull;
                else if (preview == DockEdge.Bottom) _targetY += subtlePull;
            }
            else
            {
                _bridgeConnected = false;
                _bridgeTarget = 0.0;
                _bridgeBulgeTarget = 0.0;
            }
        }
        else
        {
            ClearBridgeState(immediate: false);
        }
    }

    private void ClearBridgeState(bool immediate)
    {
        _bridgeConnected = false;
        _bridgeTarget = 0.0;
        _bridgeBulgeTarget = 0.0;
        if (immediate)
        {
            _bridgeEdge = DockEdge.None;
            _bridgeAmount = 0.0;
            _bridgeVel = 0.0;
            _bridgeBulge = 0.0;
            _bridgeShear = 0.0;
            _wallGap = double.PositiveInfinity;
        }
    }

    private void DetachFromAnchorEdge(WpfPoint cursorDip)
    {
        var anchorEdge = _anchorEdge;
        var animate = SystemParameters.ClientAreaAnimation;
        _motionMode = MotionMode.FreeDrag;
        _currentEdge = DockEdge.None;
        _previewEdge = DockEdge.None;
        _allowWallClip = false;
        _adhesionTarget = 0.0;
        _pullTarget = 0.0;
        _collapseTarget = 1.0;
        _wallAnchorTarget = 0.0;
        _wallTetherTarget = 0.0;
        _shadowTarget = 1.0;

        if (animate)
        {
            _adhesionVel = -4.6;
            _pullVel = -34.0;
            _collapseVel = 2.6;
            _wallTether = 1.0;
            _detachElapsed = 0.0;
            // Restrained release recoil paired with the continuous tether pinch-off.
            ApplyEdgePulse(anchorEdge, normalKick: -0.96, tangentKick: 0.88);
            TriggerShimmer();
        }
        else
        {
            _adhesion = _adhesionVel = 0.0;
            _pullStretch = _pullVel = 0.0;
            _collapse = 1.0;
            _collapseVel = 0.0;
            _wallAnchor = _wallAnchorVel = 0.0;
            _wallTether = 0.0;
            _detachElapsed = DetachFollowRampSeconds;
        }

        UpdateTransformOrigin(_surfaceEdge, _wallAnchor);
        UpdateDragTargets(cursorDip);
    }

    private void SwapOrientationUnderOrb(bool toHorizontal, double orbCenterX, double orbCenterY)
    {
        var prevCenterX = _winX + _winW / 2.0;
        var prevCenterY = _winY + _winH / 2.0;
        ApplyOrientation(toHorizontal, updateWindowBounds: false);
        _winX = prevCenterX - _winW / 2.0;
        _winY = prevCenterY - _winH / 2.0;
        _targetX = orbCenterX - _winW / 2.0;
        _targetY = orbCenterY - _winH / 2.0;
        _lastPxX = int.MinValue;
        ApplyWindowBoundsFast(_winX, _winY, _winW, _winH, includeSize: true);
        PushSurfaceVisuals();
    }

    private void EndInteractiveDrag()
    {
        _dragPending = false;
        if (_motionMode == MotionMode.Peeling)
        {
            // Released before breaking surface tension: snap flush back onto the anchored wall with gentle tangential glide.
            var inset = WindowPlacementHelper.EdgeGap - WindowPlacementHelper.ShadowMargin;
            _motionMode = MotionMode.Settling;
            _currentEdge = _anchorEdge;
            _surfaceEdge = _anchorEdge;
            if (WindowPlacementHelper.IsHorizontalEdge(_anchorEdge))
            {
                var glideX = SystemParameters.ClientAreaAnimation ? Math.Clamp(_smoothVelX * 0.055, -42.0, 42.0) : 0.0;
                var minX = _anchorWorkArea.Left + inset;
                var maxX = Math.Max(minX, _anchorWorkArea.Right - _winW - inset);
                _targetX = Math.Clamp(_targetX + glideX, minX, maxX);
                _targetY = _anchorTop;
            }
            else
            {
                var glideY = SystemParameters.ClientAreaAnimation ? Math.Clamp(_smoothVelY * 0.055, -42.0, 42.0) : 0.0;
                var minY = _anchorWorkArea.Top + inset;
                var maxY = Math.Max(minY, _anchorWorkArea.Bottom - _winH - inset);
                _targetX = _anchorLeft;
                _targetY = Math.Clamp(_targetY + glideY, minY, maxY);
            }
            _adhesionTarget = 1.0;
            _wallAnchorTarget = 1.0;
            _wallTetherTarget = 1.0;
            _pullTarget = 0.0;
            _collapseTarget = 0.0;
            _scaleTargetX = 1.0;
            _scaleTargetY = 1.0;
            _shadowTarget = 0.0;
            _snapImpactPlayed = false;
            UpdateTransformOrigin(_anchorEdge, 1.0);
            PersistTargetPlacement(_targetX, _targetY, _winW, _anchorEdge);
            if (SystemParameters.ClientAreaAnimation)
            {
                EnsureRenderLoop();
            }
            else
            {
                ApplyResolvedPlacement(animate: false);
            }
        }
        else
        {
            BeginSnapSettle(persistAfter: true, animate: true);
        }

        if (IsMouseCaptured)
        {
            ReleaseMouseCapture();
        }
    }

    private void BeginSnapSettle(bool persistAfter, bool animate)
    {
        animate &= SystemParameters.ClientAreaAnimation;
        var (areas, primary) = GetWorkAreasInDips();
        var vertSize = ComputeWindowSize(horizontal: false);
        var horizSize = ComputeWindowSize(horizontal: true);
        var centerX = _winX + _winW / 2.0;
        var centerY = _winY + _winH / 2.0;
        var releasedFromFreeDrag = _motionMode == MotionMode.FreeDrag;

        var leadX = releasedFromFreeDrag && animate ? Math.Clamp(_smoothVelX * 0.065, -56.0, 56.0) : 0.0;
        var leadY = releasedFromFreeDrag && animate ? Math.Clamp(_smoothVelY * 0.065, -56.0, 56.0) : 0.0;
        var (left, top, edge, horizontal) = WindowPlacementHelper.SnapAfterDragOriented(
            (releasedFromFreeDrag ? _targetX + _winW / 2.0 : centerX) + leadX,
            (releasedFromFreeDrag ? _targetY + _winH / 2.0 : centerY) + leadY,
            vertSize.Width,
            vertSize.Height,
            horizSize.Width,
            horizSize.Height,
            _currentSettings.SnapToEdge,
            _isHorizontal,
            areas,
            primary);

        if (horizontal != _isHorizontal)
        {
            ApplyOrientation(horizontal, updateWindowBounds: false);
            _winX = centerX - _winW / 2.0;
            _winY = centerY - _winH / 2.0;
            _lastPxX = int.MinValue;
            ApplyWindowBoundsFast(_winX, _winY, _winW, _winH, includeSize: true);
        }

        _currentEdge = edge;
        if (edge != DockEdge.None)
        {
            _surfaceEdge = edge;
        }

        _previewEdge = edge;
        _targetX = left;
        _targetY = top;
        _scaleTargetX = 1.0;
        _scaleTargetY = 1.0;
        _pullTarget = 0.0;
        if (animate && edge != DockEdge.None && _collapse > 0.25)
        {
            // Fold any orb penetration past the docked window edge straight into wallAnchor so release never backs away.
            AbsorbWallOvershootIntoAnchor(edge, left, top);
        }

        var targetFaceGap = edge != DockEdge.None
            ? ComputeTargetFaceGap(_winX, _winY, _winW, _winH, left, top, edge)
            : double.PositiveInfinity;
        var waitForEdgeContact = animate && edge != DockEdge.None && _collapse > 0.25 && targetFaceGap > WallFlushToleranceDips;
        if (edge == DockEdge.None || !animate || (!waitForEdgeContact && _collapse <= 0.25))
        {
            ClearBridgeState(immediate: !animate || edge != DockEdge.None);
        }

        _collapseTarget = waitForEdgeContact ? 1.0 : 0.0;
        _adhesionTarget = edge == DockEdge.None ? 0.0 : (waitForEdgeContact ? 0.0 : 1.0);
        _allowWallClip = edge != DockEdge.None && !waitForEdgeContact;
        _wallAnchorTarget = edge == DockEdge.None ? 0.0 : (waitForEdgeContact ? _wallAnchor : 1.0);
        _wallTetherTarget = _allowWallClip ? 1.0 : 0.0;
        _shadowTarget = edge == DockEdge.None ? 0.70 : (waitForEdgeContact ? 0.92 : 0.0);
        _snapImpactPlayed = !waitForEdgeContact;
        if (waitForEdgeContact)
        {
            _wallGap = targetFaceGap;
        }

        if (!animate)
        {
            _motionMode = MotionMode.Idle;
            _winX = left;
            _winY = top;
            _winVelX = 0.0;
            _winVelY = 0.0;
            _adhesion = _adhesionTarget;
            _adhesionVel = 0.0;
            _wallAnchor = _wallAnchorTarget;
            _wallAnchorVel = 0.0;
            _wallTether = _wallTetherTarget;
            _detachElapsed = DetachFollowRampSeconds;
            _pullStretch = 0.0;
            _collapse = 0.0;
            _collapseVel = 0.0;
            _scaleX = _scaleY = 1.0;
            _scaleVelX = _scaleVelY = 0.0;
            _shadowElevation = _shadowTarget;
            UpdateTransformOrigin(edge, _wallAnchor);
            ApplyWindowBoundsFast(_winX, _winY, _winW, _winH, includeSize: false);
            PushSurfaceVisuals();
        }
        else
        {
            if (!waitForEdgeContact && edge != DockEdge.None && _collapse > 0.25)
            {
                CommitEdgeContact(edge, animate: true);
            }
            else
            {
                UpdateTransformOrigin(_surfaceEdge, _wallAnchor);
            }

            _motionMode = MotionMode.Settling;
            EnsureRenderLoop();
        }

        if (persistAfter)
        {
            PersistTargetPlacement(left, top, _winW, edge);
        }
    }

    private void PersistTargetPlacement(double left, double top, double width, DockEdge edge)
    {
        var snapshotSettings = _currentSettings with
        {
            WindowLeft = Math.Round(left, 1),
            WindowTop = Math.Round(top, 1),
            WindowWidth = Math.Round(width, 1),
            Topmost = _viewModel.IsTopmost,
            DockedEdge = edge,
            VisibleServices = _viewModel.VisibleServices.ToList()
        };
        _currentSettings = snapshotSettings;
        _saveSettings(snapshotSettings);
    }

    private void CommitEdgeContact(DockEdge edge, bool animate)
    {
        var priorBridge = _bridgeAmount;
        var windowInwardSpeed = edge switch
        {
            DockEdge.Left => Math.Max(0.0, -_winVelX),
            DockEdge.Right => Math.Max(0.0, _winVelX),
            DockEdge.Top => Math.Max(0.0, -_winVelY),
            DockEdge.Bottom => Math.Max(0.0, _winVelY),
            _ => 0.0
        };
        var faceInwardSpeed = Math.Clamp(windowInwardSpeed + Math.Max(0.0, _wallAnchorVel) * CurrentAnchorSpan(), 0.0, MaxNormalImpactSpeedDips);
        var impact = Math.Clamp(0.68 + faceInwardSpeed / 1250.0, 0.68, 1.42);
        var reboundSpeed = animate ? faceInwardSpeed * NormalReboundRatio : 0.0;

        _snapImpactPlayed = true;
        _allowWallClip = true;
        _wallAnchor = _wallAnchorTarget = 1.0;
        _wallAnchorVel = 0.0;
        _wallTether = _wallTetherTarget = 1.0;
        _flowStretch = 1.0;

        // Seat flush on the normal axis while keeping tangential glide and a small meniscus-tethered recoil.
        switch (edge)
        {
            case DockEdge.Left:
                _winX = _targetX;
                _winVelX = reboundSpeed;
                break;
            case DockEdge.Right:
                _winX = _targetX;
                _winVelX = -reboundSpeed;
                break;
            case DockEdge.Top:
                _winY = _targetY;
                _winVelY = reboundSpeed;
                break;
            case DockEdge.Bottom:
                _winY = _targetY;
                _winVelY = -reboundSpeed;
                break;
        }

        // Hand capillary bridge contact smoothly into adhesion and let bridgeAmount spring back to zero.
        if (_bridgeConnected || priorBridge > 0.05)
        {
            var clampedBridge = Math.Clamp(priorBridge, 0.0, 1.0);
            _adhesion = Math.Max(_adhesion, 0.22 + 0.58 * clampedBridge);
        }

        _bridgeConnected = false;
        _bridgeTarget = 0.0;
        _bridgeBulgeTarget = 0.0;
        TriggerEdgeExpandImpulse(edge, impact);
    }

    private void AbsorbWallOvershootIntoAnchor(DockEdge edge, double targetX, double targetY)
    {
        var signedGap = SignedDistanceToTargetWall(_winX, _winY, targetX, targetY, edge);
        if (signedGap >= 0.0 || _wallAnchor >= 1.0)
        {
            return;
        }

        var anchorSpan = CurrentAnchorSpan();
        if (anchorSpan <= 0.01)
        {
            return;
        }

        var absorb = Math.Min(-signedGap, anchorSpan * (1.0 - _wallAnchor));
        _wallAnchor = Math.Clamp(_wallAnchor + absorb / anchorSpan, 0.0, 1.0);
        _wallAnchorTarget = Math.Max(_wallAnchorTarget, _wallAnchor);
        switch (edge)
        {
            case DockEdge.Left:
                _winX += absorb;
                break;
            case DockEdge.Right:
                _winX -= absorb;
                break;
            case DockEdge.Top:
                _winY += absorb;
                break;
            case DockEdge.Bottom:
                _winY -= absorb;
                break;
        }
    }

    private double CurrentAnchorSpan()
    {
        var fullMinor = WindowPlacementHelper.DockCardWidth;
        var curMinor = Math.Max(32.0, fullMinor + (LiquidGlassSurface.OrbDiameter - fullMinor) * Math.Clamp(_collapse, -0.04, 1.04));
        return Math.Max(0.0, (fullMinor - curMinor) * 0.5);
    }

    private void TriggerEdgeExpandImpulse(DockEdge edge, double impactFactor = 1.0)
    {
        var k = Math.Clamp(impactFactor, 0.65, 1.42);
        _collapseTarget = 0.0;
        _adhesionTarget = 1.0;
        _shadowTarget = 0.0;
        _adhesionVel += 1.56 * k;
        _collapseVel -= 1.08 * k;
        UpdateTransformOrigin(edge, _wallAnchor);
        ApplyEdgePulse(edge, normalKick: -0.74 * k, tangentKick: 0.92 * k);
        TriggerShimmer();
    }

    private void ApplyEdgePulse(DockEdge edge, double normalKick, double tangentKick)
    {
        if (WindowPlacementHelper.IsHorizontalEdge(edge))
        {
            _scaleVelX += tangentKick;
            _scaleVelY += normalKick;
        }
        else
        {
            _scaleVelX += normalKick;
            _scaleVelY += tangentKick;
        }
    }

    private static double ComputeLocalBridgeShearTarget(DockEdge edge, double velX, double velY)
    {
        const double gain = 0.0085;
        return edge switch
        {
            DockEdge.Right or DockEdge.Left => Math.Clamp(-velY * gain, -6.8, 6.8),
            DockEdge.Bottom => Math.Clamp(velX * gain, -6.8, 6.8),
            DockEdge.Top => Math.Clamp(-velX * gain, -6.8, 6.8),
            _ => 0.0
        };
    }

    private static double LerpAngleDeg(double current, double target, double t)
    {
        var delta = ((target - current + 540.0) % 360.0) - 180.0;
        return current + delta * t;
    }

    private void TriggerShimmer()
    {
        _shimmerProgress = SystemParameters.ClientAreaAnimation ? 0.0 : -1.0;
    }

    private void UpdateSpecularFromWindowPoint(WpfPoint pt)
    {
        var margin = WindowPlacementHelper.ShadowMargin;
        var bodyW = Math.Max(1.0, _winW - margin * 2.0);
        var bodyH = Math.Max(1.0, _winH - margin * 2.0);
        _specTarget = new WpfPoint(
            Math.Clamp((pt.X - margin) / bodyW, 0.0, 1.0),
            Math.Clamp((pt.Y - margin) / bodyH, 0.0, 1.0));
    }

    private void UpdateTransformOrigin(DockEdge edge, double wallAnchor)
    {
        var a = edge == DockEdge.None || _winW <= 0 || _winH <= 0 ? 0.0 : Math.Clamp(wallAnchor, 0.0, 1.0);
        var nextCorner = a > 0.5
            ? edge switch
            {
                DockEdge.Right => new CornerRadius(26, 0, 0, 26),
                DockEdge.Left => new CornerRadius(0, 26, 26, 0),
                DockEdge.Top => new CornerRadius(0, 0, 26, 26),
                DockEdge.Bottom => new CornerRadius(26, 26, 0, 0),
                _ => new CornerRadius(29)
            }
            : new CornerRadius(29);
        if (HitBody.CornerRadius != nextCorner)
        {
            HitBody.CornerRadius = nextCorner;
        }

        var margin = WindowPlacementHelper.ShadowMargin;
        var targetOrigin = edge switch
        {
            DockEdge.Right when a > 0.0 => new WpfPoint(0.5 + ((_winW - margin) / _winW - 0.5) * a, 0.5),
            DockEdge.Left when a > 0.0 => new WpfPoint(0.5 + (margin / _winW - 0.5) * a, 0.5),
            DockEdge.Top when a > 0.0 => new WpfPoint(0.5, 0.5 + (margin / _winH - 0.5) * a),
            DockEdge.Bottom when a > 0.0 => new WpfPoint(0.5, 0.5 + ((_winH - margin) / _winH - 0.5) * a),
            _ => new WpfPoint(0.5, 0.5)
        };
        var current = GlassStage.RenderTransformOrigin;
        if (Math.Abs(current.X - targetOrigin.X) >= 0.0005 || Math.Abs(current.Y - targetOrigin.Y) >= 0.0005)
        {
            GlassStage.RenderTransformOrigin = targetOrigin;
        }
    }

    private void EnsureRenderLoop()
    {
        if (_renderHooked || !IsVisible)
        {
            return;
        }

        _renderHooked = true;
        _lastRenderTicks = Stopwatch.GetTimestamp();
        _lastRenderingTime = TimeSpan.MinValue;
        CompositionTarget.Rendering += OnCompositionRendering;
    }

    private void StopRenderLoop()
    {
        if (!_renderHooked)
        {
            return;
        }

        _renderHooked = false;
        _dragWorkAreas = null;
        _hasCachedTransform = false;
        CompositionTarget.Rendering -= OnCompositionRendering;
    }

    private void OnCompositionRendering(object? sender, EventArgs e)
    {
        // Deduplicate duplicate Rendering ticks fired for the same compositor frame timestamp.
        if (e is RenderingEventArgs args)
        {
            if (args.RenderingTime == _lastRenderingTime)
            {
                return;
            }

            _lastRenderingTime = args.RenderingTime;
        }

        var now = Stopwatch.GetTimestamp();
        var dt = (now - _lastRenderTicks) / (double)Stopwatch.Frequency;
        _lastRenderTicks = now;
        dt = Math.Clamp(dt, 1.0 / 240.0, 1.0 / 30.0);

        var animate = SystemParameters.ClientAreaAnimation;
        var wallAnchorStepped = false;
        if (_motionMode is MotionMode.Peeling or MotionMode.FreeDrag)
        {
            var cursorDip = GetCursorDip();
            UpdateDragTargets(cursorDip);
            double followRate;
            if (_motionMode == MotionMode.Peeling)
            {
                followRate = 34.0;
            }
            else if (!animate)
            {
                _detachElapsed = DetachFollowRampSeconds;
                followRate = FreeDragFollowRate;
            }
            else
            {
                _detachElapsed = Math.Min(DetachFollowRampSeconds, _detachElapsed + dt);
                var rampT = _detachElapsed / DetachFollowRampSeconds;
                followRate = DetachInitialFollowRate + (FreeDragFollowRate - DetachInitialFollowRate) * (rampT * rampT);
            }

            var alpha = animate ? 1.0 - Math.Exp(-followRate * dt) : 1.0;
            var prevX = _winX;
            var prevY = _winY;
            _winX += (_targetX - _winX) * alpha;
            _winY += (_targetY - _winY) * alpha;

            var instVelX = (_winX - prevX) / dt;
            var instVelY = (_winY - prevY) / dt;
            var velAlpha = 1.0 - Math.Exp(-14.0 * dt);
            _smoothVelX += (instVelX - _smoothVelX) * velAlpha;
            _smoothVelY += (instVelY - _smoothVelY) * velAlpha;
            _winVelX = _smoothVelX;
            _winVelY = _smoothVelY;

            if (_motionMode == MotionMode.FreeDrag)
            {
                // Directional area-preserving droplet elongation aligned to actual cursor velocity vector.
                _scaleTargetX = 1.0;
                _scaleTargetY = 1.0;
                var speed = Math.Sqrt(_smoothVelX * _smoothVelX + _smoothVelY * _smoothVelY);
                var targetStretch = 1.0 + Math.Clamp((speed - 60.0) / 24000.0, 0.0, 0.068);
                _flowStretch += (targetStretch - _flowStretch) * (1.0 - Math.Exp(-18.0 * dt));
                if (speed > 45.0)
                {
                    var targetAngle = Math.Atan2(_smoothVelY, _smoothVelX) * (180.0 / Math.PI);
                    _flowAngleDeg = _flowStretch < 1.004
                        ? targetAngle
                        : LerpAngleDeg(_flowAngleDeg, targetAngle, 1.0 - Math.Exp(-22.0 * dt));
                }

                var sx = Math.Clamp(0.5 - _smoothVelX / 2200.0, 0.14, 0.86);
                var sy = Math.Clamp(0.5 - _smoothVelY / 2200.0, 0.14, 0.86);
                _specTarget = new WpfPoint(sx, sy);
                _wallGap = ComputeRealOrbWallGap(_winX, _winY, _winW, _winH, _bridgeEdge);
                var shearTarget = _bridgeEdge != DockEdge.None && (_bridgeConnected || _bridgeBulgeTarget > 0.12)
                    ? ComputeLocalBridgeShearTarget(_bridgeEdge, _smoothVelX, _smoothVelY)
                    : 0.0;
                _bridgeShear += (shearTarget - _bridgeShear) * (1.0 - Math.Exp(-14.0 * dt));
            }
            else
            {
                _flowStretch += (1.0 - _flowStretch) * (1.0 - Math.Exp(-18.0 * dt));
                _bridgeShear += -_bridgeShear * (1.0 - Math.Exp(-16.0 * dt));
                UpdateSpecularFromWindowPoint(new WpfPoint(cursorDip.X - _winX, cursorDip.Y - _winY));
            }

            ApplyWindowBoundsFast(_winX, _winY, _winW, _winH, includeSize: false);
        }
        else if (_motionMode == MotionMode.Settling)
        {
            var isHorizTarget = WindowPlacementHelper.IsHorizontalEdge(_currentEdge);
            var normalStiff = 370.0;
            var normalDamp = 32.0;
            var tangentStiff = _currentEdge == DockEdge.None ? 350.0 : 255.0;
            var tangentDamp = _currentEdge == DockEdge.None ? 31.0 : 27.5;
            StepSpring(ref _winX, ref _winVelX, _targetX, isHorizTarget ? tangentStiff : normalStiff, isHorizTarget ? tangentDamp : normalDamp, dt);
            StepSpring(ref _winY, ref _winVelY, _targetY, isHorizTarget ? normalStiff : tangentStiff, isHorizTarget ? normalDamp : tangentDamp, dt);

            var speed = Math.Sqrt(_winVelX * _winVelX + _winVelY * _winVelY);
            var targetStretch = _collapse > 0.7 ? 1.0 + Math.Clamp((speed - 80.0) / 21000.0, 0.0, 0.068) : 1.0;
            _flowStretch += (targetStretch - _flowStretch) * (1.0 - Math.Exp(-18.0 * dt));
            if (speed > 45.0 && _collapse > 0.7)
            {
                var targetAngle = Math.Atan2(_winVelY, _winVelX) * (180.0 / Math.PI);
                _flowAngleDeg = _flowStretch < 1.004
                    ? targetAngle
                    : LerpAngleDeg(_flowAngleDeg, targetAngle, 1.0 - Math.Exp(-22.0 * dt));
            }

            var signedGap = SignedDistanceToTargetWall(_winX, _winY, _targetX, _targetY, _currentEdge);
            if (!_snapImpactPlayed && _currentEdge != DockEdge.None && _collapse > 0.25)
            {
                AbsorbWallOvershootIntoAnchor(_currentEdge, _targetX, _targetY);
                signedGap = SignedDistanceToTargetWall(_winX, _winY, _targetX, _targetY, _currentEdge);
                var rampT = 1.0 - Math.Clamp(signedGap / WallAnchorRampGapDips, 0.0, 1.0);
                var targetAnchor = rampT * rampT * (3.0 - 2.0 * rampT);
                _wallAnchorTarget = Math.Max(_wallAnchor, targetAnchor);
                StepWallAnchor(dt, animate, stiffness: 620.0, damping: 42.0);
                wallAnchorStepped = true;
            }
            else if (_snapImpactPlayed && _currentEdge != DockEdge.None && signedGap < 0.0)
            {
                if (isHorizTarget)
                {
                    _winY = _targetY;
                    _winVelY = 0.0;
                }
                else
                {
                    _winX = _targetX;
                    _winVelX = 0.0;
                }

                signedGap = 0.0;
            }

            var targetFaceGap = _currentEdge != DockEdge.None
                ? ComputeTargetFaceGap(_winX, _winY, _winW, _winH, _targetX, _targetY, _currentEdge)
                : double.PositiveInfinity;
            var contactGap = _collapse > 0.25 ? targetFaceGap : Math.Abs(signedGap);
            var remX = _targetX - _winX;
            var remY = _targetY - _winY;
            var remDist = Math.Sqrt(remX * remX + remY * remY);

            if (!_snapImpactPlayed && _currentEdge != DockEdge.None && _collapse > 0.7)
            {
                _bridgeEdge = _currentEdge;
                _wallGap = targetFaceGap;
                if (_wallGap <= BridgeAttachGapDips && !_bridgeConnected)
                {
                    _bridgeConnected = true;
                    _bridgeTarget = 1.0;
                    _bridgeVel = 7.8;
                    _bridgeBulgeTarget = 1.0;
                }
                else if (!_bridgeConnected && _wallGap <= BulgeStartGapDips)
                {
                    _bridgeBulgeTarget = 1.0 - Math.Clamp((_wallGap - BridgeAttachGapDips) / (BulgeStartGapDips - BridgeAttachGapDips), 0.0, 1.0);
                }

                var shearTarget = ComputeLocalBridgeShearTarget(_currentEdge, _winVelX, _winVelY) * 0.7;
                _bridgeShear += (shearTarget - _bridgeShear) * (1.0 - Math.Exp(-14.0 * dt));
            }
            else
            {
                _bridgeShear += -_bridgeShear * (1.0 - Math.Exp(-18.0 * dt));
            }

            if (!_snapImpactPlayed && _currentEdge != DockEdge.None && contactGap <= WallFlushToleranceDips)
            {
                CommitEdgeContact(_currentEdge, animate);
                remX = _targetX - _winX;
                remY = _targetY - _winY;
                remDist = Math.Sqrt(remX * remX + remY * remY);
            }
            else if (_currentEdge != DockEdge.None && !_allowWallClip && contactGap <= WallFlushToleranceDips)
            {
                _allowWallClip = true;
                _wallAnchorTarget = 1.0;
                _wallTetherTarget = 1.0;
            }

            ApplyWindowBoundsFast(_winX, _winY, _winW, _winH, includeSize: false);

            if ((_currentEdge == DockEdge.None || _snapImpactPlayed)
                && remDist < 0.25 && Math.Abs(_winVelX) < 3.0 && Math.Abs(_winVelY) < 3.0)
            {
                _winX = _targetX;
                _winY = _targetY;
                _winVelX = 0;
                _winVelY = 0;
                _allowWallClip = _currentEdge != DockEdge.None;
                _collapseTarget = 0.0;
                _adhesionTarget = _currentEdge == DockEdge.None ? 0.0 : 1.0;
                _wallAnchorTarget = _currentEdge == DockEdge.None ? 0.0 : 1.0;
                _wallTetherTarget = _currentEdge == DockEdge.None ? 0.0 : 1.0;
                _shadowTarget = _currentEdge == DockEdge.None ? 0.70 : 0.0;
                UpdateTransformOrigin(_surfaceEdge, _wallAnchor);
                _motionMode = MotionMode.Idle;
                ApplyWindowBoundsFast(_winX, _winY, _winW, _winH, includeSize: false);
            }
        }
        else
        {
            _scaleTargetX = 1.0;
            _scaleTargetY = 1.0;
            _flowStretch += (1.0 - _flowStretch) * (1.0 - Math.Exp(-18.0 * dt));
            _bridgeShear += -_bridgeShear * (1.0 - Math.Exp(-18.0 * dt));
        }

        // Tight, composed springs for meniscus adhesion, wall anchoring, peel pull, orb condense/expand, and bounce.
        if (!wallAnchorStepped)
        {
            StepWallAnchor(dt, animate, stiffness: 340.0, damping: 28.0);
        }

        if (!animate)
        {
            _wallTether = _wallTetherTarget;
        }
        else if (_wallTether > _wallTetherTarget)
        {
            _wallTether = Math.Max(_wallTetherTarget, _wallTether - dt / DetachTetherDurationSeconds);
        }
        else if (_wallTether < _wallTetherTarget)
        {
            _wallTether = Math.Min(_wallTetherTarget, _wallTether + dt / DetachTetherDurationSeconds);
        }

        var adhesionStiff = _adhesionTarget <= 0.0 && !_allowWallClip ? 390.0 : 320.0;
        var adhesionDamp = _adhesionTarget <= 0.0 && !_allowWallClip ? 28.5 : 27.0;
        StepSpring(ref _adhesion, ref _adhesionVel, _adhesionTarget, adhesionStiff, adhesionDamp, dt);
        _adhesion = Math.Clamp(_adhesion, 0.0, 1.05);
        StepSpring(ref _pullStretch, ref _pullVel, _pullTarget, stiffness: 410.0, damping: 31.5, dt);
        _pullStretch = Math.Clamp(_pullStretch, 0.0, 8.5);
        var collapseStiff = _collapseTarget > 0.5 ? 310.0 : 280.0;
        var collapseDamp = _collapseTarget > 0.5 ? 25.5 : 23.5;
        StepSpring(ref _collapse, ref _collapseVel, _collapseTarget, collapseStiff, collapseDamp, dt);
        _collapse = Math.Clamp(_collapse, -0.05, 1.06);
        StepSpring(ref _scaleX, ref _scaleVelX, _scaleTargetX, stiffness: 280.0, damping: 22.5, dt);
        StepSpring(ref _scaleY, ref _scaleVelY, _scaleTargetY, stiffness: 280.0, damping: 22.5, dt);

        var envAlpha = 1.0 - Math.Exp(-12.0 * dt);
        _shadowElevation += (_shadowTarget - _shadowElevation) * envAlpha;
        StepSpring(ref _bridgeAmount, ref _bridgeVel, _bridgeTarget, stiffness: 460.0, damping: 28.0, dt);
        _bridgeAmount = Math.Clamp(_bridgeAmount, 0.0, 1.08);
        _bridgeBulge += (_bridgeBulgeTarget - _bridgeBulge) * (1.0 - Math.Exp(-20.0 * dt));
        if (_bridgeAmount < 0.008 && _bridgeTarget <= 0.0 && _bridgeBulge < 0.008 && _bridgeBulgeTarget <= 0.0)
        {
            ClearBridgeState(immediate: true);
        }

        var wantSpecular = (_isHovered || _motionMode != MotionMode.Idle) ? (_motionMode == MotionMode.FreeDrag ? 0.92 : 0.80) : 0.0;
        _specIntensity += (wantSpecular - _specIntensity) * (1.0 - Math.Exp(-11.0 * dt));
        var specFollow = 1.0 - Math.Exp(-16.0 * dt);
        _specPos = new WpfPoint(
            _specPos.X + (_specTarget.X - _specPos.X) * specFollow,
            _specPos.Y + (_specTarget.Y - _specPos.Y) * specFollow);

        var wantBreath = SystemParameters.ClientAreaAnimation
            ? (_motionMode != MotionMode.Idle ? 1.0 : (_isHovered && _currentEdge != DockEdge.None ? 0.52 : 0.0))
            : 0.0;
        _breath += (wantBreath - _breath) * (1.0 - Math.Exp(-5.5 * dt));
        if (_breath > 0.01 || _motionMode != MotionMode.Idle)
        {
            var phaseRate = _motionMode == MotionMode.Peeling ? 3.8 : (_motionMode != MotionMode.Idle ? 2.1 : 1.15);
            _flowPhase += dt * phaseRate;
        }

        if (_shimmerProgress >= 0.0)
        {
            _shimmerProgress += dt / 0.44;
            if (_shimmerProgress > 1.0)
            {
                _shimmerProgress = -1.0;
            }
        }

        PushSurfaceVisuals();

        var settled = _motionMode == MotionMode.Idle
            && _shimmerProgress < 0.0
            && Math.Abs(_specIntensity - wantSpecular) < 0.008
            && Math.Abs(_specPos.X - _specTarget.X) < 0.002 && Math.Abs(_specPos.Y - _specTarget.Y) < 0.002
            && _breath < 0.008
            && Math.Abs(_adhesion - _adhesionTarget) < 0.002 && Math.Abs(_adhesionVel) < 0.02
            && Math.Abs(_wallAnchor - _wallAnchorTarget) < 0.002 && Math.Abs(_wallAnchorVel) < 0.02
            && Math.Abs(_wallTether - _wallTetherTarget) < 0.002
            && Math.Abs(_pullStretch - _pullTarget) < 0.04 && Math.Abs(_pullVel) < 0.4
            && Math.Abs(_collapse - _collapseTarget) < 0.002 && Math.Abs(_collapseVel) < 0.02
            && Math.Abs(_scaleX - 1.0) < 0.001 && Math.Abs(_scaleVelX) < 0.015
            && Math.Abs(_scaleY - 1.0) < 0.001 && Math.Abs(_scaleVelY) < 0.015
            && Math.Abs(_flowStretch - 1.0) < 0.001
            && _bridgeAmount < 0.008 && _bridgeBulge < 0.008 && Math.Abs(_bridgeShear) < 0.05
            && Math.Abs(_shadowElevation - _shadowTarget) < 0.008;

        if (settled)
        {
            _adhesion = _adhesionTarget;
            _wallAnchor = _wallAnchorTarget;
            _wallAnchorVel = 0.0;
            _wallTether = _wallTetherTarget;
            _pullStretch = _pullTarget;
            _collapse = _collapseTarget;
            _scaleX = _scaleY = 1.0;
            _flowStretch = 1.0;
            ClearBridgeState(immediate: true);
            _shadowElevation = _shadowTarget;
            _specIntensity = wantSpecular;
            _specPos = _specTarget;
            _breath = 0.0;
            if (_currentEdge == DockEdge.None)
            {
                _surfaceEdge = DockEdge.None;
            }

            PushSurfaceVisuals();
            StopRenderLoop();
        }
    }

    private void PushSurfaceVisuals()
    {
        var sx = Math.Clamp(_scaleX, 0.80, 1.20);
        var sy = Math.Clamp(_scaleY, 0.80, 1.20);
        if (Math.Abs(GlassScale.ScaleX - sx) >= 0.0005)
        {
            GlassScale.ScaleX = sx;
        }

        if (Math.Abs(GlassScale.ScaleY - sy) >= 0.0005)
        {
            GlassScale.ScaleY = sy;
        }

        UpdateTransformOrigin(_surfaceEdge, _wallAnchor);
        var morphRect = LiquidGlassSurface.ComputeMorphBodyRect(_winW, _winH, _surfaceEdge, _adhesion, _collapse, _wallAnchor);
        var effectivePull = _pullStretch;
        if (_allowWallClip)
        {
            var outwardGap = _motionMode switch
            {
                MotionMode.Settling when _currentEdge != DockEdge.None => SignedDistanceToTargetWall(_winX, _winY, _targetX, _targetY, _currentEdge),
                MotionMode.Peeling when _anchorEdge != DockEdge.None => SignedDistanceToTargetWall(_winX, _winY, _anchorLeft, _anchorTop, _anchorEdge),
                _ => 0.0
            };
            if (outwardGap > 0.0)
            {
                effectivePull = Math.Max(effectivePull, Math.Clamp(outwardGap, 0.0, 8.5));
            }
        }
        var cClamped = Math.Clamp(_collapse, 0.0, 1.0);
        var condensing = _collapseTarget > 0.5;
        var discFade = condensing
            ? 1.0 - Math.Clamp(cClamped / 0.42, 0.0, 1.0)
            : Math.Clamp((0.48 - cClamped) / 0.48, 0.0, 1.0);
        var discOpacity = discFade <= 0.0 ? 0.0 : (condensing ? Math.Pow(discFade, 1.25) : discFade * discFade * (3.0 - 2.0 * discFade));
        var discScale = 1.0 - (condensing ? 0.40 : 0.30) * cClamped;
        var emergeOffset = _allowWallClip ? (1.0 - discOpacity) * 4.2 * Math.Clamp(cClamped * 2.0, 0.0, 1.0) : 0.0;
        var emergeX = _surfaceEdge switch { DockEdge.Right => emergeOffset, DockEdge.Left => -emergeOffset, _ => 0.0 };
        var emergeY = _surfaceEdge switch { DockEdge.Bottom => emergeOffset, DockEdge.Top => -emergeOffset, _ => 0.0 };

        DiscHost.Opacity = discOpacity;
        DiscHost.IsHitTestVisible = discOpacity > 0.35;
        DiscHostScale.ScaleX = discScale;
        DiscHostScale.ScaleY = discScale;
        DiscHostTranslate.X = (morphRect.Left + morphRect.Width / 2.0) - _winW / 2.0 + emergeX;
        DiscHostTranslate.Y = (morphRect.Top + morphRect.Height / 2.0) - _winH / 2.0 + emergeY;

        GlassSurface.UpdateVisualState(
            _surfaceEdge,
            _allowWallClip,
            _wallAnchor,
            _wallTether,
            _bridgeEdge,
            _bridgeAmount,
            _bridgeBulge,
            _bridgeShear,
            _wallGap,
            _adhesion,
            effectivePull,
            _collapse,
            _flowAngleDeg,
            _flowStretch,
            _flowPhase,
            _breath,
            _shadowElevation,
            _specPos,
            _specIntensity,
            _shimmerProgress);
    }

    private double ComputeRealOrbWallGap(double winX, double winY, double winW, double winH, DockEdge edge)
    {
        if (edge == DockEdge.None)
        {
            return double.PositiveInfinity;
        }

        if (_dragWorkAreas is null)
        {
            RefreshCachedDpiAndWorkAreas();
        }

        var body = LiquidGlassSurface.ComputeMorphBodyRect(winW, winH, _surfaceEdge, _adhesion, _collapse, _wallAnchor);
        var cx = winX + body.Left + body.Width / 2.0;
        var cy = winY + body.Top + body.Height / 2.0;
        var host = FindWorkArea(cx, cy, _dragWorkAreas!, _dragPrimaryWorkArea);
        var r = Math.Min(body.Width, body.Height) / 2.0;
        return edge switch
        {
            DockEdge.Left => Math.Max(0.0, (cx - r) - host.Left),
            DockEdge.Right => Math.Max(0.0, host.Right - (cx + r)),
            DockEdge.Top => Math.Max(0.0, (cy - r) - host.Top),
            DockEdge.Bottom => Math.Max(0.0, host.Bottom - (cy + r)),
            _ => double.PositiveInfinity
        };
    }

    private double ComputeTargetFaceGap(double winX, double winY, double winW, double winH, double targetX, double targetY, DockEdge edge)
    {
        if (edge == DockEdge.None)
        {
            return double.PositiveInfinity;
        }

        var margin = WindowPlacementHelper.ShadowMargin;
        var body = LiquidGlassSurface.ComputeMorphBodyRect(winW, winH, edge, _adhesion, _collapse, _wallAnchor);
        return edge switch
        {
            DockEdge.Left => Math.Max(0.0, (winX + body.Left) - (targetX + margin)),
            DockEdge.Right => Math.Max(0.0, (targetX + winW - margin) - (winX + body.Right)),
            DockEdge.Top => Math.Max(0.0, (winY + body.Top) - (targetY + margin)),
            DockEdge.Bottom => Math.Max(0.0, (targetY + winH - margin) - (winY + body.Bottom)),
            _ => double.PositiveInfinity
        };
    }

    private void StepWallAnchor(double dt, bool animate, double stiffness, double damping)
    {
        if (!animate)
        {
            _wallAnchor = _wallAnchorTarget;
            _wallAnchorVel = 0.0;
            return;
        }

        StepSpring(ref _wallAnchor, ref _wallAnchorVel, _wallAnchorTarget, stiffness, damping, dt);
        _wallAnchor = Math.Clamp(_wallAnchor, 0.0, 1.0);
        if ((_wallAnchor <= 0.0 && _wallAnchorVel < 0.0) || (_wallAnchor >= 1.0 && _wallAnchorVel > 0.0))
        {
            _wallAnchorVel = 0.0;
        }
    }

    private static double SignedDistanceToTargetWall(double winX, double winY, double targetX, double targetY, DockEdge edge) => edge switch
    {
        DockEdge.Left => winX - targetX,
        DockEdge.Right => targetX - winX,
        DockEdge.Top => winY - targetY,
        DockEdge.Bottom => targetY - winY,
        _ => double.PositiveInfinity
    };

    private static void StepSpring(ref double value, ref double velocity, double target, double stiffness, double damping, double dt)
    {
        var steps = dt > (1.0 / 120.0) ? 2 : 1;
        var h = dt / steps;
        for (var i = 0; i < steps; i++)
        {
            var force = (target - value) * stiffness - velocity * damping;
            velocity += force * h;
            value += velocity * h;
        }
    }

    private void ApplyWindowBoundsFast(double leftDip, double topDip, double widthDip, double heightDip, bool includeSize)
    {
        if (_hwnd == nint.Zero)
        {
            if (includeSize)
            {
                Width = widthDip;
                Height = heightDip;
            }

            Left = leftDip;
            Top = topDip;
            return;
        }

        Matrix toDevice;
        if (_hasCachedTransform)
        {
            toDevice = _cachedToDevice;
        }
        else if (PresentationSource.FromVisual(this)?.CompositionTarget is { } ct)
        {
            toDevice = ct.TransformToDevice;
        }
        else
        {
            if (includeSize)
            {
                Width = widthDip;
                Height = heightDip;
            }

            Left = leftDip;
            Top = topDip;
            return;
        }

        var topLeftPx = toDevice.Transform(new WpfPoint(leftDip, topDip));
        var pxX = (int)Math.Round(topLeftPx.X);
        var pxY = (int)Math.Round(topLeftPx.Y);
        var pxW = _lastPxW;
        var pxH = _lastPxH;
        if (includeSize)
        {
            var sizePx = toDevice.Transform(new WpfPoint(widthDip, heightDip));
            pxW = (int)Math.Round(sizePx.X);
            pxH = (int)Math.Round(sizePx.Y);
        }

        if (!includeSize && pxX == _lastPxX && pxY == _lastPxY)
        {
            return;
        }

        _lastPxX = pxX;
        _lastPxY = pxY;
        _lastPxW = pxW;
        _lastPxH = pxH;

        var flags = SwpNoZOrder | SwpNoActivate | SwpNoOwnerZOrder;
        if (!includeSize)
        {
            flags |= SwpNoSize | SwpNoSendChanging;
        }

        SetWindowPos(_hwnd, nint.Zero, pxX, pxY, pxW, pxH, flags);
        if (includeSize)
        {
            Width = widthDip;
            Height = heightDip;
        }
    }

    private WpfPoint GetCursorDip()
    {
        if (!GetCursorPos(out var pt))
        {
            return new WpfPoint(Left, Top);
        }

        if (_hasCachedTransform)
        {
            return _cachedFromDevice.Transform(new WpfPoint(pt.X, pt.Y));
        }

        var source = PresentationSource.FromVisual(this);
        if (source?.CompositionTarget is { } ct)
        {
            return ct.TransformFromDevice.Transform(new WpfPoint(pt.X, pt.Y));
        }

        var dpi = VisualTreeHelper.GetDpi(this);
        return new WpfPoint(pt.X / dpi.DpiScaleX, pt.Y / dpi.DpiScaleY);
    }

    private void DiscButton_Click(object sender, RoutedEventArgs e)
    {
        if (_didDrag)
        {
            _didDrag = false;
            return;
        }

        if (sender is not FrameworkElement element || element.Tag is not RingDiscViewModel disc)
        {
            return;
        }

        OrderPopup.IsOpen = false;
        if (DetailPopup.IsOpen && ReferenceEquals(DetailPopup.PlacementTarget, element))
        {
            DetailPopup.IsOpen = false;
            return;
        }

        ConfigurePopupPlacement(DetailPopup, element);

        var wasOpen = DetailPopup.IsOpen;
        var prevCenter = _lastPopupTargetCenter;
        var nextCenter = element.TranslatePoint(new WpfPoint(element.ActualWidth / 2.0, element.ActualHeight / 2.0), this);
        _lastPopupTargetCenter = nextCenter;

        _viewModel.SelectDetail(disc);
        if (wasOpen)
        {
            var switchDirX = prevCenter.HasValue ? Math.Sign(nextCenter.X - prevCenter.Value.X) : 0;
            var switchDirY = prevCenter.HasValue ? Math.Sign(nextCenter.Y - prevCenter.Value.Y) : 0;
            PlayPopupEntrance(isSwitch: true, switchDirX, switchDirY);
        }
        else
        {
            DetailPopup.IsOpen = true;
        }
    }

    private void DetailPopup_Closed(object? sender, EventArgs e)
    {
        if (DetailPopup.IsOpen)
        {
            return;
        }

        ResetCopyAgyInstallFeedback();
        _lastPopupTargetCenter = null;
        DetailPopup.PlacementTarget = null;
        _viewModel.SelectDetail(null);
    }

    private void DetailPopup_Opened(object? sender, EventArgs e)
    {
        PlayPopupEntrance(isSwitch: false, switchDirX: 0, switchDirY: 0);
    }

    private void ConfigurePopupPlacement(Popup popup, UIElement target)
    {
        var placement = ResolvePopupPlacement();
        popup.Placement = placement;
        popup.HorizontalOffset = placement switch
        {
            PlacementMode.Right => 10,
            PlacementMode.Left => -10,
            _ => 0
        };
        popup.VerticalOffset = placement switch
        {
            PlacementMode.Bottom => 10,
            PlacementMode.Top => -10,
            _ => 0
        };
        popup.PlacementTarget = target;
    }

    public void OpenOrderPopup()
    {
        DetailPopup.IsOpen = false;
        ConfigurePopupPlacement(OrderPopup, HitBody);
        if (IsVisible)
        {
            Activate();
        }

        OrderPopup.IsOpen = true;
    }

    private void OrderPopup_Opened(object? sender, EventArgs e)
    {
        PlayCardEntrance(OrderCard, OrderPopupScale, OrderPopupTranslate, OrderPopup.Placement, isSwitch: false, switchDirX: 0, switchDirY: 0);
        OrderCard.Focus();
    }

    private void OrderPopup_Closed(object? sender, EventArgs e)
    {
        EndOrderRowDrag(animateSettle: false, releaseCapture: true);
        OrderPopup.PlacementTarget = null;
    }

    private void OrderCloseButton_Click(object sender, RoutedEventArgs e) => OrderPopup.IsOpen = false;

    private void OrderListHost_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        var item = FindOrderItemFromSource(e.OriginalSource as DependencyObject);
        if (item is null)
        {
            return;
        }

        var pointerY = e.GetPosition(OrderItemsControl).Y;
        if (!BeginOrderDrag(item.Service, pointerY))
        {
            return;
        }

        OrderListHost.CaptureMouse();
        e.Handled = true;
    }

    private void OrderListHost_PreviewMouseMove(object sender, WpfMouseEventArgs e)
    {
        if (!_draggingOrderService.HasValue)
        {
            return;
        }

        if (e.LeftButton != MouseButtonState.Pressed)
        {
            EndOrderRowDrag(animateSettle: true, releaseCapture: true);
            return;
        }

        UpdateOrderDrag(e.GetPosition(OrderItemsControl).Y);
    }

    private void OrderListHost_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        if (_draggingOrderService.HasValue)
        {
            EndOrderRowDrag(animateSettle: true, releaseCapture: true);
            e.Handled = true;
        }
    }

    private void OrderListHost_LostMouseCapture(object sender, WpfMouseEventArgs e)
    {
        if (_draggingOrderService.HasValue)
        {
            EndOrderRowDrag(animateSettle: true, releaseCapture: false);
        }
    }

    internal bool BeginOrderDrag(ServiceId service, double pointerY)
    {
        var count = OrderItemsControl.Items.Count;
        var currentIndex = IndexOfOrderService(service);
        if (count < 2 || currentIndex < 0)
        {
            return false;
        }

        var slotTops = new double[count];
        double rowHeight = 0;
        for (var i = 0; i < count; i++)
        {
            if (OrderItemsControl.ItemContainerGenerator.ContainerFromIndex(i) is not FrameworkElement container)
            {
                return false;
            }

            slotTops[i] = container.TranslatePoint(new WpfPoint(0, 0), OrderItemsControl).Y;
            if (i == currentIndex)
            {
                rowHeight = container.ActualHeight;
            }
        }

        var stride = slotTops[1] - slotTops[0];
        if (stride <= 0 || rowHeight <= 0)
        {
            return false;
        }

        _draggingOrderService = service;
        _dragOrderStartY = pointerY;
        _dragOrderSlotTops = slotTops;
        _dragOrderRowStride = stride;
        _dragOrderGrabOffsetY = pointerY - slotTops[currentIndex];
        _dragOrderOffsetY = 0;
        _isDraggingOrderRow = false;
        return true;
    }

    internal void UpdateOrderDrag(double pointerY)
    {
        if (_draggingOrderService is not { } dragging || _dragOrderSlotTops.Length < 2 || _dragOrderRowStride <= 0)
        {
            return;
        }

        if (!_isDraggingOrderRow)
        {
            if (Math.Abs(pointerY - _dragOrderStartY) < 3.0)
            {
                return;
            }

            _isDraggingOrderRow = true;
            OrderListHost.Cursor = System.Windows.Input.Cursors.SizeNS;
            SetDraggingOrderRowVisual(dragging);
        }

        var currentIndex = IndexOfOrderService(dragging);
        if (currentIndex < 0 || currentIndex >= _dragOrderSlotTops.Length)
        {
            return;
        }

        var maxTop = Math.Max(0.0, _dragOrderSlotTops[^1]);
        var desiredTop = Math.Clamp(pointerY - _dragOrderGrabOffsetY, -4.0, maxTop + 4.0);
        var targetIndex = Math.Clamp((int)Math.Round(desiredTop / _dragOrderRowStride), 0, _dragOrderSlotTops.Length - 1);

        if (targetIndex != currentIndex)
        {
            var previousTops = new Dictionary<ServiceId, double>(_viewModel.ServiceOrder.Count);
            for (var i = 0; i < _viewModel.ServiceOrder.Count && i < _dragOrderSlotTops.Length; i++)
            {
                previousTops[_viewModel.ServiceOrder[i]] = _dragOrderSlotTops[i];
            }

            MoveServiceToIndex(dragging, targetIndex);
            OrderItemsControl.UpdateLayout();
            currentIndex = IndexOfOrderService(dragging);

            if (SystemParameters.ClientAreaAnimation)
            {
                var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
                var duration = TimeSpan.FromMilliseconds(155);
                for (var i = 0; i < _viewModel.ServiceOrder.Count && i < _dragOrderSlotTops.Length; i++)
                {
                    var sibling = _viewModel.ServiceOrder[i];
                    if (sibling == dragging || !previousTops.TryGetValue(sibling, out var oldTop))
                    {
                        continue;
                    }

                    var deltaY = oldTop - _dragOrderSlotTops[i];
                    if (Math.Abs(deltaY) > 0.5 && TryGetOrderRowTransforms(i, out _, out var siblingTranslate))
                    {
                        siblingTranslate.BeginAnimation(TranslateTransform.YProperty, null);
                        siblingTranslate.Y = 0;
                        siblingTranslate.BeginAnimation(
                            TranslateTransform.YProperty,
                            new DoubleAnimation(deltaY, 0.0, duration) { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
                    }
                }
            }
        }

        if (currentIndex >= 0 && currentIndex < _dragOrderSlotTops.Length)
        {
            _dragOrderOffsetY = desiredTop - _dragOrderSlotTops[currentIndex];
            if (TryGetOrderRowTransforms(currentIndex, out var scale, out var translate))
            {
                scale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
                scale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
                translate.BeginAnimation(TranslateTransform.YProperty, null);
                scale.ScaleX = 1.028;
                scale.ScaleY = 1.028;
                translate.Y = _dragOrderOffsetY;
            }
        }
    }

    internal void EndOrderRowDrag(bool animateSettle, bool releaseCapture)
    {
        var dragging = _draggingOrderService;
        var wasDragging = _isDraggingOrderRow;
        var lastOffsetY = _dragOrderOffsetY;

        _draggingOrderService = null;
        _isDraggingOrderRow = false;
        _dragOrderOffsetY = 0;
        _dragOrderSlotTops = [];
        OrderListHost.Cursor = null;
        SetDraggingOrderRowVisual(null);

        if (dragging is { } released && wasDragging)
        {
            var releasedIndex = IndexOfOrderService(released);
            if (releasedIndex >= 0 && TryGetOrderRowTransforms(releasedIndex, out var scale, out var translate))
            {
                scale.ScaleX = 1.0;
                scale.ScaleY = 1.0;
                translate.Y = 0.0;
                if (animateSettle && SystemParameters.ClientAreaAnimation)
                {
                    var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
                    var duration = TimeSpan.FromMilliseconds(145);
                    scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(1.028, 1.0, duration) { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
                    scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(1.028, 1.0, duration) { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
                    if (Math.Abs(lastOffsetY) > 0.5)
                    {
                        translate.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(lastOffsetY, 0.0, duration) { EasingFunction = ease, FillBehavior = FillBehavior.Stop });
                    }
                }
            }
        }

        if (releaseCapture && OrderListHost.IsMouseCaptured)
        {
            OrderListHost.ReleaseMouseCapture();
        }
    }

    private bool TryGetOrderRowTransforms(int index, out ScaleTransform scale, out TranslateTransform translate)
    {
        if (OrderItemsControl.ItemContainerGenerator.ContainerFromIndex(index) is DependencyObject container
            && VisualTreeHelper.GetChildrenCount(container) > 0
            && VisualTreeHelper.GetChild(container, 0) is Border border)
        {
            if (border.RenderTransform is not TransformGroup group
                || group.IsFrozen
                || group.Children.Count < 2
                || group.Children[0] is not ScaleTransform s
                || s.IsFrozen
                || group.Children[1] is not TranslateTransform t
                || t.IsFrozen)
            {
                s = new ScaleTransform(1, 1);
                t = new TranslateTransform(0, 0);
                border.RenderTransform = new TransformGroup { Children = { s, t } };
            }

            scale = s;
            translate = t;
            return true;
        }

        scale = null!;
        translate = null!;
        return false;
    }

    private static ServiceOrderItem? FindOrderItemFromSource(DependencyObject? node)
    {
        while (node is not null)
        {
            if (node is Border { Tag: ServiceOrderItem item })
            {
                return item;
            }

            node = node is Visual or System.Windows.Media.Media3D.Visual3D
                ? VisualTreeHelper.GetParent(node)
                : LogicalTreeHelper.GetParent(node);
        }

        return null;
    }

    private void SetDraggingOrderRowVisual(ServiceId? activeService)
    {
        foreach (var entry in _viewModel.OrderItems)
        {
            entry.IsDragging = activeService.HasValue && entry.Service == activeService.Value;
        }
    }

    private int IndexOfOrderService(ServiceId service)
    {
        var order = _viewModel.ServiceOrder;
        for (var i = 0; i < order.Count; i++)
        {
            if (order[i] == service)
            {
                return i;
            }
        }

        return -1;
    }

    private void MoveServiceToIndex(ServiceId service, int targetIndex)
    {
        var order = _viewModel.ServiceOrder.ToList();
        var currentIndex = order.IndexOf(service);
        var clamped = Math.Clamp(targetIndex, 0, order.Count - 1);
        if (currentIndex < 0 || currentIndex == clamped)
        {
            return;
        }

        order.RemoveAt(currentIndex);
        order.Insert(clamped, service);
        if (_setServiceOrderAction is not null)
        {
            _setServiceOrderAction(order);
        }
        else
        {
            _viewModel.SetServiceOrder(order);
        }
    }

    private void PlayPopupEntrance(bool isSwitch, int switchDirX, int switchDirY) =>
        PlayCardEntrance(PopupCard, PopupScale, PopupTranslate, DetailPopup.Placement, isSwitch, switchDirX, switchDirY);

    private static void PlayCardEntrance(
        FrameworkElement card,
        ScaleTransform scale,
        TranslateTransform translate,
        PlacementMode placement,
        bool isSwitch,
        int switchDirX,
        int switchDirY)
    {
        if (!SystemParameters.ClientAreaAnimation)
        {
            return;
        }

        var (originX, originY, offsetX, offsetY) = placement switch
        {
            PlacementMode.Right => (0.0, 0.5, -9.0, 0.0),
            PlacementMode.Left => (1.0, 0.5, 9.0, 0.0),
            PlacementMode.Bottom => (0.5, 0.0, 0.0, -9.0),
            PlacementMode.Top => (0.5, 1.0, 0.0, 9.0),
            _ => (0.5, 0.5, 0.0, 0.0)
        };

        card.RenderTransformOrigin = new WpfPoint(originX, originY);
        var fadeDuration = TimeSpan.FromMilliseconds(isSwitch ? 120 : 145);
        var motionDuration = TimeSpan.FromMilliseconds(isSwitch ? 155 : 220);
        var fromOpacity = isSwitch ? 0.58 : 0.0;
        var fromScale = isSwitch ? 0.965 : 0.92;
        var fromX = isSwitch ? -switchDirX * 5.5 : offsetX;
        var fromY = isSwitch ? -switchDirY * 5.5 : offsetY;
        var easeFade = new CubicEase { EasingMode = EasingMode.EaseOut };
        var easeSpring = new BackEase { EasingMode = EasingMode.EaseOut, Amplitude = isSwitch ? 0.12 : 0.22 };

        card.BeginAnimation(OpacityProperty, new DoubleAnimation(fromOpacity, 1.0, fadeDuration) { EasingFunction = easeFade, FillBehavior = FillBehavior.Stop });
        scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(fromScale, 1.0, motionDuration) { EasingFunction = easeSpring, FillBehavior = FillBehavior.Stop });
        scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(fromScale, 1.0, motionDuration) { EasingFunction = easeSpring, FillBehavior = FillBehavior.Stop });
        translate.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(fromX, 0.0, motionDuration) { EasingFunction = easeSpring, FillBehavior = FillBehavior.Stop });
        translate.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(fromY, 0.0, motionDuration) { EasingFunction = easeSpring, FillBehavior = FillBehavior.Stop });
    }

    private PlacementMode ResolvePopupPlacement()
    {
        if (_currentEdge == DockEdge.Left)
        {
            return PlacementMode.Right;
        }

        if (_currentEdge == DockEdge.Right)
        {
            return PlacementMode.Left;
        }

        if (_currentEdge == DockEdge.Top)
        {
            return PlacementMode.Bottom;
        }

        if (_currentEdge == DockEdge.Bottom)
        {
            return PlacementMode.Top;
        }

        var (areas, primary) = GetWorkAreasInDips();
        var centerX = _winX + _winW / 2.0;
        var centerY = _winY + _winH / 2.0;
        var host = FindWorkArea(centerX, centerY, areas, primary);
        if (_isHorizontal)
        {
            return centerY < host.Top + host.Height / 2.0 ? PlacementMode.Bottom : PlacementMode.Top;
        }

        return centerX < host.Left + host.Width / 2.0 ? PlacementMode.Right : PlacementMode.Left;
    }

    private static RectBounds FindWorkArea(double centerX, double centerY, List<RectBounds> areas, RectBounds primary)
    {
        foreach (var area in areas)
        {
            if (centerX >= area.Left && centerX <= area.Right && centerY >= area.Top && centerY <= area.Bottom)
            {
                return area;
            }
        }

        return primary;
    }

    private void Window_ContextMenuOpening(object sender, ContextMenuEventArgs e)
    {
        DetailPopup.IsOpen = false;
        OrderPopup.IsOpen = false;
        SyncServiceMenuItems(_viewModel.ServiceOrder, _viewModel.VisibleServices);
        SyncAntigravityPlanMenu(_viewModel.AntigravityPlanOverride);
        MenuSnapToEdge.IsChecked = _currentSettings.SnapToEdge;
        MenuCheckUpdates.Header = _getUpdateMenuLabel?.Invoke() ?? "检查更新";
    }

    internal void SyncServiceMenuItems(IReadOnlyList<ServiceId> order, IReadOnlyList<ServiceId> visible)
    {
        for (var targetIndex = 0; targetIndex < order.Count; targetIndex++)
        {
            var service = order[targetIndex];
            var item = service switch
            {
                ServiceId.Codex => MenuShowCodex,
                ServiceId.Antigravity => MenuShowAntigravity,
                ServiceId.Claude => MenuShowClaude,
                _ => null
            };
            if (item is null)
            {
                continue;
            }

            var currentIndex = DockContextMenu.Items.IndexOf(item);
            if (currentIndex >= 0 && currentIndex != targetIndex)
            {
                DockContextMenu.Items.RemoveAt(currentIndex);
                DockContextMenu.Items.Insert(targetIndex, item);
            }

            SyncServiceMenuItem(item, service, visible);
        }
    }

    private static void SyncServiceMenuItem(WpfMenuItem item, ServiceId service, IReadOnlyList<ServiceId> visible)
    {
        var isVisible = visible.Contains(service);
        item.IsChecked = isVisible;
        item.IsEnabled = !isVisible || visible.Count > 1;
    }

    private void MenuToggleService_Click(object sender, RoutedEventArgs e)
    {
        if (sender is WpfMenuItem item && item.Tag is string raw && Enum.TryParse<ServiceId>(raw, out var service))
        {
            _setServiceVisibilityAction(service, item.IsChecked);
        }
    }

    private void SyncAntigravityPlanMenu(string? currentPlan)
    {
        foreach (var entry in MenuAntigravityPlan.Items)
        {
            if (entry is WpfMenuItem item && item.Tag is string raw)
            {
                var option = string.IsNullOrEmpty(raw) ? null : raw;
                item.IsChecked = string.Equals(option, currentPlan, StringComparison.OrdinalIgnoreCase);
            }
        }
    }

    private void MenuSetAntigravityPlan_Click(object sender, RoutedEventArgs e)
    {
        if (sender is WpfMenuItem item && item.Tag is string raw)
        {
            _setAntigravityPlanAction(string.IsNullOrEmpty(raw) ? null : raw);
        }
    }

    private async void ConnectClaude_Click(object sender, RoutedEventArgs e) => await _setClaudeConnection(true);

    private void OpenClaudeUsage_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            using var browser = Process.Start(new ProcessStartInfo(CreditShow.Core.Providers.ClaudeStatusLineBridge.OfficialUsageUrl)
            {
                UseShellExecute = true
            });
        }
        catch (System.ComponentModel.Win32Exception)
        {
            System.Windows.MessageBox.Show("无法打开 Claude 用量页。", "CreditShow", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    private void CopyAgyInstallCommand_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            System.Windows.Clipboard.SetText(CreditShow.Core.Providers.AntigravityProvider.WindowsInstallCommand);
            CopyAgyInstallText.Text = "已复制";
            _copyAgyResetTimer ??= CreateCopyAgyResetTimer();
            _copyAgyResetTimer.Stop();
            _copyAgyResetTimer.Start();
        }
        catch (ExternalException)
        {
            System.Windows.MessageBox.Show(
                $"无法写入剪贴板，请手动复制：\n{CreditShow.Core.Providers.AntigravityProvider.WindowsInstallCommand}",
                "CreditShow",
                MessageBoxButton.OK,
                MessageBoxImage.Warning);
        }
    }

    private void OpenAgyInstallDocs_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            using var browser = Process.Start(new ProcessStartInfo(CreditShow.Core.Providers.AntigravityProvider.OfficialInstallDocsUrl)
            {
                UseShellExecute = true
            });
        }
        catch (System.ComponentModel.Win32Exception)
        {
            System.Windows.MessageBox.Show("无法打开 Antigravity CLI 安装说明。", "CreditShow", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    private DispatcherTimer CreateCopyAgyResetTimer()
    {
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1800) };
        timer.Tick += (_, _) => ResetCopyAgyInstallFeedback();
        return timer;
    }

    private void ResetCopyAgyInstallFeedback()
    {
        _copyAgyResetTimer?.Stop();
        if (CopyAgyInstallText is not null)
        {
            CopyAgyInstallText.Text = "复制安装命令";
        }
    }

    private async void MenuRefresh_Click(object sender, RoutedEventArgs e) => await _refreshAction();
    private async void MenuCheckUpdates_Click(object sender, RoutedEventArgs e)
    {
        if (_checkUpdatesAction is not null)
        {
            await _checkUpdatesAction();
        }
    }
    private void MenuCustomOrder_Click(object sender, RoutedEventArgs e) =>
        Dispatcher.BeginInvoke(DispatcherPriority.Input, OpenOrderPopup);
    private void MenuToggleSnap_Click(object sender, RoutedEventArgs e) => SetSnapToEdge(MenuSnapToEdge.IsChecked);
    private void MenuExit_Click(object sender, RoutedEventArgs e) => _exitAction();

    private async void Window_KeyDown(object sender, WpfKeyEventArgs e)
    {
        if (e.Key == Key.Escape && (DetailPopup.IsOpen || OrderPopup.IsOpen))
        {
            DetailPopup.IsOpen = false;
            OrderPopup.IsOpen = false;
            e.Handled = true;
        }
        else if (e.Key == Key.F5 || (e.Key == Key.R && (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control))
        {
            e.Handled = true;
            await _refreshAction();
        }
    }

    private static bool IsDescendantOf(DependencyObject? node, DependencyObject ancestor)
    {
        while (node is not null)
        {
            if (ReferenceEquals(node, ancestor))
            {
                return true;
            }

            node = node is Visual or System.Windows.Media.Media3D.Visual3D
                ? VisualTreeHelper.GetParent(node)
                : LogicalTreeHelper.GetParent(node);
        }

        return false;
    }

    private (List<RectBounds> Areas, RectBounds Primary) GetWorkAreasInDips()
    {
        var fallbackScale = VisualTreeHelper.GetDpi(this);
        var areas = new List<RectBounds>();
        RectBounds primary = new(0, 0, SystemParameters.WorkArea.Width, SystemParameters.WorkArea.Height);

        foreach (var screen in Forms.Screen.AllScreens)
        {
            var (scaleX, scaleY) = GetScreenScale(screen, fallbackScale.DpiScaleX, fallbackScale.DpiScaleY);
            var wa = screen.WorkingArea;
            var rect = new RectBounds(wa.Left / scaleX, wa.Top / scaleY, wa.Width / scaleX, wa.Height / scaleY);
            areas.Add(rect);
            if (screen.Primary)
            {
                primary = rect;
            }
        }

        return (areas, primary);
    }

    private static (double ScaleX, double ScaleY) GetScreenScale(Forms.Screen screen, double fallbackX, double fallbackY)
    {
        try
        {
            var pt = new NativePoint { X = screen.Bounds.Left + 1, Y = screen.Bounds.Top + 1 };
            var monitor = MonitorFromPoint(pt, MonitorDefaultToNearest);
            if (monitor != nint.Zero && GetDpiForMonitor(monitor, MdtEffectiveDpi, out var dpiX, out var dpiY) == 0 && dpiX > 0 && dpiY > 0)
            {
                return (dpiX / 96.0, dpiY / 96.0);
            }
        }
        catch
        {
        }

        return (fallbackX > 0 ? fallbackX : 1.0, fallbackY > 0 ? fallbackY : 1.0);
    }

    private const uint MonitorDefaultToNearest = 2;
    private const int MdtEffectiveDpi = 0;
    private const int GwlExStyle = -20;
    private const long WsExToolWindow = 0x00000080L;
    private const long WsExAppWindow = 0x00040000L;
    private const uint SwpNoSize = 0x0001;
    private const uint SwpNoZOrder = 0x0004;
    private const uint SwpNoActivate = 0x0010;
    private const uint SwpNoOwnerZOrder = 0x0200;
    private const uint SwpNoSendChanging = 0x0400;

    [StructLayout(LayoutKind.Sequential)]
    private struct NativePoint
    {
        public int X;
        public int Y;
    }

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out NativePoint lpPoint);

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(nint hWnd, nint hWndInsertAfter, int x, int y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll")]
    private static extern nint MonitorFromPoint(NativePoint pt, uint dwFlags);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static extern nint GetWindowLongPtr(nint hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
    private static extern nint SetWindowLongPtr(nint hWnd, int nIndex, nint dwNewLong);

    [DllImport("shcore.dll")]
    private static extern int GetDpiForMonitor(nint hmonitor, int dpiType, out uint dpiX, out uint dpiY);
}

using System.Diagnostics;
using System.Windows;
using System.Windows.Media;
using MediaBrush = System.Windows.Media.Brush;
using MediaPen = System.Windows.Media.Pen;
using MediaPoint = System.Windows.Point;
using MediaSize = System.Windows.Size;

namespace CreditShow.Controls;

public enum BrandGlyph
{
    None = 0,
    OpenAi = 1,
    Gemini = 2,
    Anthropic = 3
}

public enum RingVisualMode
{
    Hidden = 0,
    Missing = 1,
    PendingReset = 2,
    Exhausted = 3,
    Value = 4
}

public sealed record RingLayerState(
    RingVisualMode Mode,
    double Fraction,
    MediaBrush ArcBrush,
    MediaBrush TrackBrush);

public sealed class ConcentricQuotaRing : FrameworkElement
{
    private static readonly DashStyle PendingDash = FreezeDash(2.4, 2.8);

    // Official 24x24 monochrome SVG paths (Simple Icons)
    private static readonly Geometry OpenAiGeometry = ParseNormalized(
        "M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z");

    private static readonly Geometry GeminiGeometry = ParseNormalized(
        "M12 0 C12 6.6274 6.6274 12 0 12 C6.6274 12 12 17.3726 12 24 C12 17.3726 17.3726 12 24 12 C17.3726 12 12 6.6274 12 0 Z");

    // Official 24x24 monochrome SVG path (@lobehub/icons-static-svg claude.svg)
    private static readonly Geometry AnthropicGeometry = ParseNormalized(
        "F0 M4.709 15.955l4.72-2.647.08-.23-.08-.128H9.2l-.79-.048-2.698-.073-2.339-.097-2.266-.122-.571-.121L0 11.784l.055-.352.48-.321.686.06 1.52.103 2.278.158 1.652.097 2.449.255h.389l.055-.157-.134-.098-.103-.097-2.358-1.596-2.552-1.688-1.336-.972-.724-.491-.364-.462-.158-1.008.656-.722.881.06.225.061.893.686 1.908 1.476 2.491 1.833.365.304.145-.103.019-.073-.164-.274-1.355-2.446-1.446-2.49-.644-1.032-.17-.619a2.97 2.97 0 0 1 -.104-.729L6.283.134 6.696 0l.996.134.42.364.62 1.414 1.002 2.229 1.555 3.03.456.898.243.832.091.255h.158V9.01l.128-1.706.237-2.095.23-2.695.08-.76.376-.91.747-.492.584.28.48.685-.067.444-.286 1.851-.559 2.903-.364 1.942h.212l.243-.242.985-1.306 1.652-2.064.73-.82.85-.904.547-.431h1.033l.76 1.129-.34 1.166-1.064 1.347-.881 1.142-1.264 1.7-.79 1.36.073.11.188-.02 2.856-.606 1.543-.28 1.841-.315.833.388.091.395-.328.807-1.969.486-2.309.462-3.439.813-.042.03.049.061 1.549.146.662.036h1.622l3.02.225.79.522.474.638-.079.485-1.215.62-1.64-.389-3.829-.91-1.312-.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33.127.578-.322.455-.34-.049-2.205-1.657-.851-.747-1.926-1.62h-.128v.17l.444.649 2.345 3.521.122 1.08-.17.353-.608.213-.668-.122-1.374-1.925-1.415-2.167-1.143-1.943-.14.08-.674 7.254-.316.37-.729.28-.607-.461-.322-.747.322-1.476.389-1.924.315-1.53.286-1.9.17-.632-.012-.042-.14.018-1.434 1.967-2.18 2.945-1.726 1.845-.414.164-.717-.37.067-.662.401-.589 2.388-3.036 1.44-1.882.93-1.086-.006-.158h-.055L4.132 18.56l-1.13.146-.487-.456.061-.746.231-.243 1.908-1.312-.006.006z");

    public static readonly DependencyProperty OuterLayerProperty =
        DependencyProperty.Register(nameof(OuterLayer), typeof(RingLayerState), typeof(ConcentricQuotaRing),
            new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender, OnLayerChanged));

    public static readonly DependencyProperty InnerLayerProperty =
        DependencyProperty.Register(nameof(InnerLayer), typeof(RingLayerState), typeof(ConcentricQuotaRing),
            new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender, OnLayerChanged));

    private double _displayOuter;
    private double _displayInner;
    private double _targetOuter;
    private double _targetInner;
    private bool _hasRendered;
    private bool _animating;
    private long _lastTicks;
    private TimeSpan _lastRenderingTime = TimeSpan.MinValue;

    public ConcentricQuotaRing()
    {
        Unloaded += (_, _) =>
        {
            _displayOuter = _targetOuter;
            _displayInner = _targetInner;
            StopAnimation();
        };
    }

    public static readonly DependencyProperty GlyphProperty =
        DependencyProperty.Register(nameof(Glyph), typeof(BrandGlyph), typeof(ConcentricQuotaRing),
            new FrameworkPropertyMetadata(BrandGlyph.None, FrameworkPropertyMetadataOptions.AffectsRender));

    public static readonly DependencyProperty GlyphBrushProperty =
        DependencyProperty.Register(nameof(GlyphBrush), typeof(MediaBrush), typeof(ConcentricQuotaRing),
            new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

    public RingLayerState? OuterLayer
    {
        get => (RingLayerState?)GetValue(OuterLayerProperty);
        set => SetValue(OuterLayerProperty, value);
    }

    public RingLayerState? InnerLayer
    {
        get => (RingLayerState?)GetValue(InnerLayerProperty);
        set => SetValue(InnerLayerProperty, value);
    }

    public BrandGlyph Glyph
    {
        get => (BrandGlyph)GetValue(GlyphProperty);
        set => SetValue(GlyphProperty, value);
    }

    public MediaBrush? GlyphBrush
    {
        get => (MediaBrush?)GetValue(GlyphBrushProperty);
        set => SetValue(GlyphBrushProperty, value);
    }

    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);
        var size = Math.Min(ActualWidth, ActualHeight);
        if (size <= 6)
        {
            return;
        }

        var center = new MediaPoint(ActualWidth / 2.0, ActualHeight / 2.0);
        const double outerThickness = 2.6;
        const double innerThickness = 2.1;
        const double ringGap = 2.7;

        var outerRadius = (size - outerThickness) / 2.0 - 0.4;
        var innerRadius = outerRadius - (outerThickness + innerThickness) / 2.0 - ringGap;

        _hasRendered = true;
        if (OuterLayer is { Mode: not RingVisualMode.Hidden } outer && outerRadius > 1)
        {
            DrawRing(dc, center, outerRadius, outerThickness, outer, _displayOuter);
        }

        if (InnerLayer is { Mode: not RingVisualMode.Hidden } inner && innerRadius > 1)
        {
            DrawRing(dc, center, innerRadius, innerThickness, inner, _displayInner);
        }

        var glyphGeo = Glyph switch
        {
            BrandGlyph.OpenAi => OpenAiGeometry,
            BrandGlyph.Gemini => GeminiGeometry,
            BrandGlyph.Anthropic => AnthropicGeometry,
            _ => null
        };

        if (glyphGeo is not null && GlyphBrush is not null)
        {
            var iconSize = Glyph switch
            {
                BrandGlyph.OpenAi => size * 0.37,
                BrandGlyph.Gemini => size * 0.38,
                BrandGlyph.Anthropic => size * 0.40,
                _ => size * 0.36
            };

            var bounds = glyphGeo.Bounds;
            var maxDim = Math.Max(bounds.Width, bounds.Height);
            if (maxDim > 0)
            {
                var scale = iconSize / maxDim;
                var matrix = Matrix.Identity;
                matrix.Translate(-(bounds.Left + bounds.Width / 2.0), -(bounds.Top + bounds.Height / 2.0));
                matrix.Scale(scale, scale);
                matrix.Translate(center.X, center.Y);
                var transform = new MatrixTransform(matrix);
                transform.Freeze();

                dc.PushTransform(transform);
                dc.DrawGeometry(GlyphBrush, null, glyphGeo);
                dc.Pop();
            }
        }
    }

    private static void OnLayerChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is ConcentricQuotaRing ring)
        {
            ring.SyncLayerTarget(e.Property == OuterLayerProperty, e.OldValue as RingLayerState, e.NewValue as RingLayerState);
        }
    }

    private void SyncLayerTarget(bool isOuter, RingLayerState? oldLayer, RingLayerState? newLayer)
    {
        var next = newLayer is { Mode: RingVisualMode.Value } ? Math.Clamp(newLayer.Fraction, 0.0, 1.0) : 0.0;
        ref var display = ref (isOuter ? ref _displayOuter : ref _displayInner);
        ref var target = ref (isOuter ? ref _targetOuter : ref _targetInner);

        target = next;
        if (!_hasRendered || !IsLoaded || !SystemParameters.ClientAreaAnimation || newLayer is not { Mode: RingVisualMode.Value })
        {
            display = next;
            if (Math.Abs(_targetOuter - _displayOuter) < 0.0008 && Math.Abs(_targetInner - _displayInner) < 0.0008)
            {
                StopAnimation();
            }

            return;
        }

        if (oldLayer is not { Mode: RingVisualMode.Value })
        {
            display = 0.0;
        }

        if (Math.Abs(target - display) >= 0.0008)
        {
            StartAnimation();
        }
        else
        {
            display = next;
        }
    }

    private void StartAnimation()
    {
        if (_animating)
        {
            return;
        }

        _animating = true;
        _lastTicks = Stopwatch.GetTimestamp();
        _lastRenderingTime = TimeSpan.MinValue;
        CompositionTarget.Rendering += OnRendering;
    }

    private void StopAnimation()
    {
        if (!_animating)
        {
            return;
        }

        _animating = false;
        CompositionTarget.Rendering -= OnRendering;
    }

    private void OnRendering(object? sender, EventArgs e)
    {
        if (e is RenderingEventArgs args)
        {
            if (args.RenderingTime == _lastRenderingTime)
            {
                return;
            }

            _lastRenderingTime = args.RenderingTime;
        }

        var now = Stopwatch.GetTimestamp();
        var dt = Math.Clamp((now - _lastTicks) / (double)Stopwatch.Frequency, 1.0 / 240.0, 1.0 / 30.0);
        _lastTicks = now;

        var alpha = 1.0 - Math.Exp(-10.5 * dt);
        _displayOuter += (_targetOuter - _displayOuter) * alpha;
        _displayInner += (_targetInner - _displayInner) * alpha;

        if (Math.Abs(_targetOuter - _displayOuter) < 0.0008 && Math.Abs(_targetInner - _displayInner) < 0.0008)
        {
            _displayOuter = _targetOuter;
            _displayInner = _targetInner;
            StopAnimation();
        }

        InvalidateVisual();
    }

    private static void DrawRing(DrawingContext dc, MediaPoint center, double radius, double thickness, RingLayerState layer, double animatedFraction)
    {
        switch (layer.Mode)
        {
            case RingVisualMode.Missing:
                // Clean hairline ring keeps unauthenticated/missing discs serene instead of noisy.
                dc.DrawEllipse(null, CreatePen(layer.TrackBrush, Math.Max(1.3, thickness - 0.9), null), center, radius, radius);
                return;

            case RingVisualMode.PendingReset:
                dc.DrawEllipse(null, CreatePen(layer.TrackBrush, Math.Max(1.5, thickness - 0.5), PendingDash), center, radius, radius);
                return;

            case RingVisualMode.Exhausted:
                dc.DrawEllipse(null, CreatePen(layer.TrackBrush, thickness, null), center, radius, radius);
                return;

            case RingVisualMode.Value:
                dc.DrawEllipse(null, CreatePen(layer.TrackBrush, thickness, null), center, radius, radius);
                var fraction = Math.Clamp(animatedFraction, 0.0, 1.0);
                if (fraction <= 0.0)
                {
                    return;
                }

                var arcPen = CreatePen(layer.ArcBrush, thickness, null);
                if (fraction >= 0.999)
                {
                    dc.DrawEllipse(null, arcPen, center, radius, radius);
                    return;
                }

                var sweepDegrees = Math.Max(7.0, fraction * 360.0);
                var startRad = -Math.PI / 2.0;
                var endRad = startRad + sweepDegrees * Math.PI / 180.0;

                var start = new MediaPoint(center.X + radius * Math.Cos(startRad), center.Y + radius * Math.Sin(startRad));
                var end = new MediaPoint(center.X + radius * Math.Cos(endRad), center.Y + radius * Math.Sin(endRad));

                var geometry = new StreamGeometry();
                using (var ctx = geometry.Open())
                {
                    ctx.BeginFigure(start, isFilled: false, isClosed: false);
                    ctx.ArcTo(end, new MediaSize(radius, radius), 0, sweepDegrees > 180.0, SweepDirection.Clockwise, isStroked: true, isSmoothJoin: false);
                }

                geometry.Freeze();
                dc.DrawGeometry(null, arcPen, geometry);
                return;
        }
    }

    private static Geometry ParseNormalized(string data)
    {
        var geometry = Geometry.Parse(data);
        geometry.Freeze();
        return geometry;
    }

    private static MediaPen CreatePen(MediaBrush brush, double thickness, DashStyle? dashStyle)
    {
        var pen = new MediaPen(brush, thickness)
        {
            StartLineCap = PenLineCap.Round,
            EndLineCap = PenLineCap.Round,
            DashCap = PenLineCap.Round
        };
        if (dashStyle is not null)
        {
            pen.DashStyle = dashStyle;
        }

        pen.Freeze();
        return pen;
    }

    private static DashStyle FreezeDash(double dash, double gap)
    {
        var style = new DashStyle([dash, gap], 0);
        style.Freeze();
        return style;
    }
}

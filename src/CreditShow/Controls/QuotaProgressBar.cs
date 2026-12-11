using System.Windows;
using System.Windows.Media;
using MediaBrush = System.Windows.Media.Brush;
using MediaPen = System.Windows.Media.Pen;
using MediaPoint = System.Windows.Point;

namespace CreditShow.Controls;

public sealed class QuotaProgressBar : FrameworkElement
{
    private static readonly DashStyle PendingDash = FreezeDash(2.4, 2.8);

    public static readonly DependencyProperty LayerProperty =
        DependencyProperty.Register(
            nameof(Layer),
            typeof(RingLayerState),
            typeof(QuotaProgressBar),
            new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

    public RingLayerState? Layer
    {
        get => (RingLayerState?)GetValue(LayerProperty);
        set => SetValue(LayerProperty, value);
    }

    public QuotaProgressBar()
    {
        IsHitTestVisible = false;
        UseLayoutRounding = false;
        SnapsToDevicePixels = false;
    }

    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);

        var width = ActualWidth;
        var height = ActualHeight;
        if (!double.IsFinite(width) || !double.IsFinite(height) || width <= 1.0 || height <= 1.0 || Layer is not { Mode: not RingVisualMode.Hidden } layer)
        {
            return;
        }

        var radius = Math.Min(width, height) / 2.0;
        var trackRect = new Rect(0, 0, width, height);

        switch (layer.Mode)
        {
            case RingVisualMode.Missing:
            {
                const double stroke = 1.0;
                var inset = stroke / 2.0;
                var rect = new Rect(inset, inset, Math.Max(0.0, width - stroke), Math.Max(0.0, height - stroke));
                var corner = Math.Min(rect.Width, rect.Height) / 2.0;
                dc.DrawRoundedRectangle(null, CreatePen(layer.TrackBrush, stroke, null), rect, corner, corner);
                return;
            }

            case RingVisualMode.PendingReset:
            {
                var stroke = Math.Max(1.6, height * 0.34);
                var halfCap = stroke / 2.0;
                if (width <= stroke)
                {
                    return;
                }

                var midY = height / 2.0;
                dc.DrawLine(CreatePen(layer.TrackBrush, stroke, PendingDash), new MediaPoint(halfCap, midY), new MediaPoint(width - halfCap, midY));
                return;
            }

            case RingVisualMode.Exhausted:
                dc.DrawRoundedRectangle(layer.TrackBrush, null, trackRect, radius, radius);
                return;

            case RingVisualMode.Value:
                dc.DrawRoundedRectangle(layer.TrackBrush, null, trackRect, radius, radius);
                if (double.IsNaN(layer.Fraction))
                {
                    return;
                }

                var fraction = Math.Clamp(layer.Fraction, 0.0, 1.0);
                if (fraction <= 0.0)
                {
                    return;
                }

                var fillWidth = fraction >= 0.999 ? width : Math.Clamp(Math.Max(height, width * fraction), 0.0, width);
                var fillRadius = Math.Min(fillWidth, height) / 2.0;
                dc.DrawRoundedRectangle(layer.ArcBrush, null, new Rect(0, 0, fillWidth, height), fillRadius, fillRadius);
                return;
        }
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

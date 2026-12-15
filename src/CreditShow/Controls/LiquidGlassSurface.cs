using System.Windows;
using System.Windows.Media;
using CreditShow.Core;
using MediaColor = System.Windows.Media.Color;
using MediaPen = System.Windows.Media.Pen;
using MediaPoint = System.Windows.Point;
using MediaSize = System.Windows.Size;

namespace CreditShow.Controls;

/// <summary>
/// Renders an obsidian smoked liquid-glass dock with tight concave meniscus fillets when
/// anchored, condensing into a floating obsidian glass orb while dragged. Near any real
/// screen border the orb forms a C1-continuous metaball capillary bridge anchored directly
/// to the monitor's physical edge coordinate (never sliced against mid-air).
/// </summary>
public sealed class LiquidGlassSurface : FrameworkElement
{
    public const double OrbDiameter = 44.0;
    public const double OrbRadius = OrbDiameter * 0.5;
    internal const double OrbCollapseThreshold = 0.90;

    private const double CircleKappa = 0.5522847498;
    private const double BaseMeniscusFlare = 10.5;

    private static readonly SolidColorBrush LiquidBridgeBaseBrush = CreateFrozenSolid(MediaColor.FromArgb(0xDC, 0x0A, 0x0C, 0x10));

    private static readonly LinearGradientBrush CoreTintBrush = CreateFrozenLinear(
        new MediaPoint(0.06, 0.0),
        new MediaPoint(0.94, 1.0),
        [
            new GradientStop(MediaColor.FromArgb(0xC6, 0x11, 0x13, 0x17), 0.0),
            new GradientStop(MediaColor.FromArgb(0xD8, 0x08, 0x09, 0x0C), 0.46),
            new GradientStop(MediaColor.FromArgb(0xE2, 0x05, 0x06, 0x08), 0.84),
            new GradientStop(MediaColor.FromArgb(0xDA, 0x0B, 0x0D, 0x11), 1.0)
        ]);

    private static readonly RadialGradientBrush OrbUpperCausticBrush = CreateFrozenRadial(
        new MediaPoint(0.36, 0.14),
        new MediaPoint(0.34, 0.08),
        0.58,
        0.38,
        [
            new GradientStop(MediaColor.FromArgb(0x74, 0xFF, 0xFF, 0xFF), 0.0),
            new GradientStop(MediaColor.FromArgb(0x28, 0xEC, 0xF1, 0xFA), 0.42),
            new GradientStop(MediaColor.FromArgb(0x00, 0xFF, 0xFF, 0xFF), 1.0)
        ]);

    private static readonly RadialGradientBrush OrbLowerCausticBrush = CreateFrozenRadial(
        new MediaPoint(0.66, 0.90),
        new MediaPoint(0.68, 0.96),
        0.56,
        0.34,
        [
            new GradientStop(MediaColor.FromArgb(0x4C, 0xE8, 0xEF, 0xFA), 0.0),
            new GradientStop(MediaColor.FromArgb(0x16, 0xDC, 0xE4, 0xF2), 0.52),
            new GradientStop(MediaColor.FromArgb(0x00, 0xFF, 0xFF, 0xFF), 1.0)
        ]);

    private static readonly RadialGradientBrush OrbShadowBrush = CreateFrozenRadial(
        new MediaPoint(0.5, 0.5),
        new MediaPoint(0.5, 0.5),
        0.5,
        0.5,
        [
            new GradientStop(MediaColor.FromArgb(0x6E, 0x00, 0x00, 0x00), 0.0),
            new GradientStop(MediaColor.FromArgb(0x5A, 0x00, 0x00, 0x00), 0.48),
            new GradientStop(MediaColor.FromArgb(0x34, 0x00, 0x00, 0x00), 0.64),
            new GradientStop(MediaColor.FromArgb(0x17, 0x00, 0x00, 0x00), 0.78),
            new GradientStop(MediaColor.FromArgb(0x06, 0x00, 0x00, 0x00), 0.90),
            new GradientStop(MediaColor.FromArgb(0x00, 0x00, 0x00, 0x00), 1.0)
        ]);

    private static readonly MediaPen OrbInnerRefractionPen = CreateFrozenPen(
        CreateFrozenLinear(
            new MediaPoint(0.14, 0.04),
            new MediaPoint(0.86, 0.96),
            [
                new GradientStop(MediaColor.FromArgb(0x46, 0xFF, 0xFF, 0xFF), 0.0),
                new GradientStop(MediaColor.FromArgb(0x0B, 0xE2, 0xE8, 0xF4), 0.44),
                new GradientStop(MediaColor.FromArgb(0x2E, 0xEC, 0xF2, 0xFC), 1.0)
            ]),
        3.2);

    private static readonly MediaPen OrbRimPen = CreateFrozenPen(
        CreateFrozenLinear(
            new MediaPoint(0.16, 0.02),
            new MediaPoint(0.84, 0.98),
            [
                new GradientStop(MediaColor.FromArgb(0xB4, 0xFF, 0xFF, 0xFF), 0.0),
                new GradientStop(MediaColor.FromArgb(0x1C, 0xE2, 0xE8, 0xF4), 0.42),
                new GradientStop(MediaColor.FromArgb(0x66, 0xF0, 0xF5, 0xFF), 0.94),
                new GradientStop(MediaColor.FromArgb(0x82, 0xFF, 0xFF, 0xFF), 1.0)
            ]),
        1.25);

    private static readonly RadialGradientBrush AmbientCrownBrush = CreateFrozenRadial(
        new MediaPoint(0.26, 0.08),
        new MediaPoint(0.24, 0.03),
        0.88,
        0.54,
        [
            new GradientStop(MediaColor.FromArgb(0x22, 0xFF, 0xFF, 0xFF), 0.0),
            new GradientStop(MediaColor.FromArgb(0x0A, 0xE8, 0xED, 0xF5), 0.52),
            new GradientStop(MediaColor.FromArgb(0x00, 0xFF, 0xFF, 0xFF), 1.0)
        ]);

    private static readonly RadialGradientBrush AmbientBounceBrush = CreateFrozenRadial(
        new MediaPoint(0.76, 0.95),
        new MediaPoint(0.78, 1.0),
        0.84,
        0.46,
        [
            new GradientStop(MediaColor.FromArgb(0x16, 0xE2, 0xE8, 0xF2), 0.0),
            new GradientStop(MediaColor.FromArgb(0x05, 0xD8, 0xDF, 0xEB), 0.55),
            new GradientStop(MediaColor.FromArgb(0x00, 0xFF, 0xFF, 0xFF), 1.0)
        ]);

    private static readonly MediaPen OuterShadowHairlinePen = CreateFrozenPen(
        CreateFrozenSolid(MediaColor.FromArgb(0x9E, 0x00, 0x00, 0x00)),
        0.8);

    // Fine 10-step soft drop shadow for anchored dock & connected metaball neck
    private static readonly (double Thickness, byte BaseAlpha, byte LiftAlpha)[] ShadowRings =
    [
        (1.2, 0x16, 0x05),
        (2.6, 0x12, 0x04),
        (4.2, 0x0E, 0x04),
        (6.0, 0x0B, 0x03),
        (8.0, 0x08, 0x03),
        (10.2, 0x06, 0x03),
        (12.6, 0x05, 0x02),
        (15.2, 0x03, 0x02),
        (18.0, 0x02, 0x01),
        (21.0, 0x01, 0x01)
    ];

    private const int ShadowLevelCount = 4;
    private static readonly MediaPen[][] ShadowPenLevels = BuildShadowPenLevels();

    private static readonly MediaPen[] LipOuterDockedPens = BuildLipPens(thickness: 6.2, bright: 0x16, mid: 0x05, counter: 0x10, fadeWall: true);
    private static readonly MediaPen[] LipMidDockedPens = BuildLipPens(thickness: 2.9, bright: 0x28, mid: 0x0A, counter: 0x1A, fadeWall: true);
    private static readonly MediaPen LipOuterFreePen = BuildLipPens(thickness: 6.0, bright: 0x1A, mid: 0x06, counter: 0x14, fadeWall: false)[0];
    private static readonly MediaPen LipMidFreePen = BuildLipPens(thickness: 2.8, bright: 0x2E, mid: 0x0B, counter: 0x20, fadeWall: false)[0];
    private static readonly MediaPen[] BridgeRimPens = BuildLipPens(thickness: 1.35, bright: 0xAA, mid: 0x26, counter: 0x6A, fadeWall: true);
    private static readonly MediaPen[] BridgeInnerLipPens = BuildLipPens(thickness: 3.4, bright: 0x3E, mid: 0x0E, counter: 0x28, fadeWall: true);

    private DockEdge _edge = DockEdge.Right;
    private bool _allowWallClip = true;
    private double _wallAnchor = 1.0;
    private double _wallTether = 1.0;
    private DockEdge _bridgeEdge = DockEdge.None;
    private double _bridgeAmount;
    private double _bridgeBulge;
    private double _bridgeShear;
    private double _wallGap = double.PositiveInfinity;
    private double _adhesion = 1.0;
    private double _pullStretch;
    private double _collapse;
    private double _flowAngleDeg;
    private double _flowStretch = 1.0;
    private double _flowPhase;
    private double _breathAmount;
    private double _shadowElevation;
    private MediaPoint _specularNormalized = new(0.28, 0.22);
    private double _specularIntensity;
    private double _shimmerProgress = -1.0;

    // Geometry cache for anchored dock transitions
    private Geometry? _cachedShape;
    private Rect _cachedBody;
    private DockEdge _cachedEdge;
    private double _cachedAdhesion = -1;
    private double _cachedPull = -1;
    private double _cachedWaveTop = double.NaN;
    private double _cachedWaveBottom = double.NaN;

    // Reusable mutable brushes for zero per-frame allocation churn while moving
    private readonly RadialGradientBrush _lensBrush;
    private readonly GradientStop _lensStop0;
    private readonly GradientStop _lensStop1;
    private readonly RadialGradientBrush _glintBrush;
    private readonly GradientStop _glintStop0;
    private readonly GradientStop _glintStop1;
    private readonly MediaPen _glintPen;
    private readonly RadialGradientBrush _neckCausticBrush;
    private readonly GradientStop _neckStop0;
    private readonly GradientStop _neckStop1;
    private readonly RadialGradientBrush _orbCoreAbsBrush;
    private readonly RadialGradientBrush _orbUpperAbsBrush;
    private readonly RadialGradientBrush _orbLowerAbsBrush;
    private readonly RadialGradientBrush _orbFresnelOverlayBrush;
    private readonly GradientStop _orbFresnelStop1;
    private readonly GradientStop _orbFresnelStop2;
    private readonly RadialGradientBrush _morphUpperBrush;
    private readonly GradientStop _morphUpperStop0;
    private readonly GradientStop _morphUpperStop1;
    private readonly RadialGradientBrush _morphLowerBrush;
    private readonly GradientStop _morphLowerStop0;
    private readonly GradientStop _morphLowerStop1;
    private readonly LinearGradientBrush _rimBrush;
    private readonly GradientStop _rimStop0;
    private readonly GradientStop _rimStop1;
    private readonly GradientStop _rimStop2;
    private readonly GradientStop _rimStop3;
    private readonly MediaPen _rimPen;
    private readonly RadialGradientBrush _adhesionGlowBrush;
    private readonly GradientStop _adhesionStop0;
    private readonly GradientStop _adhesionStop1;
    private readonly RadialGradientBrush _causticBrush;
    private readonly GradientStop _causticStop0;
    private readonly GradientStop _causticStop1;
    private readonly LinearGradientBrush _shimmerBrush;
    private readonly GradientStop _shimmerStop0;
    private readonly GradientStop _shimmerStop1;
    private readonly GradientStop _shimmerStop2;
    private readonly GradientStop _shimmerStop3;
    private readonly GradientStop _shimmerStop4;

    public LiquidGlassSurface()
    {
        IsHitTestVisible = false;

        _lensStop0 = new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 0.0);
        _lensStop1 = new GradientStop(MediaColor.FromArgb(0, 0xE6, 0xEC, 0xF6), 0.48);
        _lensBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops = [_lensStop0, _lensStop1, new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 1.0)]
        };

        _glintStop0 = new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 0.0);
        _glintStop1 = new GradientStop(MediaColor.FromArgb(0, 0xE4, 0xEA, 0xF5), 0.54);
        _glintBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            RadiusX = 44.0,
            RadiusY = 44.0,
            GradientStops = [_glintStop0, _glintStop1, new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 1.0)]
        };
        _glintPen = new MediaPen(_glintBrush, 1.7) { LineJoin = PenLineJoin.Round };

        _neckStop0 = new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 0.0);
        _neckStop1 = new GradientStop(MediaColor.FromArgb(0, 0xE6, 0xEE, 0xFA), 0.52);
        _neckCausticBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops = [_neckStop0, _neckStop1, new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 1.0)]
        };

        // Sphere-locked absolute copies keep orb shading steady even as a capillary bridge extends to a wall.
        _orbCoreAbsBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops =
            [
                new GradientStop(MediaColor.FromArgb(0xB4, 0x05, 0x06, 0x08), 0.0),
                new GradientStop(MediaColor.FromArgb(0xCE, 0x08, 0x0A, 0x0E), 0.56),
                new GradientStop(MediaColor.FromArgb(0xE2, 0x11, 0x14, 0x1B), 0.84),
                new GradientStop(MediaColor.FromArgb(0xEA, 0x26, 0x2B, 0x36), 1.0)
            ]
        };
        _orbUpperAbsBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops =
            [
                new GradientStop(MediaColor.FromArgb(0x74, 0xFF, 0xFF, 0xFF), 0.0),
                new GradientStop(MediaColor.FromArgb(0x28, 0xEC, 0xF1, 0xFA), 0.42),
                new GradientStop(MediaColor.FromArgb(0x00, 0xFF, 0xFF, 0xFF), 1.0)
            ]
        };
        _orbLowerAbsBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops =
            [
                new GradientStop(MediaColor.FromArgb(0x4C, 0xE8, 0xEF, 0xFA), 0.0),
                new GradientStop(MediaColor.FromArgb(0x16, 0xDC, 0xE4, 0xF2), 0.52),
                new GradientStop(MediaColor.FromArgb(0x00, 0xFF, 0xFF, 0xFF), 1.0)
            ]
        };

        // Transparent-center Fresnel rim tint cross-faded across dock/orb and orb/bridge boundaries (no dark seam).
        _orbFresnelStop1 = new GradientStop(MediaColor.FromArgb(0, 0x1E, 0x24, 0x30), 0.78);
        _orbFresnelStop2 = new GradientStop(MediaColor.FromArgb(0, 0x3B, 0x43, 0x54), 1.0);
        _orbFresnelOverlayBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops = [new GradientStop(MediaColor.FromArgb(0, 0x08, 0x0A, 0x0E), 0.0), _orbFresnelStop1, _orbFresnelStop2]
        };

        _morphUpperStop0 = new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 0.0);
        _morphUpperStop1 = new GradientStop(MediaColor.FromArgb(0, 0xEC, 0xF1, 0xFA), 0.42);
        _morphUpperBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops = [_morphUpperStop0, _morphUpperStop1, new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 1.0)]
        };

        _morphLowerStop0 = new GradientStop(MediaColor.FromArgb(0, 0xE8, 0xEF, 0xFA), 0.0);
        _morphLowerStop1 = new GradientStop(MediaColor.FromArgb(0, 0xDC, 0xE4, 0xF2), 0.52);
        _morphLowerBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops = [_morphLowerStop0, _morphLowerStop1, new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 1.0)]
        };

        _rimStop0 = new GradientStop(MediaColor.FromArgb(0x64, 0xFF, 0xFF, 0xFF), 0.0);
        _rimStop1 = new GradientStop(MediaColor.FromArgb(0x1C, 0xE2, 0xE8, 0xF2), 0.46);
        _rimStop2 = new GradientStop(MediaColor.FromArgb(0x38, 0xEC, 0xF0, 0xF8), 0.78);
        _rimStop3 = new GradientStop(MediaColor.FromArgb(0x04, 0xE2, 0xE8, 0xF2), 1.0);
        _rimBrush = new LinearGradientBrush
        {
            GradientStops = [_rimStop0, _rimStop1, _rimStop2, _rimStop3]
        };
        _rimPen = new MediaPen(_rimBrush, 1.45) { LineJoin = PenLineJoin.Round };

        _adhesionStop0 = new GradientStop(MediaColor.FromArgb(0, 0xEC, 0xF0, 0xF8), 0.0);
        _adhesionStop1 = new GradientStop(MediaColor.FromArgb(0, 0xD4, 0xDC, 0xEA), 0.55);
        _adhesionGlowBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops = [_adhesionStop0, _adhesionStop1, new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 1.0)]
        };

        _causticStop0 = new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 0.0);
        _causticStop1 = new GradientStop(MediaColor.FromArgb(0, 0xE4, 0xEA, 0xF5), 0.55);
        _causticBrush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            GradientStops = [_causticStop0, _causticStop1, new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 1.0)]
        };

        _shimmerStop0 = new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 0.0);
        _shimmerStop1 = new GradientStop(MediaColor.FromArgb(0, 0xE8, 0xEE, 0xF8), 0.2);
        _shimmerStop2 = new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 0.35);
        _shimmerStop3 = new GradientStop(MediaColor.FromArgb(0, 0xE8, 0xEE, 0xF8), 0.5);
        _shimmerStop4 = new GradientStop(MediaColor.FromArgb(0, 0xFF, 0xFF, 0xFF), 0.7);
        _shimmerBrush = new LinearGradientBrush
        {
            StartPoint = new MediaPoint(0.0, 0.0),
            EndPoint = new MediaPoint(0.85, 1.0),
            GradientStops = [_shimmerStop0, _shimmerStop1, _shimmerStop2, _shimmerStop3, _shimmerStop4]
        };
    }

    public static Rect ComputeMorphBodyRect(double totalWidth, double totalHeight, DockEdge edge, double adhesion, double collapse, double wallAnchor)
    {
        var margin = WindowPlacementHelper.ShadowMargin;
        var fullW = Math.Max(OrbDiameter, totalWidth - margin * 2.0);
        var fullH = Math.Max(OrbDiameter, totalHeight - margin * 2.0);
        var c = Math.Clamp(collapse, -0.04, 1.04);
        var curW = Math.Max(32.0, Lerp(fullW, OrbDiameter, c));
        var curH = Math.Max(32.0, Lerp(fullH, OrbDiameter, c));

        var centerLeft = margin + (fullW - curW) / 2.0;
        var centerTop = margin + (fullH - curH) / 2.0;
        var anchor = edge == DockEdge.None ? 0.0 : Math.Clamp(wallAnchor, 0.0, 1.0);

        var left = edge switch
        {
            DockEdge.Left => Lerp(centerLeft, margin, anchor),
            DockEdge.Right => Lerp(centerLeft, margin + fullW - curW, anchor),
            _ => centerLeft
        };
        var top = edge switch
        {
            DockEdge.Top => Lerp(centerTop, margin, anchor),
            DockEdge.Bottom => Lerp(centerTop, margin + fullH - curH, anchor),
            _ => centerTop
        };

        return new Rect(left, top, curW, curH);
    }

    public void UpdateVisualState(
        DockEdge edge,
        bool allowWallClip,
        double wallAnchor,
        double wallTether,
        DockEdge bridgeEdge,
        double bridgeAmount,
        double bridgeBulge,
        double bridgeShear,
        double wallGap,
        double adhesion,
        double pullStretch,
        double collapse,
        double flowAngleDeg,
        double flowStretch,
        double flowPhase,
        double breathAmount,
        double shadowElevation,
        MediaPoint specularNormalized,
        double specularIntensity,
        double shimmerProgress)
    {
        wallAnchor = Math.Clamp(wallAnchor, 0.0, 1.0);
        wallTether = Math.Clamp(wallTether, 0.0, 1.0);
        bridgeAmount = Math.Clamp(bridgeAmount, 0.0, 1.08);
        bridgeBulge = Math.Clamp(bridgeBulge, 0.0, 1.0);
        bridgeShear = Math.Clamp(bridgeShear, -6.8, 6.8);
        adhesion = Math.Clamp(adhesion, 0.0, 1.04);
        pullStretch = Math.Clamp(pullStretch, 0.0, 8.5);
        collapse = Math.Clamp(collapse, -0.04, 1.04);
        flowStretch = Math.Clamp(flowStretch, 1.0, 1.068);
        breathAmount = Math.Clamp(breathAmount, 0.0, 1.0);
        shadowElevation = Math.Clamp(shadowElevation, 0.0, 1.0);
        specularIntensity = Math.Clamp(specularIntensity, 0.0, 1.0);
        var finiteGap = double.IsFinite(wallGap) ? Math.Clamp(wallGap, 0.0, 200.0) : 200.0;
        // The orb uses pointer and velocity highlights only. A stationary orb needs no wave redraws.
        if (IsOrb(edge, allowWallClip, adhesion, wallTether, collapse))
        {
            breathAmount = 0;
        }

        if (_edge == edge
            && _allowWallClip == allowWallClip
            && Math.Abs(_wallAnchor - wallAnchor) < 0.001
            && Math.Abs(_wallTether - wallTether) < 0.002
            && _bridgeEdge == bridgeEdge
            && Math.Abs(_bridgeAmount - bridgeAmount) < 0.002
            && Math.Abs(_bridgeBulge - bridgeBulge) < 0.003
            && Math.Abs(_bridgeShear - bridgeShear) < 0.04
            && Math.Abs(_wallGap - finiteGap) < 0.04
            && Math.Abs(_adhesion - adhesion) < 0.001
            && Math.Abs(_pullStretch - pullStretch) < 0.015
            && Math.Abs(_collapse - collapse) < 0.001
            && Math.Abs(_flowStretch - flowStretch) < 0.001
            && (_flowStretch < 1.002 || Math.Abs(_flowAngleDeg - flowAngleDeg) < 0.4)
            && Math.Abs(_breathAmount - breathAmount) < 0.003
            && (_breathAmount < 0.005 || Math.Abs(_flowPhase - flowPhase) < 0.005)
            && Math.Abs(_shadowElevation - shadowElevation) < 0.01
            && Math.Abs(_specularIntensity - specularIntensity) < 0.004
            && (_specularIntensity < 0.005 || (Math.Abs(_specularNormalized.X - specularNormalized.X) < 0.003 && Math.Abs(_specularNormalized.Y - specularNormalized.Y) < 0.003))
            && Math.Abs(_shimmerProgress - shimmerProgress) < 0.003)
        {
            return;
        }

        _edge = edge;
        _allowWallClip = allowWallClip;
        _wallAnchor = wallAnchor;
        _wallTether = wallTether;
        _bridgeEdge = bridgeEdge;
        _bridgeAmount = bridgeAmount;
        _bridgeBulge = bridgeBulge;
        _bridgeShear = bridgeShear;
        _wallGap = finiteGap;
        _adhesion = adhesion;
        _pullStretch = pullStretch;
        _collapse = collapse;
        _flowAngleDeg = flowAngleDeg;
        _flowStretch = flowStretch;
        _flowPhase = flowPhase;
        _breathAmount = breathAmount;
        _shadowElevation = shadowElevation;
        _specularNormalized = specularNormalized;
        _specularIntensity = specularIntensity;
        _shimmerProgress = shimmerProgress;
        InvalidateVisual();
    }

    private static bool IsOrb(DockEdge edge, bool allowWallClip, double adhesion, double wallTether, double collapse) =>
        !allowWallClip && (edge == DockEdge.None || adhesion <= 0.002) && wallTether <= 0.002 && collapse >= OrbCollapseThreshold;

    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);
        var margin = WindowPlacementHelper.ShadowMargin;
        if (ActualWidth - margin * 2.0 <= 8.0 || ActualHeight - margin * 2.0 <= 8.0)
        {
            return;
        }

        var body = ComputeMorphBodyRect(ActualWidth, ActualHeight, _edge, _adhesion, _collapse, _wallAnchor);
        var effectiveAdhesion = _edge != DockEdge.None ? Math.Clamp(_adhesion, 0.0, 1.04) : 0.0;

        if (IsOrb(_edge, _allowWallClip, effectiveAdhesion, _wallTether, _collapse))
        {
            var center = new MediaPoint(body.Left + body.Width / 2.0, body.Top + body.Height / 2.0);
            var radius = Math.Min(body.Width, body.Height) / 2.0;
            var maxReach = ComputeMaxReachInsideCanvas(center, radius, _bridgeEdge);
            var safeShear = ClampShearForCanvas(center, radius, _bridgeEdge, _bridgeShear);
            if (_bridgeEdge != DockEdge.None && _bridgeAmount > 0.02 && _wallGap <= maxReach)
            {
                RenderBridgedOrb(dc, center, radius, _bridgeEdge, _wallGap, _bridgeAmount, safeShear);
                return;
            }

            RenderFloatingOrb(dc, body, _bridgeEdge, _bridgeBulge, safeShear, _wallGap, maxReach);
            return;
        }

        var fullBody = new Rect(margin, margin, ActualWidth - margin * 2.0, ActualHeight - margin * 2.0);
        var shape = GetOrBuildShape(body, effectiveAdhesion, _wallTether);
        var clampedAdhesion = Math.Clamp(effectiveAdhesion, 0.0, 1.0);
        var tetherSmooth = SmoothStep(_wallTether);
        var dockShade = _edge != DockEdge.None ? clampedAdhesion * tetherSmooth : 0.0;
        var clipWall = _allowWallClip && _edge != DockEdge.None && clampedAdhesion > 0.02;
        var bridgeBlend = clipWall && _bridgeEdge == _edge ? SmoothStep(Math.Clamp(_bridgeAmount, 0.0, 1.0)) : 0.0;
        var wallClipRect = BuildOuterWallClipRect(fullBody, clipWall ? _edge : DockEdge.None, _pullStretch);

        var shadowOffsetY = 1.0 + _shadowElevation * 2.4;
        DrawVectorOuterShadow(dc, shape, wallClipRect, shadowOffsetY, _shadowElevation);

        dc.DrawGeometry(CoreTintBrush, null, shape);

        dc.PushClip(shape);
        try
        {
            var clipBounds = shape.Bounds;

            dc.DrawRectangle(AmbientCrownBrush, null, clipBounds);
            dc.DrawRectangle(AmbientBounceBrush, null, clipBounds);

            var orbBlend = Math.Max(
                SmoothStep((_collapse - 0.46) / 0.44) * (1.0 - clampedAdhesion * 0.65),
                bridgeBlend * 0.60);
            if (orbBlend > 0.01)
            {
                var morphCenter = new MediaPoint(body.Left + body.Width / 2.0, body.Top + body.Height / 2.0);
                var morphR = Math.Min(body.Width, body.Height) / 2.0;
                DrawOrbOpticsOverlay(dc, clipBounds, morphCenter, morphR, orbBlend, includeCaustics: true);
            }

            var wallInsetClip = clipWall ? BuildInnerWallInsetClip(fullBody, _edge, _pullStretch) : null;
            if (wallInsetClip is not null)
            {
                dc.PushClip(wallInsetClip);
            }

            var edgeIdx = (int)_edge;
            if (dockShade >= 0.98)
            {
                dc.DrawGeometry(null, LipOuterDockedPens[edgeIdx], shape);
                dc.DrawGeometry(null, LipMidDockedPens[edgeIdx], shape);
            }
            else if (dockShade <= 0.02)
            {
                dc.DrawGeometry(null, LipOuterFreePen, shape);
                dc.DrawGeometry(null, LipMidFreePen, shape);
            }
            else
            {
                dc.PushOpacity(1.0 - dockShade);
                dc.DrawGeometry(null, LipOuterFreePen, shape);
                dc.DrawGeometry(null, LipMidFreePen, shape);
                dc.Pop();
                dc.PushOpacity(dockShade);
                dc.DrawGeometry(null, LipOuterDockedPens[edgeIdx], shape);
                dc.DrawGeometry(null, LipMidDockedPens[edgeIdx], shape);
                dc.Pop();
            }
            if (wallInsetClip is not null)
            {
                dc.Pop();
            }

            if (dockShade > 0.02)
            {
                DrawEdgeAdhesionGlow(dc, clipBounds, body, _edge, dockShade, _flowPhase, _breathAmount);
            }

            DrawFreeEdgeCaustic(dc, clipBounds, body, _edge, clampedAdhesion, _flowPhase, _breathAmount);
            DrawPointerLens(dc, clipBounds, body, 36);

            if (_shimmerProgress is >= 0.0 and <= 1.0)
            {
                DrawShimmerSweep(dc, clipBounds, _shimmerProgress);
            }

            var rimBoost = 1.0 + _specularIntensity * 0.22 + orbBlend * 0.36 + bridgeBlend * 0.28;
            UpdateFresnelRimPen(_edge, dockShade, rimBoost);
            DrawStrokedWithOptionalClip(dc, shape, _rimPen, wallInsetClip);

            if (_specularIntensity > 0.02)
            {
                var pt = new MediaPoint(body.Left + _specularNormalized.X * body.Width, body.Top + _specularNormalized.Y * body.Height);
                _glintBrush.Center = pt;
                _glintBrush.GradientOrigin = pt;
                _glintStop0.Color = MediaColor.FromArgb((byte)Math.Round(146 * _specularIntensity), 0xFF, 0xFF, 0xFF);
                _glintStop1.Color = MediaColor.FromArgb((byte)Math.Round(44 * _specularIntensity), 0xE4, 0xEA, 0xF5);
                DrawStrokedWithOptionalClip(dc, shape, _glintPen, wallInsetClip);
            }
        }
        finally
        {
            dc.Pop();
        }

        if (clipWall)
        {
            dc.PushClip(new RectangleGeometry(wallClipRect));
            dc.DrawGeometry(null, OuterShadowHairlinePen, shape);
            dc.Pop();
        }
        else
        {
            dc.DrawGeometry(null, OuterShadowHairlinePen, shape);
        }
    }

    /// <summary>
    /// Renders the detached obsidian droplet. When nearing a desktop edge (before snap-bridge),
    /// subtly pulls a closed teardrop bulge toward the edge and blooms a tiny responsive bead
    /// strictly welded to the physical monitor border coordinate.
    /// </summary>
    private void RenderFloatingOrb(DrawingContext dc, Rect body, DockEdge nearEdge, double bulge, double shear, double wallGap, double maxReach)
    {
        var center = new MediaPoint(body.Left + body.Width / 2.0, body.Top + body.Height / 2.0);
        var r = Math.Min(body.Width, body.Height) / 2.0;

        // 0. Responsive liquid bead swelling right along the physical monitor border before capillary bridge snaps.
        if (nearEdge != DockEdge.None && bulge > 0.18 && wallGap <= maxReach)
        {
            var beadStrength = SmoothStep((bulge - 0.18) / 0.82);
            var wallCoord = ComputeLocalWallCoord(center, r, nearEdge, wallGap);
            var beadGeo = BuildWallBeadGeometry(center, nearEdge, wallCoord, beadStrength, shear * 0.65);
            var wallClip = new RectangleGeometry(BuildPhysicalWallClipRect(nearEdge, wallCoord, inset: 0.0));
            var wallInsetClip = new RectangleGeometry(BuildPhysicalWallClipRect(nearEdge, wallCoord, inset: 0.2));

            DrawVectorOuterShadow(dc, beadGeo, wallClip.Rect, 1.0, 0.2);
            dc.PushClip(wallClip);
            dc.DrawGeometry(LiquidBridgeBaseBrush, null, beadGeo);
            dc.PushClip(beadGeo);
            DrawStrokedWithOptionalClip(dc, beadGeo, BridgeInnerLipPens[(int)nearEdge], wallInsetClip);
            DrawStrokedWithOptionalClip(dc, beadGeo, BridgeRimPens[(int)nearEdge], wallInsetClip);
            dc.Pop();
            dc.DrawGeometry(null, OuterShadowHairlinePen, beadGeo);
            dc.Pop();
        }

        var useBulge = nearEdge != DockEdge.None && bulge > 0.004;
        var effectiveStretch = useBulge ? Lerp(_flowStretch, 1.0, SmoothStep(bulge)) : _flowStretch;
        var hasStretch = effectiveStretch > 1.0015;
        if (hasStretch)
        {
            var m = Matrix.Identity;
            m.Translate(-center.X, -center.Y);
            m.Rotate(-_flowAngleDeg);
            m.Scale(effectiveStretch, 1.0 / effectiveStretch);
            m.Rotate(_flowAngleDeg);
            m.Translate(center.X, center.Y);
            dc.PushTransform(new MatrixTransform(m));
        }

        try
        {
            Geometry orbGeo = useBulge
                ? BuildBulgingOrbGeometry(center, r, nearEdge, bulge)
                : CreateFrozenEllipse(center, r, r);

            // Continuous Gaussian radial shadow clipped only outside the droplet (and outside physical wall if adjacent).
            var shadowR = r + 15.0 + _shadowElevation * 3.0;
            var shadowCenter = new MediaPoint(center.X, center.Y + 3.0 + _shadowElevation * 1.4);
            var outerShadowBounds = new Rect(
                shadowCenter.X - shadowR - 2,
                shadowCenter.Y - shadowR - 2,
                (shadowR + 2) * 2,
                (shadowR + 2) * 2);
            if (nearEdge != DockEdge.None && wallGap <= shadowR)
            {
                outerShadowBounds.Intersect(BuildPhysicalWallClipRect(nearEdge, ComputeLocalWallCoord(center, r, nearEdge, wallGap), inset: 0.0));
            }

            var outsideShadowClip = new GeometryGroup { FillRule = FillRule.EvenOdd };
            outsideShadowClip.Children.Add(new RectangleGeometry(outerShadowBounds));
            outsideShadowClip.Children.Add(orbGeo);
            dc.PushClip(outsideShadowClip);
            dc.DrawEllipse(OrbShadowBrush, null, shadowCenter, shadowR, shadowR);
            dc.Pop();

            var sphereBounds = new Rect(center.X - r, center.Y - r, r * 2.0, r * 2.0);
            UpdateAbsoluteOrbBrushes(center, r);
            dc.DrawGeometry(_orbCoreAbsBrush, null, orbGeo);

            dc.PushClip(orbGeo);
            try
            {
                var fillBounds = orbGeo.Bounds;
                dc.DrawRectangle(_orbUpperAbsBrush, null, fillBounds);
                dc.DrawRectangle(_orbLowerAbsBrush, null, fillBounds);
                dc.DrawGeometry(null, OrbInnerRefractionPen, orbGeo);

                if (_specularIntensity > 0.02)
                {
                    var driftX = (_specularNormalized.X - 0.5) * r * 0.85;
                    var driftY = (_specularNormalized.Y - 0.5) * r * 0.85;
                    var pt = new MediaPoint(center.X + driftX, center.Y + driftY);
                    _lensBrush.Center = pt;
                    _lensBrush.GradientOrigin = pt;
                    _lensBrush.RadiusX = r * 1.32;
                    _lensBrush.RadiusY = r * 1.32;
                    _lensStop0.Color = MediaColor.FromArgb((byte)Math.Round(34 * _specularIntensity), 0xFF, 0xFF, 0xFF);
                    _lensStop1.Color = MediaColor.FromArgb((byte)Math.Round(10 * _specularIntensity), 0xE6, 0xEC, 0xF6);
                    dc.DrawRectangle(_lensBrush, null, fillBounds);
                }

                if (useBulge)
                {
                    var tipPt = OffsetAlongEdge(center, nearEdge, r + bulge * 3.8);
                    _neckCausticBrush.Center = tipPt;
                    _neckCausticBrush.GradientOrigin = tipPt;
                    _neckCausticBrush.RadiusX = r * 0.95;
                    _neckCausticBrush.RadiusY = r * 0.95;
                    _neckStop0.Color = MediaColor.FromArgb((byte)Math.Round(54 * bulge), 0xFF, 0xFF, 0xFF);
                    _neckStop1.Color = MediaColor.FromArgb((byte)Math.Round(16 * bulge), 0xE6, 0xEE, 0xFA);
                    dc.DrawRectangle(_neckCausticBrush, null, fillBounds);
                }

                if (_shimmerProgress is >= 0.0 and <= 1.0)
                {
                    DrawShimmerSweep(dc, sphereBounds, _shimmerProgress);
                }

                dc.DrawGeometry(null, OrbRimPen, orbGeo);
            }
            finally
            {
                dc.Pop();
            }

            dc.DrawGeometry(null, OuterShadowHairlinePen, orbGeo);
        }
        finally
        {
            if (hasStretch)
            {
                dc.Pop();
            }
        }
    }

    /// <summary>
    /// Renders a unified single-silhouette metaball capillary bridge joining the obsidian orb
    /// smoothly to the actual physical screen edge at <c>wallGap</c> DIPs from the orb's face.
    /// </summary>
    private void RenderBridgedOrb(DrawingContext dc, MediaPoint center, double r, DockEdge edge, double wallGap, double bridgeAmount, double shear)
    {
        var wallCoord = ComputeLocalWallCoord(center, r, edge, wallGap);
        var shape = BuildOrbMetaballGeometry(center, r, edge, wallGap, bridgeAmount, shear);
        var physicalWallRect = BuildPhysicalWallClipRect(edge, wallCoord, inset: 0.0);
        var physicalWallInsetClip = new RectangleGeometry(BuildPhysicalWallClipRect(edge, wallCoord, inset: 0.25));
        physicalWallInsetClip.Freeze();

        // 1. Soft Gaussian drop shadow beneath orb + restrained feathered shadow hugging the liquid neck, clipped only at the real screen bezel.
        var outsideClip = new GeometryGroup { FillRule = FillRule.EvenOdd };
        outsideClip.Children.Add(new RectangleGeometry(physicalWallRect));
        outsideClip.Children.Add(shape);
        dc.PushClip(outsideClip);

        var shadowR = r + 14.5;
        var shadowCenter = new MediaPoint(center.X, center.Y + 2.8);
        dc.DrawEllipse(OrbShadowBrush, null, shadowCenter, shadowR, shadowR);

        dc.PushTransform(new TranslateTransform(0.0, 1.5));
        var bridgeRings = ShadowPenLevels[1];
        for (var i = bridgeRings.Length - 1; i >= 0; i--)
        {
            dc.DrawGeometry(null, bridgeRings[i], shape);
        }
        dc.Pop();
        dc.Pop();

        // 2. Deep smoked liquid fill with sphere-locked radial Fresnel optics so lighting never shifts harshly on snap.
        dc.PushClip(new RectangleGeometry(physicalWallRect));
        try
        {
            dc.DrawGeometry(CoreTintBrush, null, shape);

            dc.PushClip(shape);
            try
            {
                var bounds = shape.Bounds;
                var bSmooth = SmoothStep(Math.Clamp(bridgeAmount, 0.0, 1.0));
                var closeness = 1.0 - Math.Clamp(wallGap / 24.0, 0.0, 1.0);
                var fresnelWeight = Math.Clamp(1.0 - closeness * 0.42 * bSmooth, 0.48, 1.0);
                DrawOrbOpticsOverlay(dc, bounds, center, r, fresnelWeight, includeCaustics: false);

                UpdateAbsoluteOrbBrushes(center, r);
                dc.DrawRectangle(_orbUpperAbsBrush, null, bounds);
                dc.DrawRectangle(_orbLowerAbsBrush, null, bounds);

                // Subtle hyperbolic throat sheen linking orb and wall without washing out the obsidian tint
                var neckDist = r + wallGap * 0.48;
                var neckPt = OffsetAlongAndTangent(center, edge, neckDist, shear * 0.42);
                var neckSpan = Math.Max(14.0, wallGap * 0.90 + 13.0);
                _neckCausticBrush.Center = neckPt;
                _neckCausticBrush.GradientOrigin = neckPt;
                _neckCausticBrush.RadiusX = WindowPlacementHelper.IsHorizontalEdge(edge) ? r * 1.15 : neckSpan;
                _neckCausticBrush.RadiusY = WindowPlacementHelper.IsHorizontalEdge(edge) ? neckSpan : r * 1.15;
                var neckAlpha = (byte)Math.Round((26 - 10 * closeness) * bSmooth);
                _neckStop0.Color = MediaColor.FromArgb(neckAlpha, 0xF2, 0xF6, 0xFF);
                _neckStop1.Color = MediaColor.FromArgb((byte)(neckAlpha / 3), 0xDC, 0xE5, 0xF4);
                dc.DrawRectangle(_neckCausticBrush, null, bounds);

                // Wet contact glow resting strictly on the real screen bezel (follows capillary foot drag)
                var wallPt = OffsetAlongAndTangent(center, edge, r + wallGap, shear);
                _adhesionGlowBrush.Center = wallPt;
                _adhesionGlowBrush.GradientOrigin = wallPt;
                _adhesionGlowBrush.RadiusX = WindowPlacementHelper.IsHorizontalEdge(edge) ? r * 1.55 : 14.0;
                _adhesionGlowBrush.RadiusY = WindowPlacementHelper.IsHorizontalEdge(edge) ? 14.0 : r * 1.55;
                var wallAlpha = (byte)Math.Round(24 * bSmooth);
                _adhesionStop0.Color = MediaColor.FromArgb(wallAlpha, 0xF4, 0xF7, 0xFF);
                _adhesionStop1.Color = MediaColor.FromArgb((byte)(wallAlpha / 3), 0xD8, 0xE1, 0xF0);
                dc.DrawRectangle(_adhesionGlowBrush, null, bounds);

                // Thick inner refractive lip curving seamlessly around orb, hourglass neck, and wall fillet
                var edgeIdx = (int)edge;
                DrawStrokedWithOptionalClip(dc, shape, BridgeInnerLipPens[edgeIdx], physicalWallInsetClip);

                if (_shimmerProgress is >= 0.0 and <= 1.0)
                {
                    DrawShimmerSweep(dc, bounds, _shimmerProgress);
                }

                // Crisp continuous Fresnel highlight contour flowing into the physical desktop border
                DrawStrokedWithOptionalClip(dc, shape, BridgeRimPens[edgeIdx], physicalWallInsetClip);
            }
            finally
            {
                dc.Pop();
            }

            dc.DrawGeometry(null, OuterShadowHairlinePen, shape);
        }
        finally
        {
            dc.Pop();
        }
    }

    private void UpdateAbsoluteOrbBrushes(MediaPoint center, double r)
    {
        var d = r * 2.0;
        _orbCoreAbsBrush.Center = new MediaPoint(center.X, center.Y - d * 0.02);
        _orbCoreAbsBrush.GradientOrigin = new MediaPoint(center.X - d * 0.08, center.Y - d * 0.14);
        _orbCoreAbsBrush.RadiusX = d * 0.54;
        _orbCoreAbsBrush.RadiusY = d * 0.54;

        _orbUpperAbsBrush.Center = new MediaPoint(center.X - d * 0.14, center.Y - d * 0.36);
        _orbUpperAbsBrush.GradientOrigin = new MediaPoint(center.X - d * 0.16, center.Y - d * 0.42);
        _orbUpperAbsBrush.RadiusX = d * 0.58;
        _orbUpperAbsBrush.RadiusY = d * 0.38;

        _orbLowerAbsBrush.Center = new MediaPoint(center.X + d * 0.16, center.Y + d * 0.40);
        _orbLowerAbsBrush.GradientOrigin = new MediaPoint(center.X + d * 0.18, center.Y + d * 0.46);
        _orbLowerAbsBrush.RadiusX = d * 0.56;
        _orbLowerAbsBrush.RadiusY = d * 0.34;
    }

    private double ComputeMaxReachInsideCanvas(MediaPoint center, double r, DockEdge edge) => edge switch
    {
        DockEdge.Left => Math.Max(0.0, (center.X - r) - 0.5),
        DockEdge.Right => Math.Max(0.0, (ActualWidth - (center.X + r)) - 0.5),
        DockEdge.Top => Math.Max(0.0, (center.Y - r) - 0.5),
        DockEdge.Bottom => Math.Max(0.0, (ActualHeight - (center.Y + r)) - 0.5),
        _ => 0.0
    };

    private static double ComputeLocalWallCoord(MediaPoint center, double r, DockEdge edge, double wallGap) => edge switch
    {
        DockEdge.Left => center.X - r - wallGap,
        DockEdge.Right => center.X + r + wallGap,
        DockEdge.Top => center.Y - r - wallGap,
        DockEdge.Bottom => center.Y + r + wallGap,
        _ => 0.0
    };

    private Rect BuildPhysicalWallClipRect(DockEdge edge, double wallCoord, double inset)
    {
        const double pad = 40.0;
        var w = Math.Max(ActualWidth, 120.0);
        var h = Math.Max(ActualHeight, 120.0);
        return edge switch
        {
            DockEdge.Left => new Rect(wallCoord + inset, -pad, w + pad - wallCoord, h + pad * 2),
            DockEdge.Right => new Rect(-pad, -pad, wallCoord - inset + pad, h + pad * 2),
            DockEdge.Top => new Rect(-pad, wallCoord + inset, w + pad * 2, h + pad - wallCoord),
            DockEdge.Bottom => new Rect(-pad, -pad, w + pad * 2, wallCoord - inset + pad),
            _ => new Rect(-pad, -pad, w + pad * 2, h + pad * 2)
        };
    }

    private void DrawOrbOpticsOverlay(DrawingContext dc, Rect bounds, MediaPoint center, double r, double weight, bool includeCaustics)
    {
        var w = Math.Clamp(weight, 0.0, 1.0);
        var d = r * 2.0;
        _orbFresnelOverlayBrush.Center = new MediaPoint(center.X, center.Y - d * 0.02);
        _orbFresnelOverlayBrush.GradientOrigin = new MediaPoint(center.X - d * 0.08, center.Y - d * 0.14);
        _orbFresnelOverlayBrush.RadiusX = d * 0.54;
        _orbFresnelOverlayBrush.RadiusY = d * 0.54;
        _orbFresnelStop1.Color = MediaColor.FromArgb((byte)Math.Round(24 * w), 0x1E, 0x24, 0x30);
        _orbFresnelStop2.Color = MediaColor.FromArgb((byte)Math.Round(70 * w), 0x3B, 0x43, 0x54);
        dc.DrawRectangle(_orbFresnelOverlayBrush, null, bounds);

        if (!includeCaustics)
        {
            return;
        }

        _morphUpperBrush.Center = new MediaPoint(center.X - d * 0.14, center.Y - d * 0.36);
        _morphUpperBrush.GradientOrigin = new MediaPoint(center.X - d * 0.16, center.Y - d * 0.42);
        _morphUpperBrush.RadiusX = d * 0.58;
        _morphUpperBrush.RadiusY = d * 0.38;
        _morphUpperStop0.Color = MediaColor.FromArgb((byte)Math.Round(102 * w), 0xFF, 0xFF, 0xFF);
        _morphUpperStop1.Color = MediaColor.FromArgb((byte)Math.Round(34 * w), 0xEC, 0xF1, 0xFA);
        dc.DrawRectangle(_morphUpperBrush, null, bounds);

        _morphLowerBrush.Center = new MediaPoint(center.X + d * 0.16, center.Y + d * 0.40);
        _morphLowerBrush.GradientOrigin = new MediaPoint(center.X + d * 0.18, center.Y + d * 0.46);
        _morphLowerBrush.RadiusX = d * 0.56;
        _morphLowerBrush.RadiusY = d * 0.34;
        _morphLowerStop0.Color = MediaColor.FromArgb((byte)Math.Round(66 * w), 0xE8, 0xEF, 0xFA);
        _morphLowerStop1.Color = MediaColor.FromArgb((byte)Math.Round(18 * w), 0xDC, 0xE4, 0xF2);
        dc.DrawRectangle(_morphLowerBrush, null, bounds);
    }

    private double ClampShearForCanvas(MediaPoint center, double r, DockEdge edge, double shear)
    {
        var halfExtent = WindowPlacementHelper.IsHorizontalEdge(edge)
            ? Math.Min(center.X, ActualWidth - center.X)
            : Math.Min(center.Y, ActualHeight - center.Y);
        var maxShear = Math.Clamp(halfExtent - r * 1.48 - 4.0, 0.0, 6.8);
        return Math.Clamp(shear, -maxShear, maxShear);
    }

    private static MediaPoint OffsetAlongAndTangent(MediaPoint center, DockEdge edge, double normalDist, double localRightY) => edge switch
    {
        DockEdge.Right => new MediaPoint(center.X + normalDist, center.Y + localRightY),
        DockEdge.Left => new MediaPoint(center.X - normalDist, center.Y + localRightY),
        DockEdge.Bottom => new MediaPoint(center.X - localRightY, center.Y + normalDist),
        DockEdge.Top => new MediaPoint(center.X + localRightY, center.Y - normalDist),
        _ => center
    };

    private static MediaPoint OffsetAlongEdge(MediaPoint center, DockEdge edge, double dist) => OffsetAlongAndTangent(center, edge, dist, 0.0);

    private static Geometry OrientFromRight(StreamGeometry rightGeo, MediaPoint origin, DockEdge edge)
    {
        var matrix = Matrix.Identity;
        switch (edge)
        {
            case DockEdge.Right:
                break;
            case DockEdge.Left:
                matrix.Scale(-1.0, 1.0);
                break;
            case DockEdge.Bottom:
                matrix.Rotate(90.0);
                break;
            case DockEdge.Top:
                matrix.Rotate(-90.0);
                break;
        }

        matrix.Translate(origin.X, origin.Y);
        rightGeo.Transform = new MatrixTransform(matrix);
        rightGeo.Freeze();
        return rightGeo;
    }

    /// <summary>
    /// Closed teardrop-biased circle stretching delicately toward the approaching edge.
    /// </summary>
    private static Geometry BuildBulgingOrbGeometry(MediaPoint center, double r, DockEdge edge, double bulge)
    {
        var b = SmoothStep(Math.Clamp(bulge, 0.0, 1.0));
        var rRight = r + 4.4 * b;
        var rLeft = r - 0.6 * b;
        var rY = r - 1.15 * b;
        var k = CircleKappa;
        var kRightY = rY * (k - 0.07 * b);
        var kRightX = rRight * (k + 0.06 * b);

        var geo = new StreamGeometry();
        using (var ctx = geo.Open())
        {
            ctx.BeginFigure(new MediaPoint(0, -rY), isFilled: true, isClosed: true);
            ctx.BezierTo(new MediaPoint(kRightX, -rY), new MediaPoint(rRight, -kRightY), new MediaPoint(rRight, 0), true, true);
            ctx.BezierTo(new MediaPoint(rRight, kRightY), new MediaPoint(kRightX, rY), new MediaPoint(0, rY), true, true);
            ctx.BezierTo(new MediaPoint(-rLeft * k, rY), new MediaPoint(-rLeft, rY * k), new MediaPoint(-rLeft, 0), true, true);
            ctx.BezierTo(new MediaPoint(-rLeft, -rY * k), new MediaPoint(-rLeft * k, -rY), new MediaPoint(0, -rY), true, true);
        }

        return OrientFromRight(geo, center, edge);
    }

    /// <summary>
    /// Shallow liquid bulge emerging straight out of the physical monitor bezel toward the orb,
    /// trailing slightly behind tangential motion for wet-glass drag feel.
    /// </summary>
    private static Geometry BuildWallBeadGeometry(MediaPoint orbCenter, DockEdge edge, double wallCoord, double strength, double shear)
    {
        var halfH = Lerp(11.0, 21.0, strength);
        var depth = 5.4 * strength;
        var wallX = 0.8;
        var tipX = -depth;

        var geo = new StreamGeometry();
        using (var ctx = geo.Open())
        {
            ctx.BeginFigure(new MediaPoint(wallX, -halfH + shear), isFilled: true, isClosed: true);
            ctx.LineTo(new MediaPoint(wallX, halfH + shear), true, true);
            ctx.BezierTo(new MediaPoint(0, halfH * 0.44 + shear * 0.8), new MediaPoint(tipX, halfH * 0.34 + shear * 0.25), new MediaPoint(tipX, shear * 0.15), true, true);
            ctx.BezierTo(new MediaPoint(tipX, -halfH * 0.34 + shear * 0.25), new MediaPoint(0, -halfH * 0.44 + shear * 0.8), new MediaPoint(wallX, -halfH + shear), true, true);
        }

        var wallOrigin = edge is DockEdge.Left or DockEdge.Right
            ? new MediaPoint(wallCoord, orbCenter.Y)
            : new MediaPoint(orbCenter.X, wallCoord);
        return OrientFromRight(geo, wallOrigin, edge);
    }

    /// <summary>
    /// Single closed C1-continuous silhouette linking the right side of a radius-r circle at (0,0)
    /// across <c>wallGap</c> DIPs to a vertical desktop wall via two concave Bezier bridge halves.
    /// Supports tangential wetting lag (<c>shear</c>) as the orb glides parallel to a screen edge.
    /// </summary>
    private static Geometry BuildOrbMetaballGeometry(MediaPoint center, double r, DockEdge edge, double wallGap, double bridgeAmount, double shear)
    {
        var bClamped = Math.Clamp(bridgeAmount, 0.0, 1.0);
        var bSmooth = SmoothStep(bClamped);
        var overshoot = Math.Max(0.0, bridgeAmount - 1.0);

        var gap = Math.Max(0.0, wallGap);
        var closeness = 1.0 - Math.Clamp(gap / 25.0, 0.0, 1.0);
        var shearDamp = SmoothStep(Math.Clamp((gap - 0.8) / 5.2, 0.0, 1.0));
        var footShear = shear * bSmooth * (0.28 + 0.72 * shearDamp);
        var midShear = footShear * 0.38;

        // Mild volume-preserving pull toward the wall when tethered.
        var stretchX = 1.0 + 0.045 * (1.0 - closeness) * bSmooth;
        var rX = r * stretchX;
        var rY = r / Math.Sqrt(stretchX);
        var wallX = r + gap + 0.9;

        // Shoulder angle matches true metaball contact progression from orb face toward poles.
        var thetaDeg = Lerp(48.0, 82.0, closeness * 0.85 + 0.15 * bSmooth);
        var theta = thetaDeg * Math.PI / 180.0;
        var cosT = Math.Cos(theta);
        var sinT = Math.Sin(theta);
        var ax = rX * cosT;
        var ay = -rY * sinT;

        // Unit clockwise tangent vector at upper shoulder A (pointing right and slightly down).
        var tx = rX * sinT;
        var ty = rY * cosT;
        var tLen = Math.Sqrt(tx * tx + ty * ty);
        tx /= tLen;
        ty /= tLen;

        // Foot spreads organically along the real screen edge; throat swells smoothly from slender capillary to full lobe.
        var targetFootHalfH = r * (0.96 + 0.50 * closeness) + overshoot * 4.5;
        var footHalfH = Lerp(r * 0.86, targetFootHalfH, bSmooth);
        var targetNeckHalfH = r * (0.31 + 0.65 * Math.Pow(closeness, 1.35)) + overshoot * 3.0;
        var neckHalfH = Math.Min(-ay - 0.6, Lerp(1.9, targetNeckHalfH, bSmooth));

        var geo = new StreamGeometry();
        using (var ctx = geo.Open())
        {
            var topShoulder = new MediaPoint(ax, ay);
            var botShoulder = new MediaPoint(ax, -ay);
            var topFoot = new MediaPoint(wallX, -footHalfH + footShear);
            var botFoot = new MediaPoint(wallX, footHalfH + footShear);

            ctx.BeginFigure(topShoulder, isFilled: true, isClosed: true);

            var spanX = wallX - ax;
            if (gap >= 2.2 && spanX > 7.5 && neckHalfH < -ay - 1.2)
            {
                var midX = ax + spanX * (0.48 + 0.08 * closeness);
                var maxMidShift = Math.Max(0.0, (-ay - neckHalfH) * 0.72);
                var clampedMidShear = Math.Clamp(midShear, -maxMidShift, maxMidShift);
                var topNeckY = -neckHalfH + clampedMidShear;
                var botNeckY = neckHalfH + clampedMidShear;
                var maxHandleA = Math.Max(1.8, (midX - ax) * 0.48);

                var handleATop = Math.Clamp((Math.Max(0.4, topNeckY - ay) / Math.Max(0.24, ty)) * 0.55, 1.8, maxHandleA);
                var handleABot = Math.Clamp((Math.Max(0.4, -ay - botNeckY) / Math.Max(0.24, ty)) * 0.55, 1.8, maxHandleA);

                var c1Top = new MediaPoint(ax + tx * handleATop, ay + ty * handleATop);
                var c2Top = new MediaPoint(Lerp(ax, midX, 0.72), topNeckY);
                var midTop = new MediaPoint(midX, topNeckY);
                var c3Top = new MediaPoint(Lerp(midX, wallX, 0.64), topNeckY);
                var c4Top = new MediaPoint(wallX, Lerp(topNeckY, topFoot.Y, 0.36));

                var midBot = new MediaPoint(midX, botNeckY);
                var c4Bot = new MediaPoint(wallX, Lerp(botNeckY, botFoot.Y, 0.36));
                var c3Bot = new MediaPoint(Lerp(midX, wallX, 0.64), botNeckY);
                var c2Bot = new MediaPoint(Lerp(ax, midX, 0.72), botNeckY);
                var c1Bot = new MediaPoint(ax + tx * handleABot, -ay - ty * handleABot);

                ctx.BezierTo(c1Top, c2Top, midTop, true, true);
                ctx.BezierTo(c3Top, c4Top, topFoot, true, true);
                ctx.LineTo(botFoot, true, true);
                ctx.BezierTo(c4Bot, c3Bot, midBot, true, true);
                ctx.BezierTo(c2Bot, c1Bot, botShoulder, true, true);
            }
            else
            {
                // Flush / near-flush single concave meniscus fillet tangent-matched at orb shoulders.
                var hLen = spanX * 0.58;
                var c1Top = new MediaPoint(ax + tx * hLen, Lerp(ay + ty * hLen, ay, 0.55));
                var c2Top = new MediaPoint(wallX, Lerp(ay, topFoot.Y, 0.38));
                var c2Bot = new MediaPoint(wallX, Lerp(-ay, botFoot.Y, 0.38));
                var c1Bot = new MediaPoint(ax + tx * hLen, Lerp(-ay - ty * hLen, -ay, 0.55));
                ctx.BezierTo(c1Top, c2Top, topFoot, true, true);
                ctx.LineTo(botFoot, true, true);
                ctx.BezierTo(c2Bot, c1Bot, botShoulder, true, true);
            }

            // Large clockwise arc wraps smoothly around the free back side of the orb back to topShoulder.
            ctx.ArcTo(topShoulder, new MediaSize(rX, rY), 0, isLargeArc: true, SweepDirection.Clockwise, isStroked: true, isSmoothJoin: true);
        }

        return OrientFromRight(geo, center, edge);
    }

    private void DrawVectorOuterShadow(DrawingContext dc, Geometry shape, Rect wallClipRect, double offsetY, double elevation)
    {
        var outsideClip = new GeometryGroup { FillRule = FillRule.EvenOdd };
        outsideClip.Children.Add(new RectangleGeometry(wallClipRect));
        outsideClip.Children.Add(shape);
        dc.PushClip(outsideClip);
        dc.PushTransform(new TranslateTransform(0.0, offsetY));
        var level = (int)Math.Clamp(Math.Round(elevation * (ShadowLevelCount - 1)), 0, ShadowLevelCount - 1);
        var rings = ShadowPenLevels[level];
        for (var i = rings.Length - 1; i >= 0; i--)
        {
            dc.DrawGeometry(null, rings[i], shape);
        }
        dc.Pop();
        dc.Pop();
    }

    private void DrawPointerLens(DrawingContext dc, Rect clipBounds, Rect body, double maxAlpha)
    {
        if (_specularIntensity <= 0.01)
        {
            return;
        }

        var pt = new MediaPoint(body.Left + _specularNormalized.X * body.Width, body.Top + _specularNormalized.Y * body.Height);
        var radius = Math.Max(34.0, Math.Min(body.Width, body.Height) * 0.88);
        _lensBrush.Center = pt;
        _lensBrush.GradientOrigin = pt;
        _lensBrush.RadiusX = radius;
        _lensBrush.RadiusY = radius;
        _lensStop0.Color = MediaColor.FromArgb((byte)Math.Round(maxAlpha * _specularIntensity), 0xFF, 0xFF, 0xFF);
        _lensStop1.Color = MediaColor.FromArgb((byte)Math.Round(maxAlpha * 0.30 * _specularIntensity), 0xE6, 0xEC, 0xF6);
        dc.DrawRectangle(_lensBrush, null, clipBounds);
    }

    private static void DrawStrokedWithOptionalClip(DrawingContext dc, Geometry shape, MediaPen pen, Geometry? clip)
    {
        if (clip is not null)
        {
            dc.PushClip(clip);
            dc.DrawGeometry(null, pen, shape);
            dc.Pop();
        }
        else
        {
            dc.DrawGeometry(null, pen, shape);
        }
    }

    private double _cachedWallTether = -1.0;

    private Geometry GetOrBuildShape(Rect body, double effectiveAdhesion, double wallTether)
    {
        var aClamped = Math.Clamp(effectiveAdhesion, 0.0, 1.0);
        var tClamped = Math.Clamp(wallTether, 0.0, 1.0);
        var effectiveEdge = aClamped <= 0.002 ? DockEdge.None : _edge;
        var waveScale = effectiveEdge == DockEdge.None ? 0.0 : SmoothStep(tClamped) * _breathAmount * aClamped;
        var waveTop = waveScale > 0.0 ? Math.Sin(_flowPhase * 1.35) * 0.55 * waveScale : 0.0;
        var waveBottom = waveScale > 0.0 ? Math.Sin(_flowPhase * 1.35 + 1.15) * 0.55 * waveScale : 0.0;

        if (_cachedShape is not null
            && Math.Abs(_cachedBody.Left - body.Left) < 0.04
            && Math.Abs(_cachedBody.Top - body.Top) < 0.04
            && Math.Abs(_cachedBody.Width - body.Width) < 0.04
            && Math.Abs(_cachedBody.Height - body.Height) < 0.04
            && _cachedEdge == effectiveEdge
            && Math.Abs(_cachedWallTether - tClamped) < 0.002
            && (effectiveEdge == DockEdge.None
                || (Math.Abs(_cachedAdhesion - effectiveAdhesion) < 0.002
                    && Math.Abs(_cachedPull - _pullStretch) < 0.02
                    && Math.Abs(_cachedWaveTop - waveTop) < 0.02
                    && Math.Abs(_cachedWaveBottom - waveBottom) < 0.02)))
        {
            return _cachedShape;
        }

        _cachedBody = body;
        _cachedEdge = effectiveEdge;
        _cachedWallTether = tClamped;
        _cachedAdhesion = effectiveAdhesion;
        _cachedPull = _pullStretch;
        _cachedWaveTop = waveTop;
        _cachedWaveBottom = waveBottom;
        _cachedShape = BuildLiquidGeometry(body, effectiveEdge, effectiveAdhesion, _pullStretch, waveTop, waveBottom, tClamped);
        return _cachedShape;
    }

    private void DrawEdgeAdhesionGlow(
        DrawingContext dc,
        Rect clipBounds,
        Rect body,
        DockEdge edge,
        double adhesion,
        double flowPhase,
        double breathAmount)
    {
        var wave = 0.5 + 0.5 * Math.Sin(flowPhase * 1.25);
        var centerShift = Math.Sin(flowPhase * 0.85) * (0.10 + 0.05 * breathAmount);
        var alpha = (byte)Math.Round((15 + 14 * breathAmount * wave) * adhesion);

        var (cx, cy, rx, ry) = edge switch
        {
            DockEdge.Right => (clipBounds.Right, body.Top + body.Height * (0.5 + centerShift), 16.0, body.Height * 0.56),
            DockEdge.Left => (clipBounds.Left, body.Top + body.Height * (0.5 + centerShift), 16.0, body.Height * 0.56),
            DockEdge.Top => (body.Left + body.Width * (0.5 + centerShift), clipBounds.Top, body.Width * 0.56, 16.0),
            DockEdge.Bottom => (body.Left + body.Width * (0.5 + centerShift), clipBounds.Bottom, body.Width * 0.56, 16.0),
            _ => (0.0, 0.0, 1.0, 1.0)
        };

        var pt = new MediaPoint(cx, cy);
        _adhesionGlowBrush.Center = pt;
        _adhesionGlowBrush.GradientOrigin = pt;
        _adhesionGlowBrush.RadiusX = Math.Max(14, rx);
        _adhesionGlowBrush.RadiusY = Math.Max(14, ry);
        _adhesionStop0.Color = MediaColor.FromArgb(alpha, 0xEC, 0xF0, 0xF8);
        _adhesionStop1.Color = MediaColor.FromArgb((byte)Math.Round(alpha * 0.34), 0xD4, 0xDC, 0xEA);
        dc.DrawRectangle(_adhesionGlowBrush, null, clipBounds);
    }

    private void DrawFreeEdgeCaustic(
        DrawingContext dc,
        Rect clipBounds,
        Rect body,
        DockEdge edge,
        double adhesion,
        double flowPhase,
        double breathAmount)
    {
        var drift = Math.Sin(flowPhase * 1.1) * 0.12 * breathAmount;
        var alpha = (byte)Math.Round(18 + 12 * breathAmount);
        var (cx, cy, rx, ry) = edge switch
        {
            DockEdge.Top when adhesion > 0.3 => (body.Left + body.Width * (0.44 + drift), body.Bottom, body.Width * 0.42, 12.0),
            DockEdge.Bottom when adhesion > 0.3 => (body.Left + body.Width * (0.44 + drift), body.Top, body.Width * 0.42, 12.0),
            DockEdge.Left when adhesion > 0.3 => (body.Right, body.Top + body.Height * (0.36 + drift), 12.0, body.Height * 0.42),
            _ => (body.Left, body.Top + body.Height * (0.34 + drift), 12.0, body.Height * 0.42)
        };

        var pt = new MediaPoint(cx, cy);
        _causticBrush.Center = pt;
        _causticBrush.GradientOrigin = pt;
        _causticBrush.RadiusX = Math.Max(11, rx);
        _causticBrush.RadiusY = Math.Max(11, ry);
        _causticStop0.Color = MediaColor.FromArgb(alpha, 0xFF, 0xFF, 0xFF);
        _causticStop1.Color = MediaColor.FromArgb((byte)(alpha / 3), 0xE4, 0xEA, 0xF5);
        dc.DrawRectangle(_causticBrush, null, clipBounds);
    }

    private void DrawShimmerSweep(DrawingContext dc, Rect bounds, double progress)
    {
        var envelope = Math.Sin(progress * Math.PI);
        var center = -0.38 + progress * 1.76;
        var peak = (byte)Math.Round(42 * envelope);
        var edge = (byte)Math.Round(12 * envelope);

        _shimmerStop0.Offset = Math.Max(0.0, center - 0.34);
        _shimmerStop1.Offset = Math.Clamp(center - 0.13, 0.0, 1.0);
        _shimmerStop2.Offset = Math.Clamp(center, 0.0, 1.0);
        _shimmerStop3.Offset = Math.Clamp(center + 0.13, 0.0, 1.0);
        _shimmerStop4.Offset = Math.Min(1.0, center + 0.34);
        _shimmerStop1.Color = MediaColor.FromArgb(edge, 0xE8, 0xEE, 0xF8);
        _shimmerStop2.Color = MediaColor.FromArgb(peak, 0xFF, 0xFF, 0xFF);
        _shimmerStop3.Color = MediaColor.FromArgb(edge, 0xE8, 0xEE, 0xF8);
        dc.DrawRectangle(_shimmerBrush, null, bounds);
    }

    private void UpdateFresnelRimPen(DockEdge edge, double dockShade, double boost)
    {
        byte Scale(byte baseAlpha) => (byte)Math.Clamp(Math.Round(baseAlpha * boost), 0, 212);

        var bright = MediaColor.FromArgb(Scale(0x64), 0xFF, 0xFF, 0xFF);
        var soft = MediaColor.FromArgb(Scale(0x1C), 0xE2, 0xE8, 0xF2);
        var counter = MediaColor.FromArgb(Scale(0x38), 0xEC, 0xF0, 0xF8);
        var d = edge != DockEdge.None ? Math.Clamp(dockShade, 0.0, 1.0) : 0.0;
        var wallFade = MediaColor.FromArgb(
            (byte)Math.Round(Lerp(Scale(0x64), Scale(0x26) * 0.08, d)),
            (byte)Math.Round(Lerp(0xFF, 0xE2, d)),
            (byte)Math.Round(Lerp(0xFF, 0xE8, d)),
            (byte)Math.Round(Lerp(0xFF, 0xF2, d)));

        var freeStart = new MediaPoint(0.14, 0.0);
        var freeEnd = new MediaPoint(0.86, 1.0);
        var (dockStart, dockEnd) = edge switch
        {
            DockEdge.Right => (new MediaPoint(0.0, 0.08), new MediaPoint(1.0, 0.90)),
            DockEdge.Left => (new MediaPoint(1.0, 0.08), new MediaPoint(0.0, 0.90)),
            DockEdge.Top => (new MediaPoint(0.08, 1.0), new MediaPoint(0.90, 0.0)),
            DockEdge.Bottom => (new MediaPoint(0.08, 0.0), new MediaPoint(0.90, 1.0)),
            _ => (freeStart, freeEnd)
        };

        _rimBrush.StartPoint = LerpPoint(freeStart, dockStart, d);
        _rimBrush.EndPoint = LerpPoint(freeEnd, dockEnd, d);
        _rimStop0.Color = bright;
        _rimStop1.Color = soft;
        _rimStop2.Color = counter;
        _rimStop2.Offset = Lerp(0.90, 0.78, d);
        _rimStop3.Color = wallFade;
    }

    private static Rect BuildOuterWallClipRect(Rect body, DockEdge edge, double pull)
    {
        const double pad = 28.0;
        return edge switch
        {
            DockEdge.Right => new Rect(body.Left - pad, body.Top - pad, body.Width + pad + pull, body.Height + pad * 2),
            DockEdge.Left => new Rect(body.Left - pull, body.Top - pad, body.Width + pad + pull, body.Height + pad * 2),
            DockEdge.Top => new Rect(body.Left - pad, body.Top - pull, body.Width + pad * 2, body.Height + pad + pull),
            DockEdge.Bottom => new Rect(body.Left - pad, body.Top - pad, body.Width + pad * 2, body.Height + pad + pull),
            _ => new Rect(body.Left - pad, body.Top - pad, body.Width + pad * 2, body.Height + pad * 2)
        };
    }

    private static RectangleGeometry BuildInnerWallInsetClip(Rect body, DockEdge edge, double pull)
    {
        const double pad = 28.0;
        const double trim = 0.2;
        var rect = edge switch
        {
            DockEdge.Right => new Rect(body.Left - pad, body.Top - pad, body.Width + pad + pull - trim, body.Height + pad * 2),
            DockEdge.Left => new Rect(body.Left - pull + trim, body.Top - pad, body.Width + pad + pull - trim, body.Height + pad * 2),
            DockEdge.Top => new Rect(body.Left - pad, body.Top - pull + trim, body.Width + pad * 2, body.Height + pad + pull - trim),
            DockEdge.Bottom => new Rect(body.Left - pad, body.Top - pad, body.Width + pad * 2, body.Height + pad + pull - trim),
            _ => new Rect(body.Left - pad, body.Top - pad, body.Width + pad * 2, body.Height + pad * 2)
        };
        var clip = new RectangleGeometry(rect);
        clip.Freeze();
        return clip;
    }

    private static Geometry BuildLiquidGeometry(
        Rect body,
        DockEdge edge,
        double adhesion,
        double pull,
        double waveTop,
        double waveBottom,
        double wallTether)
    {
        if (edge == DockEdge.None || adhesion <= 0.002)
        {
            var r = Math.Min(body.Width, body.Height) * 0.5;
            var pill = new RectangleGeometry(body, r, r);
            pill.Freeze();
            return pill;
        }

        var isHorizontal = WindowPlacementHelper.IsHorizontalEdge(edge);
        var w = isHorizontal ? body.Height : body.Width;
        var h = isHorizontal ? body.Width : body.Height;
        var rightGeo = BuildRightAnchoredLobe(w, h, adhesion, pull, waveTop, waveBottom, wallTether);
        return OrientFromRight(rightGeo, new MediaPoint(body.Left + body.Width / 2.0, body.Top + body.Height / 2.0), edge);
    }

    private static StreamGeometry BuildRightAnchoredLobe(
        double width,
        double height,
        double adhesion,
        double pull,
        double waveTop,
        double waveBottom,
        double wallTether)
    {
        var hw = width / 2.0;
        var hh = height / 2.0;
        var aClamped = Math.Clamp(adhesion, 0.0, 1.0);
        var aSmooth = SmoothStep(aClamped);
        var tLinear = Math.Clamp(wallTether, 0.0, 1.0);
        var tShape = Math.Pow(tLinear, 2.2);
        var overshoot = Math.Max(0.0, adhesion - 1.0);

        var rCapsule = Math.Min(hw, hh);
        var rFree = Lerp(rCapsule, Math.Min(25.0, rCapsule), aSmooth);
        var rWallBase = Math.Min(rCapsule, Math.Min(24.0, width * 0.44));
        var freeJoinX = hw - rWallBase;
        var topStart = new MediaPoint(freeJoinX, -hh);

        // Convex trailing recoil contour (tether = 0)
        var tailX = hw + (pull * 0.72 + 2.6 * aSmooth) * aSmooth;
        var rTail = tailX - freeJoinX;
        var pinchY = pull * 0.09 * aSmooth;
        var midSpanY = Math.Max(4.0, hh - pinchY);
        var sideJoinY = Math.Max(0.0, hh - rWallBase);
        var recCtrlX = freeJoinX + rTail * (CircleKappa + 0.06 * aSmooth);
        var recCtrlY = Lerp(sideJoinY + rWallBase * CircleKappa, midSpanY * CircleKappa, aSmooth);
        var recEndY = sideJoinY * (1.0 - aSmooth);

        var recTopC1 = new MediaPoint(recCtrlX, -hh);
        var recTopC2 = new MediaPoint(tailX, -recCtrlY);
        var recTopEnd = new MediaPoint(tailX, -recEndY);
        var recBotStart = new MediaPoint(tailX, recEndY);
        var recBotC1 = new MediaPoint(tailX, recCtrlY);
        var recBotC2 = new MediaPoint(recCtrlX, hh);

        MediaPoint topC1, topC2, topEnd, botStart, botC1, botC2;
        if (tShape <= 0.0005)
        {
            topC1 = recTopC1;
            topC2 = recTopC2;
            topEnd = recTopEnd;
            botStart = recBotStart;
            botC1 = recBotC1;
            botC2 = recBotC2;
        }
        else
        {
            // Wall-anchored meniscus contour (tether = 1); flare drops off quadratically on release so no flat flange lingers.
            var baseFlare = (BaseMeniscusFlare - Math.Min(2.4, pull * 0.28) + overshoot * 4.5) * aSmooth * tShape * tShape;
            var flareTop = Math.Max(0.0, baseFlare + waveTop);
            var flareBottom = Math.Max(0.0, baseFlare + waveBottom);

            var wallX = hw + pull + 0.85 * aClamped;
            var pinch = pull * 0.16 * aClamped;

            var capTopC1 = new MediaPoint(freeJoinX + rWallBase * CircleKappa, -hh);
            var capTopC2 = new MediaPoint(hw, -hh + rWallBase * (1.0 - CircleKappa));
            var capTopEnd = new MediaPoint(hw, -hh + rWallBase);

            var menTopC1 = new MediaPoint(Lerp(freeJoinX, wallX, 0.62), -hh + pinch);
            var menTopC2 = new MediaPoint(wallX, -hh + pinch - flareTop * 0.34);
            var menTopEnd = new MediaPoint(wallX, -hh - flareTop);

            var ancTopC1 = LerpPoint(capTopC1, menTopC1, aSmooth);
            var ancTopC2 = LerpPoint(capTopC2, menTopC2, aSmooth);
            var ancTopEnd = LerpPoint(capTopEnd, menTopEnd, aSmooth);

            var capBotStart = new MediaPoint(hw, hh - rWallBase);
            var capBotC1 = new MediaPoint(hw, hh - rWallBase * (1.0 - CircleKappa));
            var capBotC2 = new MediaPoint(freeJoinX + rWallBase * CircleKappa, hh);

            var menBotStart = new MediaPoint(wallX, hh + flareBottom);
            var menBotC1 = new MediaPoint(wallX, hh - pinch + flareBottom * 0.34);
            var menBotC2 = new MediaPoint(Lerp(freeJoinX, wallX, 0.62), hh - pinch);

            var ancBotStart = LerpPoint(capBotStart, menBotStart, aSmooth);
            var ancBotC1 = LerpPoint(capBotC1, menBotC1, aSmooth);
            var ancBotC2 = LerpPoint(capBotC2, menBotC2, aSmooth);

            topC1 = tShape >= 0.9995 ? ancTopC1 : LerpPoint(recTopC1, ancTopC1, tShape);
            topC2 = tShape >= 0.9995 ? ancTopC2 : LerpPoint(recTopC2, ancTopC2, tShape);
            topEnd = tShape >= 0.9995 ? ancTopEnd : LerpPoint(recTopEnd, ancTopEnd, tShape);
            botStart = tShape >= 0.9995 ? ancBotStart : LerpPoint(recBotStart, ancBotStart, tShape);
            botC1 = tShape >= 0.9995 ? ancBotC1 : LerpPoint(recBotC1, ancBotC1, tShape);
            botC2 = tShape >= 0.9995 ? ancBotC2 : LerpPoint(recBotC2, ancBotC2, tShape);
        }

        var botEnd = new MediaPoint(freeJoinX, hh);
        var geometry = new StreamGeometry();
        using (var ctx = geometry.Open())
        {
            ctx.BeginFigure(topStart, isFilled: true, isClosed: true);
            ctx.BezierTo(topC1, topC2, topEnd, isStroked: true, isSmoothJoin: true);
            if (botStart.Y - topEnd.Y > 0.1)
            {
                ctx.LineTo(botStart, isStroked: true, isSmoothJoin: true);
            }

            ctx.BezierTo(botC1, botC2, botEnd, isStroked: true, isSmoothJoin: true);
            ctx.LineTo(new MediaPoint(-hw + rFree, hh), isStroked: true, isSmoothJoin: true);
            ctx.ArcTo(new MediaPoint(-hw, hh - rFree), new MediaSize(rFree, rFree), 0, false, SweepDirection.Clockwise, isStroked: true, isSmoothJoin: true);
            ctx.LineTo(new MediaPoint(-hw, -hh + rFree), isStroked: true, isSmoothJoin: true);
            ctx.ArcTo(new MediaPoint(-hw + rFree, -hh), new MediaSize(rFree, rFree), 0, false, SweepDirection.Clockwise, isStroked: true, isSmoothJoin: true);
        }

        return geometry;
    }

    private static EllipseGeometry CreateFrozenEllipse(MediaPoint center, double rx, double ry)
    {
        var geo = new EllipseGeometry(center, rx, ry);
        geo.Freeze();
        return geo;
    }

    private static MediaPen[][] BuildShadowPenLevels()
    {
        var levels = new MediaPen[ShadowLevelCount][];
        for (var l = 0; l < ShadowLevelCount; l++)
        {
            var t = l / (double)(ShadowLevelCount - 1);
            var pens = new MediaPen[ShadowRings.Length];
            for (var i = 0; i < ShadowRings.Length; i++)
            {
                var (thickness, baseAlpha, liftAlpha) = ShadowRings[i];
                var alpha = (byte)Math.Round(baseAlpha + liftAlpha * t);
                pens[i] = CreateFrozenPen(CreateFrozenSolid(MediaColor.FromArgb(alpha, 0x00, 0x00, 0x00)), thickness + t * 1.8);
            }

            levels[l] = pens;
        }

        return levels;
    }

    private static MediaPen[] BuildLipPens(double thickness, byte bright, byte mid, byte counter, bool fadeWall)
    {
        var cBright = MediaColor.FromArgb(bright, 0xFF, 0xFF, 0xFF);
        var cMid = MediaColor.FromArgb(mid, 0xE6, 0xEC, 0xF6);
        var cCounter = MediaColor.FromArgb(counter, 0xEE, 0xF2, 0xFA);
        var cWall = MediaColor.FromArgb(fadeWall ? (byte)0x00 : cCounter.A, 0xE6, 0xEC, 0xF6);

        var result = new MediaPen[5];
        result[(int)DockEdge.None] = CreateFrozenPen(CreateFrozenLinear(new MediaPoint(0.06, 0.0), new MediaPoint(0.94, 1.0),
            [new GradientStop(cBright, 0.0), new GradientStop(cMid, 0.48), new GradientStop(cCounter, 1.0)]), thickness);
        result[(int)DockEdge.Right] = CreateFrozenPen(CreateFrozenLinear(new MediaPoint(0.0, 0.5), new MediaPoint(1.0, 0.5),
            [new GradientStop(cBright, 0.0), new GradientStop(cCounter, 0.45), new GradientStop(cMid, 0.80), new GradientStop(cWall, 0.96)]), thickness);
        result[(int)DockEdge.Left] = CreateFrozenPen(CreateFrozenLinear(new MediaPoint(1.0, 0.5), new MediaPoint(0.0, 0.5),
            [new GradientStop(cBright, 0.0), new GradientStop(cCounter, 0.45), new GradientStop(cMid, 0.80), new GradientStop(cWall, 0.96)]), thickness);
        result[(int)DockEdge.Top] = CreateFrozenPen(CreateFrozenLinear(new MediaPoint(0.5, 1.0), new MediaPoint(0.5, 0.0),
            [new GradientStop(cBright, 0.0), new GradientStop(cCounter, 0.45), new GradientStop(cMid, 0.80), new GradientStop(cWall, 0.96)]), thickness);
        result[(int)DockEdge.Bottom] = CreateFrozenPen(CreateFrozenLinear(new MediaPoint(0.5, 0.0), new MediaPoint(0.5, 1.0),
            [new GradientStop(cBright, 0.0), new GradientStop(cCounter, 0.45), new GradientStop(cMid, 0.80), new GradientStop(cWall, 0.96)]), thickness);
        return result;
    }

    private static double SmoothStep(double t)
    {
        t = Math.Clamp(t, 0.0, 1.0);
        return t * t * (3.0 - 2.0 * t);
    }

    private static double Lerp(double a, double b, double t) => a + (b - a) * t;
    private static MediaPoint LerpPoint(MediaPoint a, MediaPoint b, double t) => new(Lerp(a.X, b.X, t), Lerp(a.Y, b.Y, t));

    private static SolidColorBrush CreateFrozenSolid(MediaColor color)
    {
        var brush = new SolidColorBrush(color);
        brush.Freeze();
        return brush;
    }

    private static LinearGradientBrush CreateFrozenLinear(MediaPoint start, MediaPoint end, GradientStop[] stops)
    {
        var brush = new LinearGradientBrush(new GradientStopCollection(stops), start, end);
        brush.Freeze();
        return brush;
    }

    private static RadialGradientBrush CreateFrozenRadial(MediaPoint center, MediaPoint origin, double rx, double ry, GradientStop[] stops)
    {
        var brush = new RadialGradientBrush(new GradientStopCollection(stops))
        {
            Center = center,
            GradientOrigin = origin,
            RadiusX = rx,
            RadiusY = ry
        };
        brush.Freeze();
        return brush;
    }

    private static MediaPen CreateFrozenPen(System.Windows.Media.Brush brush, double thickness)
    {
        var pen = new MediaPen(brush, thickness) { LineJoin = PenLineJoin.Round };
        pen.Freeze();
        return pen;
    }
}

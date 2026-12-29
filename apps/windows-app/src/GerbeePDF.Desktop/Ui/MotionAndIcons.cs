// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;

namespace GerbeePDF.Desktop.Ui;

/// <summary>
/// Windows 端统一视觉设计令牌与动效工具。
/// 遵循克制、跟手、快进稳出 cubic-bezier(0.2, 0.8, 0.2, 1)，自动响应系统「减少动态效果」设置。
/// </summary>
internal static class WinUiTokens
{
    public const double MicroMs = 120;
    public const double StateMs = 150;
    public const double SegmentMs = 200;
    public const double OverlayInMs = 180;
    public const double OverlayOutMs = 120;
    public const int DisabledTooltipDelayMs = 400;

    public static readonly KeySpline SmoothSpline = new(0.2, 0.8, 0.2, 1.0);

    public static readonly Color BrandBlue = Color.FromRgb(0x25, 0x63, 0xEB);
    public static readonly Color BrandBlueHover = Color.FromRgb(0x1D, 0x4E, 0xD8);
    public static readonly Color BrandBlueSoft = Color.FromRgb(0xEF, 0xF6, 0xFF);
    public static readonly Color BrandBlueBorder = Color.FromRgb(0xBF, 0xDB, 0xFE);
    public static readonly Color BrandBlueFocus = Color.FromRgb(0x3B, 0x82, 0xF6);

    public static readonly Color CanvasBg = Color.FromRgb(0xF6, 0xF8, 0xFC);
    public static readonly Color Surface = Colors.White;
    public static readonly Color SurfaceMuted = Color.FromRgb(0xF1, 0xF5, 0xF9);
    public static readonly Color BorderSubtle = Color.FromRgb(0xE5, 0xEA, 0xF2);
    public static readonly Color BorderHover = Color.FromRgb(0x93, 0xC5, 0xFD);

    public static readonly Color TextPrimary = Color.FromRgb(0x0F, 0x17, 0x2A);
    public static readonly Color TextSecondary = Color.FromRgb(0x47, 0x55, 0x69);
    public static readonly Color TextMuted = Color.FromRgb(0x64, 0x74, 0x8B);

    public static readonly Color AiBg = Color.FromRgb(0xF5, 0xF3, 0xFF);
    public static readonly Color AiBorder = Color.FromRgb(0xDD, 0xD6, 0xFE);
    public static readonly Color AiText = Color.FromRgb(0x6D, 0x28, 0xD9);

    public static readonly Color StatusReady = Color.FromRgb(0x10, 0xB9, 0x81);
    public static readonly Color StatusBusy = Color.FromRgb(0x25, 0x63, 0xEB);
    public static readonly Color StatusSaved = Color.FromRgb(0x05, 0x96, 0x69);
    public static readonly Color StatusError = Color.FromRgb(0xEF, 0x44, 0x44);

    public static readonly SolidColorBrush BrandBlueBrush = Freeze(new SolidColorBrush(BrandBlue));
    public static readonly SolidColorBrush BrandBlueSoftBrush = Freeze(new SolidColorBrush(BrandBlueSoft));
    public static readonly SolidColorBrush BrandBlueBorderBrush = Freeze(new SolidColorBrush(BrandBlueBorder));
    public static readonly SolidColorBrush BrandBlueFocusBrush = Freeze(new SolidColorBrush(BrandBlueFocus));
    public static readonly SolidColorBrush BorderSubtleBrush = Freeze(new SolidColorBrush(BorderSubtle));
    public static readonly SolidColorBrush BorderHoverBrush = Freeze(new SolidColorBrush(BorderHover));
    public static readonly SolidColorBrush TextPrimaryBrush = Freeze(new SolidColorBrush(TextPrimary));
    public static readonly SolidColorBrush TextSecondaryBrush = Freeze(new SolidColorBrush(TextSecondary));
    public static readonly SolidColorBrush TextMutedBrush = Freeze(new SolidColorBrush(TextMuted));
    public static readonly SolidColorBrush SurfaceBrush = Freeze(new SolidColorBrush(Surface));
    public static readonly SolidColorBrush SurfaceMutedBrush = Freeze(new SolidColorBrush(SurfaceMuted));

    /// <summary>检测系统是否开启「关闭动画效果 / 减少动态效果」或高对比度模式。</summary>
    public static bool ReduceMotion => !SystemParameters.ClientAreaAnimation || SystemParameters.HighContrast;

    public static T Freeze<T>(T freezable) where T : Freezable
    {
        if (freezable.CanFreeze) freezable.Freeze();
        return freezable;
    }

    /// <summary>创建清晰的蓝色键盘 Tab 焦点外框样式。</summary>
    public static Style CreateFocusRingStyle(CornerRadius radius)
    {
        var style = new Style(typeof(Control));
        var factory = new FrameworkElementFactory(typeof(Border));
        factory.SetValue(Border.MarginProperty, new Thickness(-2));
        factory.SetValue(Border.CornerRadiusProperty, radius);
        factory.SetValue(Border.BorderThicknessProperty, new Thickness(2));
        factory.SetValue(Border.BorderBrushProperty, BrandBlueFocusBrush);
        factory.SetValue(UIElement.IsHitTestVisibleProperty, false);
        var template = new ControlTemplate(typeof(Control)) { VisualTree = factory };
        style.Setters.Add(new Setter(Control.TemplateProperty, template));
        return style;
    }
}

/// <summary>基于 cubic-bezier(0.2, 0.8, 0.2, 1) 的轻量 WPF 动效辅助器。</summary>
internal static class WinMotion
{
    public static void AnimateDouble(
        IAnimatable target,
        DependencyProperty property,
        double to,
        double durationMs,
        Action? onCompleted = null,
        bool allowSubtleWhenReduced = false)
    {
        if (WinUiTokens.ReduceMotion)
        {
            if (allowSubtleWhenReduced && durationMs > 0)
            {
                var subtle = new DoubleAnimation(to, TimeSpan.FromMilliseconds(Math.Min(80, durationMs)))
                {
                    FillBehavior = FillBehavior.HoldEnd
                };
                if (onCompleted is not null) subtle.Completed += (_, _) => onCompleted();
                target.BeginAnimation(property, subtle);
                return;
            }
            target.BeginAnimation(property, null);
            if (target is DependencyObject dobj) dobj.SetValue(property, to);
            onCompleted?.Invoke();
            return;
        }

        var kf = new DoubleAnimationUsingKeyFrames { FillBehavior = FillBehavior.HoldEnd };
        kf.KeyFrames.Add(new SplineDoubleKeyFrame(to, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(durationMs)), WinUiTokens.SmoothSpline));
        if (onCompleted is not null) kf.Completed += (_, _) => onCompleted();
        target.BeginAnimation(property, kf);
    }

    public static void AnimateColor(
        SolidColorBrush brush,
        Color to,
        double durationMs)
    {
        if (brush.IsFrozen) return;
        if (WinUiTokens.ReduceMotion)
        {
            brush.BeginAnimation(SolidColorBrush.ColorProperty, null);
            brush.Color = to;
            return;
        }
        var kf = new ColorAnimationUsingKeyFrames { FillBehavior = FillBehavior.HoldEnd };
        kf.KeyFrames.Add(new SplineColorKeyFrame(to, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(durationMs)), WinUiTokens.SmoothSpline));
        brush.BeginAnimation(SolidColorBrush.ColorProperty, kf);
    }

    public static void StartBreathOpacity(UIElement target, double minOpacity = 0.62, double maxOpacity = 1.0, double periodMs = 950)
    {
        if (WinUiTokens.ReduceMotion)
        {
            target.BeginAnimation(UIElement.OpacityProperty, null);
            target.Opacity = maxOpacity;
            return;
        }
        var anim = new DoubleAnimation(maxOpacity, minOpacity, TimeSpan.FromMilliseconds(periodMs))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
        };
        target.BeginAnimation(UIElement.OpacityProperty, anim);
    }

    public static void StopOpacityAnimation(UIElement target, double to = 1.0, double durationMs = WinUiTokens.StateMs)
    {
        AnimateDouble(target, UIElement.OpacityProperty, to, durationMs, allowSubtleWhenReduced: true);
    }

    public static void AttachPressScale(FrameworkElement el, double pressedScale = 0.98)
    {
        if (el.RenderTransform is not ScaleTransform)
        {
            el.RenderTransformOrigin = new Point(0.5, 0.5);
            el.RenderTransform = new ScaleTransform(1.0, 1.0);
        }
        el.PreviewMouseLeftButtonDown += (_, _) =>
        {
            if (!el.IsEnabled || WinUiTokens.ReduceMotion) return;
            if (el.RenderTransform is ScaleTransform st)
            {
                AnimateDouble(st, ScaleTransform.ScaleXProperty, pressedScale, 100);
                AnimateDouble(st, ScaleTransform.ScaleYProperty, pressedScale, 100);
            }
        };
        void Reset()
        {
            if (el.RenderTransform is ScaleTransform st)
            {
                AnimateDouble(st, ScaleTransform.ScaleXProperty, 1.0, 120);
                AnimateDouble(st, ScaleTransform.ScaleYProperty, 1.0, 120);
            }
        }
        el.PreviewMouseLeftButtonUp += (_, _) => Reset();
        el.MouseLeave += (_, _) => Reset();
    }
}

/// <summary>轻量矢量线框图标库（24×24 viewBox，统一描边风格，无外部图片依赖）。</summary>
internal static class WinIcons
{
    public const string Doc = "M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z M14 2v6h6 M8 13h8 M8 17h5";
    public const string Folder = "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z";
    public const string Layers = "M12 2L2 7l10 5 10-5-10-5z M2 12l10 5 10-5 M2 17l10 5 10-5";
    public const string EditPen = "M12 20h9 M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4Z";
    public const string Split = "M16 3h5v5 M8 3H3v5 M21 3l-7 7 M3 3l7 7 M12 12v9";
    public const string Image = "M4 5h16a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1z M8.5 10a1.5 1.5 0 1 0 0-3 1.5 1.5 0 0 0 0 3z M21 15l-5-5L5 19";
    public const string Compress = "M4 14h6v6 M20 10h-6V4 M14 10l7-7 M3 21l7-7";
    public const string Annotate = "M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z M8 9h8 M8 13h5";
    public const string TypeT = "M4 7V4h16v3 M9 20h6 M12 4v16";
    public const string Printer = "M6 9V3h12v6 M6 18H4a2 2 0 0 1-2-2v-5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-2 M6 14h12v7H6z";
    public const string Grid4 = "M4 4h6v6H4z M14 4h6v6h-6z M4 14h6v6H4z M14 14h6v6h-6z";
    public const string Sparkle = "M12 3l1.9 5.3L19 10.2l-5.1 1.9L12 17.4l-1.9-5.3L5 10.2l5.1-1.9L12 3z M19 16l.8 2.2L22 19l-2.2.8L19 22l-.8-2.2L16 19l2.2-.8L19 16z";
    public const string Undo = "M9 14L4 9l5-5 M20 20v-7a4 4 0 0 0-4-4H4";
    public const string Redo = "M15 14l5-5-5-5 M4 20v-7a4 4 0 0 1 4-4h12";
    public const string Save = "M19 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h11l5 5v11a2 2 0 0 1-2 2z M17 21v-8H7v8 M7 3v5h8";
    public const string SaveAs = "M17 3H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h8 M17 3l4 4v5 M7 3v4h8 M18 14v6 M15 17h6";
    public const string Upload = "M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z M14 2v6h6 M12 18v-6 M9 15l3-3 3 3";
    public const string Wrench = "M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.77-3.77a6 6 0 0 1-7.94 7.94l-6.91 6.91a2.12 2.12 0 0 1-3-3l6.91-6.91a6 6 0 0 1 7.94-7.94l-3.76 3.76z";
    public const string Crop = "M6 2v14a2 2 0 0 0 2 2h14 M18 22V8a2 2 0 0 0-2-2H2";
    public const string Resize = "M15 3h6v6 M9 21H3v-6 M21 3l-7 7 M3 21l7-7";
    public const string NUp = "M4 4h16v16H4z M12 4v16 M4 12h16";
    public const string Book = "M2 4h8a2 2 0 0 1 2 2v14a2 2 0 0 0-2-2H2z M22 4h-8a2 2 0 0 0-2 2v14a2 2 0 0 1 2-2h8z";
    public const string Halve = "M4 5h16v14H4z M12 2v20";
    public const string Color = "M12 21a9 9 0 1 1 9-9c0 2.5-2 4-4 4h-2a2 2 0 0 0-2 2v1a2 2 0 0 1-1 2z M8 10h.01 M11 7h.01 M15 8h.01";
    public const string Drop = "M12 2.7l5.7 5.7a8 8 0 1 1-11.4 0L12 2.7z";
    public const string HeaderFooter = "M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z M7 7h10 M7 17h10";
    public const string Bookmark = "M19 21l-7-5-7 5V5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2z";
    public const string Stamp = "M12 3a3 3 0 0 0-2 5.2L9 13h6l-1-4.8A3 3 0 0 0 12 3z M5 16h14v3H5z M4 21h16";
    public const string Lock = "M5 11h14a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2z M7 11V7a5 5 0 0 1 10 0v4";
    public const string Redact = "M3 5h18v14H3z M6 9h12v6H6z";
    public const string Trash = "M3 6h18 M8 6V4h8v2 M6 6l1 14a2 2 0 0 0 2 2h6a2 2 0 0 0 2-2l1-14";
    public const string Scan = "M4 7V4h3 M17 4h3v3 M20 17v3h-3 M7 20H4v-3 M4 12h16";
    public const string Search = "M11 19a8 8 0 1 0 0-16 8 8 0 0 0 0 16z M21 21l-4.35-4.35";
    public const string Close = "M18 6L6 18 M6 6l12 12";
    public const string ChevronRight = "M9 18l6-6-6-6";
    public const string ChevronDown = "M6 9l6 6 6-6";
    public const string Info = "M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z M12 16v-4 M12 8h.01";
    public const string Settings = "M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9c.26.6.77 1.02 1.4 1.09H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z";
    public const string Chart = "M18 20V10 M12 20V4 M6 20v-6";
    public const string Compare = "M4 4h7v16H4z M13 4h7v16h-7z";
    public const string Table = "M3 5h18v14H3z M3 10h18 M9 10v9";
    public const string Moon = "M21 12.8A9 9 0 1 1 11.2 3 7 7 0 0 0 21 12.8z";
    public const string Menu = "M4 6h16 M4 12h16 M4 18h16";
    public const string Overflow = "M7 8l4 4-4 4 M13 8l4 4-4 4";
    public const string ImportDoc = "M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z M14 2v6h6 M12 12v6 M9 15l3 3 3-3";

    public static Viewbox MakeIcon(string pathData, Brush stroke, double size = 16, double strokeThickness = 1.8)
    {
        var path = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse(pathData),
            Stroke = stroke,
            StrokeThickness = strokeThickness,
            StrokeLineJoin = PenLineJoin.Round,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            Fill = Brushes.Transparent,
            Width = 24,
            Height = 24
        };
        var canvas = new Canvas { Width = 24, Height = 24 };
        canvas.Children.Add(path);
        return new Viewbox
        {
            Width = size,
            Height = size,
            Stretch = Stretch.Uniform,
            Child = canvas
        };
    }

    public static Border MakeIconBadge(string pathData, Color bgColor, Color strokeColor, double boxSize = 32, double iconSize = 17, double cornerRadius = 8)
    {
        return new Border
        {
            Width = boxSize,
            Height = boxSize,
            CornerRadius = new CornerRadius(cornerRadius),
            Background = WinUiTokens.Freeze(new SolidColorBrush(bgColor)),
            Child = MakeIcon(pathData, WinUiTokens.Freeze(new SolidColorBrush(strokeColor)), iconSize, 1.85),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        };
    }
}

// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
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
    public static readonly Color SurfaceSubtle = Color.FromRgb(0xF8, 0xFA, 0xFC);
    public static readonly Color SurfaceMuted = Color.FromRgb(0xF1, 0xF5, 0xF9);
    public static readonly Color BorderSubtle = Color.FromRgb(0xE5, 0xEA, 0xF2);
    public static readonly Color BorderDefault = Color.FromRgb(0xE2, 0xE8, 0xF0);
    public static readonly Color BorderStrong = Color.FromRgb(0xCB, 0xD5, 0xE1);
    public static readonly Color BorderHover = Color.FromRgb(0x93, 0xC5, 0xFD);
    public static readonly Color DividerLine = Color.FromRgb(0xF1, 0xF5, 0xF9);

    public static readonly Color TextPrimary = Color.FromRgb(0x0F, 0x17, 0x2A);
    public static readonly Color TextSecondary = Color.FromRgb(0x47, 0x55, 0x69);
    public static readonly Color TextMuted = Color.FromRgb(0x64, 0x74, 0x8B);
    public static readonly Color TextPlaceholder = Color.FromRgb(0x94, 0xA3, 0xB8);

    public static readonly Color AmberBg = Color.FromRgb(0xFE, 0xF3, 0xC7);
    public static readonly Color AmberBorder = Color.FromRgb(0xFD, 0xE6, 0x8A);
    public static readonly Color AmberText = Color.FromRgb(0xB4, 0x53, 0x09);

    public static readonly Color SuccessBg = Color.FromRgb(0xEC, 0xFD, 0xF5);
    public static readonly Color SuccessBorder = Color.FromRgb(0xBB, 0xF7, 0xD0);
    public static readonly Color SuccessText = Color.FromRgb(0x04, 0x78, 0x57);

    public static readonly Color AiBg = Color.FromRgb(0xF5, 0xF3, 0xFF);
    public static readonly Color AiBorder = Color.FromRgb(0xDD, 0xD6, 0xFE);
    public static readonly Color AiText = Color.FromRgb(0x6D, 0x28, 0xD9);

    public static readonly Color StatusReady = Color.FromRgb(0x10, 0xB9, 0x81);
    public static readonly Color StatusBusy = Color.FromRgb(0x25, 0x63, 0xEB);
    public static readonly Color StatusSaved = Color.FromRgb(0x05, 0x96, 0x69);
    public static readonly Color StatusError = Color.FromRgb(0xEF, 0x44, 0x44);

    public static readonly SolidColorBrush BrandBlueBrush = Freeze(new SolidColorBrush(BrandBlue));
    public static readonly SolidColorBrush BrandBlueHoverBrush = Freeze(new SolidColorBrush(BrandBlueHover));
    public static readonly SolidColorBrush BrandBlueSoftBrush = Freeze(new SolidColorBrush(BrandBlueSoft));
    public static readonly SolidColorBrush BrandBlueBorderBrush = Freeze(new SolidColorBrush(BrandBlueBorder));
    public static readonly SolidColorBrush BrandBlueFocusBrush = Freeze(new SolidColorBrush(BrandBlueFocus));
    public static readonly SolidColorBrush BorderSubtleBrush = Freeze(new SolidColorBrush(BorderSubtle));
    public static readonly SolidColorBrush BorderDefaultBrush = Freeze(new SolidColorBrush(BorderDefault));
    public static readonly SolidColorBrush BorderStrongBrush = Freeze(new SolidColorBrush(BorderStrong));
    public static readonly SolidColorBrush BorderHoverBrush = Freeze(new SolidColorBrush(BorderHover));
    public static readonly SolidColorBrush DividerLineBrush = Freeze(new SolidColorBrush(DividerLine));
    public static readonly SolidColorBrush TextPrimaryBrush = Freeze(new SolidColorBrush(TextPrimary));
    public static readonly SolidColorBrush TextSecondaryBrush = Freeze(new SolidColorBrush(TextSecondary));
    public static readonly SolidColorBrush TextMutedBrush = Freeze(new SolidColorBrush(TextMuted));
    public static readonly SolidColorBrush TextPlaceholderBrush = Freeze(new SolidColorBrush(TextPlaceholder));
    public static readonly SolidColorBrush CanvasBgBrush = Freeze(new SolidColorBrush(CanvasBg));
    public static readonly SolidColorBrush SurfaceBrush = Freeze(new SolidColorBrush(Surface));
    public static readonly SolidColorBrush SurfaceSubtleBrush = Freeze(new SolidColorBrush(SurfaceSubtle));
    public static readonly SolidColorBrush SurfaceMutedBrush = Freeze(new SolidColorBrush(SurfaceMuted));
    public static readonly SolidColorBrush AmberBgBrush = Freeze(new SolidColorBrush(AmberBg));
    public static readonly SolidColorBrush AmberBorderBrush = Freeze(new SolidColorBrush(AmberBorder));
    public static readonly SolidColorBrush AmberTextBrush = Freeze(new SolidColorBrush(AmberText));
    public static readonly SolidColorBrush SuccessBgBrush = Freeze(new SolidColorBrush(SuccessBg));
    public static readonly SolidColorBrush SuccessBorderBrush = Freeze(new SolidColorBrush(SuccessBorder));
    public static readonly SolidColorBrush SuccessTextBrush = Freeze(new SolidColorBrush(SuccessText));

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
    public const string Sliders = "M4 21v-7 M4 10V3 M12 21v-9 M12 8V3 M20 21v-5 M20 12V3 M1 14h6 M9 8h6 M17 16h6";
    public const string RichMediaVideo = "M15 10l4.553-2.276A1 1 0 0 1 21 8.618v6.764a1 1 0 0 1-1.447.894L15 14M5 18h8a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2z";
    public const string RichMediaSound = "M11 5L6 9H2v6h4l5 4V5z M15.54 8.46a5 5 0 0 1 0 7.07 M19.07 4.93a10 10 0 0 1 0 14.14";
    public const string RichMedia3D = "M21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16z M3.27 6.96L12 12.01l8.73-5.05 M12 22.08V12";
    public const string Pointer = "M4 4l7.07 16.97 2.51-7.39 7.39-2.51L4 4z M13 13l6 6";
    public const string Refresh = "M21 12a9 9 0 1 1-2.64-6.36L21 8 M21 3v5h-5";
    public const string Keyboard = "M3 6h18a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H3a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2z M6 10h.01 M10 10h.01 M14 10h.01 M18 10h.01 M7 14h10";
    public const string EyeOff = "M17.94 17.94A10.07 10.07 0 0 1 12 20c-7 0-11-8-11-8a18.45 18.45 0 0 1 5.06-5.94 M9.9 4.24A9.12 9.12 0 0 1 12 4c7 0 11 8 11 8a18.5 18.5 0 0 1-2.16 3.19 M1 1l22 22";
    public const string RotateCcw = "M3 12a9 9 0 1 0 3-6.7L3 8 M3 3v5h5";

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

/// <summary>
/// Windows 三端（主界面 / 二级工具面板 / 设置与快捷键页）统一复用的基础控件工厂。
/// 所有按钮显式设置 Style = null 并使用自定义 ControlTemplate，彻底隔离 WPF-UI 全局隐式 Button 样式
/// （例如 HorizontalAlignment=Left 导致的卡片 hug-content 宽度参差与禁用灰雾）。
/// </summary>
internal static class WinUiControls
{
    public static ControlTemplate CreateRoundedButtonTemplate(
        CornerRadius radius,
        HorizontalAlignment contentHAlign = HorizontalAlignment.Center,
        VerticalAlignment contentVAlign = VerticalAlignment.Center)
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, radius);
        border.SetBinding(Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        border.SetBinding(Border.BorderBrushProperty, new System.Windows.Data.Binding("BorderBrush") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        border.SetBinding(Border.BorderThicknessProperty, new System.Windows.Data.Binding("BorderThickness") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });
        border.SetBinding(Border.PaddingProperty, new System.Windows.Data.Binding("Padding") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.TemplatedParent) });

        var cp = new FrameworkElementFactory(typeof(ContentPresenter));
        cp.SetValue(FrameworkElement.HorizontalAlignmentProperty, contentHAlign);
        cp.SetValue(FrameworkElement.VerticalAlignmentProperty, contentVAlign);
        border.AppendChild(cp);

        return new ControlTemplate(typeof(Button)) { VisualTree = border };
    }

    public static ControlTemplate CreateBareTextBoxTemplate()
    {
        var host = new FrameworkElementFactory(typeof(ScrollViewer));
        host.Name = "PART_ContentHost";
        host.SetValue(FrameworkElement.MarginProperty, new Thickness(0));
        host.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        return new ControlTemplate(typeof(TextBox)) { VisualTree = host };
    }

    public static Button MakePrimaryButton(string text, RoutedEventHandler? onClick = null, double radius = 9, Thickness? padding = null)
    {
        var bg = new SolidColorBrush(WinUiTokens.BrandBlue);
        var btn = new Button
        {
            Style = null,
            Content = text,
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = Brushes.White,
            Background = bg,
            BorderBrush = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Padding = padding ?? new Thickness(22, 8, 22, 8),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Cursor = System.Windows.Input.Cursors.Hand,
            FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(radius)),
            Template = CreateRoundedButtonTemplate(new CornerRadius(radius))
        };
        btn.MouseEnter += (_, _) => { if (btn.IsEnabled) WinMotion.AnimateColor(bg, WinUiTokens.BrandBlueHover, WinUiTokens.MicroMs); };
        btn.MouseLeave += (_, _) => WinMotion.AnimateColor(bg, WinUiTokens.BrandBlue, WinUiTokens.MicroMs);
        btn.IsEnabledChanged += (_, _) => btn.Opacity = btn.IsEnabled ? 1.0 : 0.48;
        if (onClick is not null) btn.Click += onClick;
        WinMotion.AttachPressScale(btn, 0.98);
        return btn;
    }

    public static Button MakeSecondaryButton(string text, RoutedEventHandler? onClick = null, string? iconPath = null, double radius = 9, Thickness? padding = null)
    {
        var bg = new SolidColorBrush(Colors.White);
        var border = new SolidColorBrush(WinUiTokens.BorderDefault);
        object content;
        if (!string.IsNullOrEmpty(iconPath))
        {
            var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var ic = WinIcons.MakeIcon(iconPath, WinUiTokens.TextSecondaryBrush, 14, 1.85);
            ic.Margin = new Thickness(0, 0, 6, 0);
            ic.VerticalAlignment = VerticalAlignment.Center;
            sp.Children.Add(ic);
            sp.Children.Add(new TextBlock { Text = text, VerticalAlignment = VerticalAlignment.Center });
            content = sp;
        }
        else
        {
            content = text;
        }
        var btn = new Button
        {
            Style = null,
            Content = content,
            FontSize = 12.5,
            FontWeight = FontWeights.Medium,
            Foreground = WinUiTokens.TextPrimaryBrush,
            Background = bg,
            BorderBrush = border,
            BorderThickness = new Thickness(1),
            Padding = padding ?? new Thickness(14, 7, 14, 7),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Cursor = System.Windows.Input.Cursors.Hand,
            FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(radius)),
            Template = CreateRoundedButtonTemplate(new CornerRadius(radius))
        };
        btn.MouseEnter += (_, _) =>
        {
            if (!btn.IsEnabled) return;
            WinMotion.AnimateColor(bg, WinUiTokens.SurfaceSubtle, WinUiTokens.MicroMs);
            WinMotion.AnimateColor(border, WinUiTokens.BorderStrong, WinUiTokens.MicroMs);
        };
        btn.MouseLeave += (_, _) =>
        {
            WinMotion.AnimateColor(bg, Colors.White, WinUiTokens.MicroMs);
            WinMotion.AnimateColor(border, WinUiTokens.BorderDefault, WinUiTokens.MicroMs);
        };
        btn.IsEnabledChanged += (_, _) => btn.Opacity = btn.IsEnabled ? 1.0 : 0.48;
        if (onClick is not null) btn.Click += onClick;
        WinMotion.AttachPressScale(btn, 0.98);
        return btn;
    }

    public static Button MakeIconCloseButton(string tooltip, Action onClick)
    {
        var bg = new SolidColorBrush(WinUiTokens.SurfaceSubtle);
        var border = new SolidColorBrush(WinUiTokens.BorderDefault);
        var btn = new Button
        {
            Style = null,
            Width = 34,
            Height = 34,
            Background = bg,
            BorderBrush = border,
            BorderThickness = new Thickness(1),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Cursor = System.Windows.Input.Cursors.Hand,
            ToolTip = tooltip,
            FocusVisualStyle = WinUiTokens.CreateFocusRingStyle(new CornerRadius(10)),
            Template = CreateRoundedButtonTemplate(new CornerRadius(10)),
            Content = WinIcons.MakeIcon(WinIcons.Close, WinUiTokens.TextSecondaryBrush, 15, 2.0)
        };
        btn.MouseEnter += (_, _) =>
        {
            WinMotion.AnimateColor(bg, WinUiTokens.SurfaceMuted, WinUiTokens.MicroMs);
            WinMotion.AnimateColor(border, WinUiTokens.BorderStrong, WinUiTokens.MicroMs);
        };
        btn.MouseLeave += (_, _) =>
        {
            WinMotion.AnimateColor(bg, WinUiTokens.SurfaceSubtle, WinUiTokens.MicroMs);
            WinMotion.AnimateColor(border, WinUiTokens.BorderDefault, WinUiTokens.MicroMs);
        };
        btn.Click += (_, _) => onClick();
        WinMotion.AttachPressScale(btn, 0.94);
        return btn;
    }

    public static Border MakeSearchBox(string placeholder, out TextBox textBox, out TextBlock placeholderTb, string? rightBadgeText = null, double height = 36)
    {
        var borderBrush = new SolidColorBrush(WinUiTokens.BorderDefault);
        var shell = new Border
        {
            Height = height,
            CornerRadius = new CornerRadius(10),
            Background = Colors.White.Equals(WinUiTokens.Surface) ? WinUiTokens.SurfaceBrush : WinUiTokens.SurfaceSubtleBrush,
            BorderBrush = borderBrush,
            BorderThickness = new Thickness(1),
            Padding = new Thickness(10, 0, 8, 0)
        };
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var icon = WinIcons.MakeIcon(WinIcons.Search, WinUiTokens.TextPlaceholderBrush, 15, 1.9);
        icon.VerticalAlignment = VerticalAlignment.Center;
        icon.Margin = new Thickness(0, 0, 8, 0);
        Grid.SetColumn(icon, 0);
        grid.Children.Add(icon);

        var inputHost = new Grid { VerticalAlignment = VerticalAlignment.Center };
        var ph = new TextBlock
        {
            Text = placeholder,
            FontSize = 12.5,
            Foreground = WinUiTokens.TextPlaceholderBrush,
            IsHitTestVisible = false,
            VerticalAlignment = VerticalAlignment.Center
        };
        var tb = new TextBox
        {
            Style = null,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            FontSize = 12.5,
            Foreground = WinUiTokens.TextPrimaryBrush,
            CaretBrush = WinUiTokens.TextPrimaryBrush,
            VerticalContentAlignment = VerticalAlignment.Center,
            Padding = new Thickness(0),
            FocusVisualStyle = null,
            Template = CreateBareTextBoxTemplate()
        };
        tb.TextChanged += (_, _) => ph.Visibility = string.IsNullOrEmpty(tb.Text) ? Visibility.Visible : Visibility.Collapsed;
        tb.GotFocus += (_, _) => WinMotion.AnimateColor(borderBrush, WinUiTokens.BrandBlueFocus, WinUiTokens.MicroMs);
        tb.LostFocus += (_, _) => WinMotion.AnimateColor(borderBrush, WinUiTokens.BorderDefault, WinUiTokens.MicroMs);
        inputHost.Children.Add(ph);
        inputHost.Children.Add(tb);
        Grid.SetColumn(inputHost, 1);
        grid.Children.Add(inputHost);

        if (!string.IsNullOrEmpty(rightBadgeText))
        {
            var badge = new Border
            {
                Background = WinUiTokens.SurfaceSubtleBrush,
                BorderBrush = WinUiTokens.BorderDefaultBrush,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(6, 2, 6, 2),
                Margin = new Thickness(6, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = rightBadgeText,
                    FontSize = 10,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = WinUiTokens.TextMutedBrush
                }
            };
            Grid.SetColumn(badge, 2);
            grid.Children.Add(badge);
        }

        shell.Child = grid;
        textBox = tb;
        placeholderTb = ph;
        return shell;
    }

    public static Border MakePillBadge(string text, Color bg, Color fg, Color? border = null, double fontSize = 11)
    {
        return new Border
        {
            Padding = new Thickness(8, 2, 8, 2),
            CornerRadius = new CornerRadius(10),
            Background = WinUiTokens.Freeze(new SolidColorBrush(bg)),
            BorderBrush = border.HasValue ? WinUiTokens.Freeze(new SolidColorBrush(border.Value)) : Brushes.Transparent,
            BorderThickness = new Thickness(border.HasValue ? 1 : 0),
            VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock
            {
                Text = text,
                FontSize = fontSize,
                FontWeight = FontWeights.SemiBold,
                Foreground = WinUiTokens.Freeze(new SolidColorBrush(fg)),
                VerticalAlignment = VerticalAlignment.Center
            }
        };
    }

    public static Border MakeDocRequiredBadge() =>
        MakePillBadge("需打开文档", WinUiTokens.AmberBg, WinUiTokens.AmberText, WinUiTokens.AmberBorder, 10.5);

    /// <summary>把「Ctrl+Shift+M」渲染为独立圆角按键键帽行（与设置页设计稿一致）。</summary>
    public static StackPanel MakeKeyCapRow(string displayString)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var parts = displayString.Split('+', StringSplitOptions.RemoveEmptyEntries);
        for (var i = 0; i < parts.Length; i++)
        {
            if (i > 0)
            {
                row.Children.Add(new TextBlock
                {
                    Text = "+",
                    FontSize = 11.5,
                    Foreground = WinUiTokens.TextPlaceholderBrush,
                    Margin = new Thickness(4, 0, 4, 0),
                    VerticalAlignment = VerticalAlignment.Center
                });
            }
            var keyText = parts[i].Trim();
            row.Children.Add(new Border
            {
                MinWidth = 26,
                Padding = new Thickness(8, 3, 8, 3),
                CornerRadius = new CornerRadius(6),
                Background = WinUiTokens.SurfaceBrush,
                BorderBrush = WinUiTokens.BorderStrongBrush,
                BorderThickness = new Thickness(1),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = keyText,
                    FontFamily = new FontFamily("Consolas, Segoe UI, Microsoft YaHei UI"),
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = WinUiTokens.TextPrimaryBrush,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                }
            });
        }
        return row;
    }
}

/// <summary>
/// 统一应用品牌图标加载器：
/// - 界面 Logo 直接使用透明底高清原图 gerbeepdf_icon_1024.png（不额外加白底/黑底或重绘）；
/// - 窗口标题栏、任务栏与系统托盘图标直接使用全规格 AppIcon.ico（16–256px）。
/// </summary>
internal static class AppBrandIcons
{
    private static readonly Uri BrandPngPackUri = new("pack://application:,,,/assets/app-icon/gerbeepdf_icon_1024.png", UriKind.Absolute);
    private static readonly Uri AppIcoPackUri = new("pack://application:,,,/assets/app-icon/AppIcon.ico", UriKind.Absolute);
    private static ImageSource? _cachedBrandPng;
    private static ImageSource? _cachedWindowIcon;

    public static ImageSource? GetBrandPng()
    {
        if (_cachedBrandPng is not null) return _cachedBrandPng;
        try
        {
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.UriSource = BrandPngPackUri;
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.EndInit();
            bmp.Freeze();
            _cachedBrandPng = bmp;
            return _cachedBrandPng;
        }
        catch { }

        try
        {
            var diskPath = System.IO.Path.Combine(AppContext.BaseDirectory, "assets", "app-icon", "gerbeepdf_icon_1024.png");
            if (System.IO.File.Exists(diskPath))
            {
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.UriSource = new Uri(diskPath, UriKind.Absolute);
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.EndInit();
                bmp.Freeze();
                _cachedBrandPng = bmp;
                return _cachedBrandPng;
            }
        }
        catch { }

        return null;
    }

    public static ImageSource? GetWindowIcon()
    {
        if (_cachedWindowIcon is not null) return _cachedWindowIcon;
        try
        {
            var frame = BitmapFrame.Create(AppIcoPackUri, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
            frame.Freeze();
            _cachedWindowIcon = frame;
            return _cachedWindowIcon;
        }
        catch { }

        try
        {
            var diskPath = System.IO.Path.Combine(AppContext.BaseDirectory, "assets", "app-icon", "AppIcon.ico");
            if (System.IO.File.Exists(diskPath))
            {
                var frame = BitmapFrame.Create(new Uri(diskPath, UriKind.Absolute), BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                frame.Freeze();
                _cachedWindowIcon = frame;
                return _cachedWindowIcon;
            }
        }
        catch { }

        return GetBrandPng();
    }

    public static Image CreateBrandImage(double size, Thickness? margin = null)
    {
        var img = new Image
        {
            Source = GetBrandPng(),
            Width = size,
            Height = size,
            Stretch = Stretch.Uniform,
            UseLayoutRounding = true,
            SnapsToDevicePixels = true,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        };
        if (margin.HasValue) img.Margin = margin.Value;
        RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
        return img;
    }

    /// <summary>加载按系统托盘小图标精确尺寸匹配的多规格 .ico（优先资源内 AppIcon.ico，保证 16/24/32px 锐利清晰）。</summary>
    public static System.Drawing.Icon? CreateTrayIcon()
    {
        var smallSize = System.Windows.Forms.SystemInformation.SmallIconSize;
        try
        {
            var info = Application.GetResourceStream(AppIcoPackUri);
            if (info?.Stream is not null)
            {
                using var stream = info.Stream;
                return new System.Drawing.Icon(stream, smallSize);
            }
        }
        catch { }

        try
        {
            var diskPath = System.IO.Path.Combine(AppContext.BaseDirectory, "assets", "app-icon", "AppIcon.ico");
            if (System.IO.File.Exists(diskPath))
            {
                using var fs = System.IO.File.OpenRead(diskPath);
                return new System.Drawing.Icon(fs, smallSize);
            }
        }
        catch { }

        try
        {
            var exePath = System.Diagnostics.Process.GetCurrentProcess().MainModule?.FileName;
            if (!string.IsNullOrWhiteSpace(exePath))
                return System.Drawing.Icon.ExtractAssociatedIcon(exePath);
        }
        catch { }

        return null;
    }
}

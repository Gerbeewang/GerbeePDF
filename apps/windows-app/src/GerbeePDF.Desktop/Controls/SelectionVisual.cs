// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows;
using System.Windows.Media;

namespace GerbeePDF.Desktop.Controls;

/// <summary>
/// 单页选区高亮绘制层：使用 DrawingVisual/StreamGeometry 一次性绘制全部选区矩形，
/// 不为每个字符创建 UI 元素，IsHitTestVisible=false，与搜索高亮 Canvas 完全分离。
/// 坐标一律使用归一化 0..1（左上原点），缩放/重建后只需重设 Width/Height 并重绘。
/// </summary>
public sealed class SelectionVisual : FrameworkElement
{
    private readonly DrawingVisual _visual = new();
    private readonly VisualCollection _children;

    private IReadOnlyList<(double X, double Y, double W, double H)> _rects = Array.Empty<(double, double, double, double)>();

    public SelectionVisual()
    {
        _children = new VisualCollection(this) { _visual };
        IsHitTestVisible = false;
        SnapsToDevicePixels = true;
    }

    protected override int VisualChildrenCount => _children.Count;
    protected override Visual GetVisualChild(int index) => _children[index];

    /// <summary>选区高亮颜色（浅蓝半透明，与搜索高亮黄色区分）。</summary>
    public static readonly Color HighlightColor = Color.FromArgb(0x66, 0x3B, 0x82, 0xF6);

    public void SetRects(IReadOnlyList<(double X, double Y, double W, double H)> rects)
    {
        _rects = rects ?? Array.Empty<(double, double, double, double)>();
        Redraw();
    }

    public void Clear()
    {
        if (_rects.Count == 0) return;
        _rects = Array.Empty<(double, double, double, double)>();
        Redraw();
    }

    protected override void OnRenderSizeChanged(SizeChangedInfo sizeInfo)
    {
        base.OnRenderSizeChanged(sizeInfo);
        Redraw();
    }

    public void Redraw()
    {
        var w = ActualWidth;
        var h = ActualHeight;
        if (double.IsNaN(w) || w <= 0) w = Width;
        if (double.IsNaN(h) || h <= 0) h = Height;

        using var dc = _visual.RenderOpen();
        if (_rects.Count == 0 || w <= 0 || h <= 0) return;

        var brush = new SolidColorBrush(HighlightColor);
        brush.Freeze();
        var geo = new StreamGeometry();
        using (var ctx = geo.Open())
        {
            foreach (var r in _rects)
            {
                if (r.W <= 0 || r.H <= 0) continue;
                var rect = new Rect(r.X * w, r.Y * h, r.W * w, r.H * h);
                ctx.BeginFigure(rect.TopLeft, isFilled: true, isClosed: true);
                ctx.LineTo(rect.TopRight, isStroked: false, isSmoothJoin: false);
                ctx.LineTo(rect.BottomRight, isStroked: false, isSmoothJoin: false);
                ctx.LineTo(rect.BottomLeft, isStroked: false, isSmoothJoin: false);
            }
        }
        geo.Freeze();
        dc.DrawGeometry(brush, null, geo);
    }
}

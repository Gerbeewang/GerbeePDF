// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows.Controls;

namespace GerbeePDF.Desktop.Controls;

/// <summary>
/// 单页透明文本选择命中层：Background=Transparent 保证整页可命中；
/// 光标由 MainWindow.UpdateReaderCursor 统一控制（抓手/空格/中键平移时不进入这里）。
/// 鼠标事件由 MainWindow 在 ReaderScrollViewer 的 Preview 事件中统一路由，
/// 这样跨页拖动、页间空白、自动滚动都能落在同一套逻辑里。
/// </summary>
public sealed class PageTextHitLayer : Border
{
    public PageTextHitLayer(int pageIndex)
    {
        PageIndex = pageIndex;
        Background = System.Windows.Media.Brushes.Transparent;
        Focusable = true;
        SnapsToDevicePixels = true;
    }

    public int PageIndex { get; }
}

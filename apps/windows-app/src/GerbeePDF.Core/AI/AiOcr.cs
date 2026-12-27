// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;

namespace GerbeePDF.Core;

/// <summary>
/// 可插拔 OCR 提供者：Core 不直接依赖 GerbeePDF.Ocr，由调用方注入（Desktop/CLI 使用 Windows.Media.Ocr）。
/// </summary>
public static class AiOcrHelper
{
    /// <summary>单页 OCR 回调类型（pdf 路径、页码、密码）。</summary>
    public delegate string? OcrPageDelegate(string pdfPath, int pageIndex, string? password);
}

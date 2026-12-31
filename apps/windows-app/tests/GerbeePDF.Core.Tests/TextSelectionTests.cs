// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using GerbeePDF.Core;
using GerbeePDF.Core.TextSelection;
using GerbeePDF.Ocr;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>
/// Issue #29 测试：PDF 文本几何提取（旋转/CropBox 归一化坐标）、
/// 选择模型（拖动/双击/三击/跨行/跨页/复制文本）、OCR 词框归一化与逆旋转、空文本层降级、
/// 以及 PageTextLayerManager 的缓存/取消/代际隔离/无语言包降级。
/// </summary>
public sealed class TextSelectionTests : IDisposable
{
    private readonly string _workDir;

    public TextSelectionTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), $"gerbee-textsel-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_workDir, recursive: true); } catch { }
    }

    // MARK: - 合成 PDF 工具

    /// <summary>
    /// 用 PdfSharp 构造带英文文本的合成 PDF。
    /// 文本坐标使用 PdfSharp XGraphics 左上原点坐标（默认 MediaBox 612×792）；
    /// 可随后应用 /Rotate、CropBox、非零 MediaBox 原点来验证 PDFium 显示矩阵映射。
    /// </summary>
    private byte[] CreateTextPdf(
        double mediaW = 612,
        double mediaH = 792,
        int rotate = 0,
        PdfRectangle? cropBox = null,
        (string Text, double X, double Y, double FontPt)?[]? lines = null,
        double mediaOriginX = 0,
        double mediaOriginY = 0)
    {
        var path = Path.Combine(_workDir, $"synth-{Guid.NewGuid():N}.pdf");
        using (var doc = new PdfDocument())
        {
            var page = doc.AddPage();
            page.Width = XUnit.FromPoint(mediaW);
            page.Height = XUnit.FromPoint(mediaH);

            if (lines is not null)
            {
                WindowsCjkFontResolver.EnsureRegistered();
                using var gfx = XGraphics.FromPdfPage(page);
                foreach (var l in lines)
                {
                    if (l is null) continue;
                    var f = new XFont(WindowsCjkFontResolver.SansFamily, l.Value.FontPt, XFontStyleEx.Regular,
                        new XPdfFontOptions(PdfFontEncoding.Unicode));
                    // XGraphics 左上原点（y 向下）
                    gfx.DrawString(l.Value.Text, f, XBrushes.Black, new XPoint(l.Value.X, l.Value.Y));
                }
            }

            if (mediaOriginX != 0 || mediaOriginY != 0)
            {
                page.MediaBox = new PdfRectangle(
                    new XPoint(mediaOriginX, mediaOriginY),
                    new XPoint(mediaOriginX + mediaW, mediaOriginY + mediaH));
            }
            if (cropBox is not null)
            {
                page.CropBox = cropBox;
            }
            if (rotate != 0)
            {
                page.Rotate = rotate;
            }
            doc.Save(path);
        }
        return File.ReadAllBytes(path);
    }

    private static (double U, double V) CenterOf(PageTextLayout layout, string text)
    {
        var idx = layout.RawText.IndexOf(text, StringComparison.Ordinal);
        Assert.True(idx >= 0, $"未找到文本片段「{text}」，RawText={layout.RawText}");
        var c = layout.Chars[idx];
        return (c.X + c.W / 2, c.Y + c.H / 2);
    }

    // MARK: - PDF 文本几何坐标（0/90/180/270 旋转、CropBox、非零 MediaBox）

    [Fact]
    public void ExtractPdfTextLayout_PlainPage_NormalizesCharBoxesToTopLeftOrigin()
    {
        // 在页面上方（XGraphics 左上原点 y=60）绘制，期望归一化坐标 v 小（左上原点）
        var bytes = CreateTextPdf(lines: [("HELLO", 72, 60, 24)]);
        var layout = PdfTextGeometryExtractor.ExtractPdfTextLayout(bytes, 0);

        Assert.Equal(PageTextSource.PdfText, layout.Source);
        Assert.True(layout.HasSelectableText);
        Assert.True(layout.EffectiveCharCount >= 5);
        Assert.Contains("HELLO", layout.RawText);

        var (u, v) = CenterOf(layout, "H");
        Assert.InRange(u, 0.08, 0.30);
        Assert.InRange(v, 0.04, 0.20); // y=60 靠近顶部 → v≈0.09

        // 每个字符框在 0..1 内且有面积
        foreach (var c in layout.Chars.Where(c => c.HasBox && !c.IsWhitespace))
        {
            Assert.InRange(c.X, 0, 1);
            Assert.InRange(c.Y, 0, 1);
            Assert.InRange(c.Right, 0, 1.0001);
            Assert.InRange(c.Bottom, 0, 1.0001);
            Assert.True(c.W > 0 && c.H > 0);
        }

        // 行/词分组：5 个拉丁字母应拼成 1 个词
        Assert.Contains(layout.Words, w =>
            string.Concat(layout.Chars.Skip(w.StartCharIndex).Take(w.EndCharIndexExclusive - w.StartCharIndex).Select(c => c.Text)) == "HELLO");
    }

    [Theory]
    [InlineData(90)]
    [InlineData(180)]
    [InlineData(270)]
    public void ExtractPdfTextLayout_RotatedPage_MatchesPdfiumDisplaySize(int rotate)
    {
        var bytes = CreateTextPdf(mediaW: 612, mediaH: 792, rotate: rotate,
            lines: [("ROTATE", 100, 100, 20)]);
        var dim = PdfRenderService.GetPageDimensions(bytes, 0);
        var expected = PageDimensionInfo.FromPageBox(612, 792, rotate);
        Assert.Equal(expected.WidthPt, dim.WidthPt, 1);
        Assert.Equal(expected.HeightPt, dim.HeightPt, 1);
        // PDF 渲染位图比例与显示尺寸一致
        var bmp = PdfRenderService.RenderPageToBgra(bytes, 0, dpi: 72);
        Assert.InRange((double)bmp.Width / bmp.Height, dim.WidthPt / dim.HeightPt * 0.98, dim.WidthPt / dim.HeightPt * 1.02);

        var layout = PdfTextGeometryExtractor.ExtractPdfTextLayout(bytes, 0);
        Assert.Equal(PageTextSource.PdfText, layout.Source);
        Assert.Contains("ROTATE", layout.RawText);
        foreach (var c in layout.Chars.Where(c => c.HasBox && !c.IsWhitespace))
        {
            Assert.InRange(c.X, 0, 1);
            Assert.InRange(c.Y, 0, 1);
            Assert.InRange(c.Right, 0, 1.0001);
            Assert.InRange(c.Bottom, 0, 1.0001);
            Assert.True(c.W > 0 && c.H > 0);
        }
    }

    [Fact]
    public void ExtractPdfTextLayout_RotatedPage_MatchesPureMathDisplayTransform()
    {
        // 纯数学矩阵：原始点 (200, 300) 在 0/90/180/270 下的归一化坐标，应与 PDFium 渲染一致
        // 以页面中心为测试点，避免受文字框尺寸影响
        const double boxW = 612, boxH = 792;
        var expected = new (int Rot, double U, double V)[]
        {
            (0, 200.0 / boxW, (boxH - 300.0) / boxH),
            (90, 300.0 / boxH, 200.0 / boxW),
            (180, (boxW - 200.0) / boxW, 300.0 / boxH),
            (270, (boxH - 300.0) / boxH, (boxW - 200.0) / boxW),
        };
        foreach (var e in expected)
        {
            var (u, v) = PdfDisplayTransform.NormalizePoint(200, 300, e.Rot, 0, 0, boxW, boxH);
            Assert.Equal(e.U, u, 6);
            Assert.Equal(e.V, v, 6);
        }
        Assert.Equal((boxH, boxW), PdfDisplayTransform.DisplaySize(boxW, boxH, 90));
        Assert.Equal((boxH, boxW), PdfDisplayTransform.DisplaySize(boxW, boxH, 270));
        Assert.Equal((boxW, boxH), PdfDisplayTransform.DisplaySize(boxW, boxH, 180));
    }

    [Fact]
    public void ExtractPdfTextLayout_CropBoxOffset_MapsInsideCropToFullPage()
    {
        // MediaBox 612×792，CropBox [100,100,500,700]（宽 400 高 600）；
        // 文字绘制在 XGraphics 坐标 (120, 520) ⇒ PDF 用户空间 (120, 792-520=272)，位于 CropBox 内偏左下
        var crop = new PdfRectangle(new XPoint(100, 100), new XPoint(500, 700));
        var bytes = CreateTextPdf(mediaW: 612, mediaH: 792, cropBox: crop,
            lines: [("CROP", 120, 520, 20)]);
        var dim = PdfRenderService.GetPageDimensions(bytes, 0);
        Assert.Equal(400, dim.WidthPt, 1);
        Assert.Equal(600, dim.HeightPt, 1);

        var layout = PdfTextGeometryExtractor.ExtractPdfTextLayout(bytes, 0);
        Assert.Contains("CROP", layout.RawText);
        // x=120 相对 CropBox 左缘偏移 20/400=0.05；PDF y=272 相对 CropBox 底部 172/600≈0.287 → v≈0.713
        var (u, v) = CenterOf(layout, "C");
        Assert.InRange(u, 0.02, 0.15);
        Assert.InRange(v, 0.60, 0.85);
    }

    [Fact]
    public void ExtractPdfTextLayout_NonZeroMediaBoxOrigin_Works()
    {
        // 非零 MediaBox 原点：PdfSharp 在设置 MediaBox 前用 XGraphics 绘制，
        // 等价于普通页左上区域；验证坐标仍落在接近原点的归一化区域且不越界
        var bytes = CreateTextPdf(mediaW: 612, mediaH: 792, mediaOriginX: 100, mediaOriginY: 100,
            lines: [("ORIGIN", 172, 60, 20)]);
        var layout = PdfTextGeometryExtractor.ExtractPdfTextLayout(bytes, 0);
        Assert.Contains("ORIGIN", layout.RawText);
        var (u, v) = CenterOf(layout, "O");
        Assert.InRange(u, 0.08, 0.25);
        Assert.InRange(v, 0.02, 0.25);
    }

    [Fact]
    public void ExtractPdfTextLayout_CjkAndEnglish_ProducesWordsAndLines()
    {
        var bytes = CreateTextPdf(lines:
        [
            ("HELLO WORLD", 72, 60, 18),
            ("中文测试 ABC", 72, 110, 18),
        ]);
        var layout = PdfTextGeometryExtractor.ExtractPdfTextLayout(bytes, 0);
        Assert.True(layout.Lines.Count >= 2);
        Assert.Contains("HELLO", layout.RawText);
        Assert.Contains("WORLD", layout.RawText);
        Assert.Contains("ABC", layout.RawText);
        if (WindowsCjkFontResolver.HasCjkFontInstalled())
        {
            Assert.Contains("中", layout.RawText);
        }
        // 英文按空白拆词
        Assert.True(layout.Words.Count >= 4);
        // 复制整页文本时行间有换行
        var text = TextSelectionModel.NormalizeSelectedText(layout.RawText);
        Assert.Contains("\n", text);
        Assert.Contains("HELLO", text);
    }

    [Fact]
    public void ExtractPdfTextLayout_BlankPage_ReturnsEmptyNoText()
    {
        var bytes = CreateTextPdf(lines: null);
        var layout = PdfTextGeometryExtractor.ExtractPdfTextLayout(bytes, 0);
        Assert.False(layout.HasSelectableText);
        Assert.Equal(0, layout.EffectiveCharCount);
        Assert.False(PdfTextGeometryExtractor.HasUsableTextLayer(layout));
        Assert.Empty(TextSelectionModel.BuildHighlightRects(layout, 0, 0));
        Assert.Equal(string.Empty, TextSelectionModel.NormalizeSelectedText(layout.RawText));
    }

    [Fact]
    public void ExtractPdfTextLayout_BadPageIndex_ReturnsEmptyWithoutCrash()
    {
        var bytes = CreateTextPdf(lines: [("X", 72, 60, 18)]);
        var layout = PdfTextGeometryExtractor.ExtractPdfTextLayout(bytes, 99);
        Assert.Equal(PageTextSource.None, layout.Source);
        Assert.Empty(layout.Chars);
    }

    // MARK: - 选择模型（纯逻辑）

    private static PageTextLayout BuildSyntheticLayout(int pageIndex = 0, int cols = 6, int rows = 2)
    {
        var chars = new List<PageTextChar>();
        // 行 0: "ABCDEF"（每字宽 0.05、高 0.05），行 1: "GHIJKL"，两行都有词间空格
        for (var r = 0; r < rows; r++)
        {
            var y = 0.10 + r * 0.20;
            for (var c = 0; c < cols; c++)
            {
                var ch = (char)('A' + r * cols + c);
                chars.Add(new PageTextChar(
                    chars.Count, ch.ToString(),
                    0.10 + c * 0.05, y, 0.04, 0.05,
                    false, false, 0, -1, HasBox: true));
                if (c == 2)
                {
                    chars.Add(new PageTextChar(
                        chars.Count, " ", 0, 0, 0, 0,
                        true, true, 0, -1, HasBox: false));
                }
            }
            if (r < rows - 1)
            {
                chars.Add(new PageTextChar(chars.Count, "\n", 0, 0, 0, 0, true, true, 0, -1, HasBox: false));
            }
        }
        return PageTextLayout.FromChars(pageIndex, PageTextSource.PdfText, chars);
    }

    [Fact]
    public void Selection_DragForwardAndBackward_SelectsSameRangeAndText()
    {
        var layout = BuildSyntheticLayout();
        var lookup = (Func<int, PageTextLayout?>)(p => p == 0 ? layout : null);

        // 从 A 前拖到 C 后（正向）
        var m1 = new TextSelectionModel();
        Assert.True(m1.BeginDrag(layout, 0, 0.10, 0.12, extend: false));
        Assert.True(m1.DragTo(layout, 0, 0.10 + 2 * 0.05 + 0.035, 0.12));
        var text1 = m1.GetSelectedText(lookup);
        Assert.Equal("ABC", text1);

        // 反向：从 C 后拖到 A 前
        var m2 = new TextSelectionModel();
        Assert.True(m2.BeginDrag(layout, 0, 0.10 + 2 * 0.05 + 0.035, 0.12, extend: false));
        Assert.True(m2.DragTo(layout, 0, 0.10, 0.12));
        Assert.Equal(text1, m2.GetSelectedText(lookup));

        // 高亮矩形：同一行连续字符合并为 1 个矩形
        var highlights = m2.GetHighlights(lookup);
        Assert.Single(highlights);
        Assert.Single(highlights[0].Rects);
    }

    [Fact]
    public void Selection_AcrossLinesAndParagraphs_ProducesNewlines()
    {
        var layout = BuildSyntheticLayout();
        var lookup = (Func<int, PageTextLayout?>)(p => p == 0 ? layout : null);
        var m = new TextSelectionModel();
        Assert.True(m.BeginDrag(layout, 0, 0.10, 0.12, extend: false)); // A 前
        Assert.True(m.DragTo(layout, 0, 0.10 + 5 * 0.05 + 0.035, 0.32)); // 第二行 F 后
        var text = m.GetSelectedText(lookup);
        Assert.Contains("ABC", text);
        Assert.Contains("DEF", text);
        Assert.Contains("GHI", text);
        Assert.Contains("JKL", text);
        Assert.Contains("\n", text);
        // 两行各有高亮
        var hl = m.GetHighlights(lookup);
        Assert.Single(hl);
        Assert.True(hl[0].Rects.Count >= 2);
    }

    [Fact]
    public void Selection_DoubleClick_SelectsWord()
    {
        var layout = BuildSyntheticLayout();
        var lookup = (Func<int, PageTextLayout?>)(p => p == 0 ? layout : null);
        var m = new TextSelectionModel();
        // 点在第一行 C 中间（"ABC" 词）
        Assert.True(m.SelectWord(layout, 0, 0.10 + 2 * 0.05 + 0.02, 0.12));
        Assert.Equal("ABC", m.GetSelectedText(lookup));
        // 点在第二行 K 上（"JKL" 词）
        Assert.True(m.SelectWord(layout, 0, 0.10 + 4 * 0.05 + 0.02, 0.32));
        Assert.Equal("JKL", m.GetSelectedText(lookup));
    }

    [Fact]
    public void Selection_TripleClick_SelectsWholeLine()
    {
        var layout = BuildSyntheticLayout();
        var lookup = (Func<int, PageTextLayout?>)(p => p == 0 ? layout : null);
        var m = new TextSelectionModel();
        Assert.True(m.SelectLine(layout, 0, 0.10 + 1 * 0.05 + 0.02, 0.12));
        var text = m.GetSelectedText(lookup);
        Assert.Contains("ABC DEF", text);
        Assert.DoesNotContain("GHI", text);
        // 三击第二行
        Assert.True(m.SelectLine(layout, 0, 0.10 + 1 * 0.05 + 0.02, 0.32));
        text = m.GetSelectedText(lookup);
        Assert.Contains("GHI JKL", text);
        Assert.DoesNotContain("ABC", text);
    }

    [Fact]
    public void Selection_ShiftClick_ExtendsFromAnchor()
    {
        var layout = BuildSyntheticLayout();
        var lookup = (Func<int, PageTextLayout?>)(p => p == 0 ? layout : null);
        var m = new TextSelectionModel();
        Assert.True(m.BeginDrag(layout, 0, 0.10, 0.12, extend: false));
        m.EndDrag();
        Assert.True(m.ExtendTo(layout, 0, 0.10 + 3 * 0.05 + 0.035, 0.12));
        Assert.Equal("ABC D", m.GetSelectedText(lookup));
    }

    [Fact]
    public void Selection_CrossPage_ProducesOrderedRangesAndPageNewline()
    {
        var p0 = BuildSyntheticLayout(0);
        var p1 = BuildSyntheticLayout(1);
        PageTextLayout? Lookup(int p) => p == 0 ? p0 : (p == 1 ? p1 : null);
        var m = new TextSelectionModel();
        Assert.True(m.BeginDrag(p0, 0, 0.10 + 4 * 0.05 + 0.035, 0.12, extend: false)); // 第 0 页 "E" 后
        Assert.True(m.DragTo(p1, 1, 0.10 + 1 * 0.05 + 0.035, 0.12)); // 第 1 页 "B" 后
        var ranges = m.GetRanges(Lookup);
        Assert.Equal(2, ranges.Count);
        Assert.Equal(0, ranges[0].PageIndex);
        Assert.Equal(1, ranges[1].PageIndex);
        // 第 0 页从 E 后到页末：含 F/G/H/I/J/K（不跨行过滤）；第 1 页 0..B
        var text = m.GetSelectedText(Lookup);
        Assert.StartsWith("F", text);
        Assert.Contains("\n", text);
        Assert.EndsWith("AB", text);
    }

    [Fact]
    public void Selection_DragToUnloadedPage_ClampsWhenLayoutArrives()
    {
        var p0 = BuildSyntheticLayout(0);
        var p1 = BuildSyntheticLayout(1);
        var lookup = (Func<int, PageTextLayout?>)(p => p == 0 ? p0 : (p == 1 ? p1 : null));
        var m = new TextSelectionModel();
        Assert.True(m.BeginDrag(p0, 0, 0.10 + 4 * 0.05 + 0.035, 0.12, extend: false));
        Assert.True(m.DragToEdge(1, atEnd: true));
        var ranges = m.GetRanges(lookup);
        Assert.Equal(2, ranges.Count);
        Assert.Equal(0, ranges[0].PageIndex);
        Assert.Equal(1, ranges[1].PageIndex);
        Assert.Equal(p1.Chars.Count, ranges[1].EndCharIndexExclusive);

        // 中间未加载页按整页占位
        var placeholder = new TextSelectionModel();
        placeholder.SetFullPagePlaceholder(5);
        Assert.True(placeholder.HasSelection);
        Assert.Equal(5, placeholder.Anchor!.PageIndex);
        Assert.Equal(5, placeholder.Focus!.PageIndex);
    }

    [Fact]
    public void Selection_SelectAllAndPage_CoverAllCharsInOrder()
    {
        var p0 = BuildSyntheticLayout(0);
        var p1 = BuildSyntheticLayout(1);
        var dict = new Dictionary<int, PageTextLayout> { [0] = p0, [1] = p1 };
        Func<int, PageTextLayout?> lookup = p => dict.TryGetValue(p, out var l) ? l : null;

        var m = new TextSelectionModel();
        Assert.True(m.SelectPage(p0, 0));
        var pageText = m.GetSelectedText(lookup);
        Assert.Contains("ABC DEF", pageText);
        Assert.Contains("GHI JKL", pageText);
        Assert.DoesNotContain("\n\n", pageText);

        Assert.True(m.SelectAll(dict));
        var all = m.GetSelectedText(lookup);
        Assert.Contains("ABC DEF", all);
        Assert.Contains("GHI JKL", all);
        // 每页内部 1 个换行（两行之间）+ 1 个页边界换行 = 3 个换行
        Assert.Equal(3, all.Count(ch => ch == '\n'));
    }

    [Fact]
    public void Selection_EmptyOrInvalidLayout_ReturnsEmptyGracefully()
    {
        var empty = PageTextLayout.Empty(0, PageTextSource.None);
        var m = new TextSelectionModel();
        Assert.False(m.BeginDrag(empty, 0, 0.5, 0.5, extend: false));
        Assert.False(m.SelectWord(empty, 0, 0.5, 0.5));
        Assert.False(m.SelectLine(empty, 0, 0.5, 0.5));
        Assert.False(m.SelectAll(new Dictionary<int, PageTextLayout>()));
        Assert.Equal(string.Empty, m.GetSelectedText(_ => empty));
        Assert.Empty(m.GetHighlights(_ => empty));
        Assert.False(m.HasSelection);
        Assert.Null(TextSelectionModel.HitTest(null, 0, 0.5, 0.5));
    }

    [Fact]
    public void Selection_ClearAndEndDrag_Work()
    {
        var layout = BuildSyntheticLayout();
        var m = new TextSelectionModel();
        m.BeginDrag(layout, 0, 0.10, 0.12, extend: false);
        Assert.True(m.IsDragging);
        m.EndDrag();
        Assert.False(m.IsDragging);
        m.Clear();
        Assert.False(m.HasSelection);
    }

    [Fact]
    public void Selection_TextNormalization_CleansSpacesAndBlankLines()
    {
        Assert.Equal("hello world", TextSelectionModel.NormalizeSelectedText("  hello   world  "));
        Assert.Equal("a\nb", TextSelectionModel.NormalizeSelectedText("a\r\nb\r\n"));
        Assert.Equal("a\n\nb", TextSelectionModel.NormalizeSelectedText("a\n\n\n\nb"));
        Assert.Equal(string.Empty, TextSelectionModel.NormalizeSelectedText("   \n  "));
    }

    // MARK: - OCR 词框归一化 / 逆旋转 / 文本展开

    [Fact]
    public void OcrOverlay_FromPixelWords_NormalizesToUnitSquare()
    {
        // 1000×2000 位图上的两个词
        var words = new List<(string, double, double, double, double)>
        {
            ("Hello", 100, 200, 300, 80),
            ("World", 450, 200, 280, 80),
        };
        var res = OcrOverlayBuilder.FromPixelWords(
            2, words, [0, 0], [0, 1], 1000, 2000, 0, 0, "en-US");
        Assert.Equal(2, res.Words.Count);
        Assert.Equal(0.1, res.Words[0].X, 6);
        Assert.Equal(0.1, res.Words[0].Y, 6);
        Assert.Equal(0.3, res.Words[0].Width, 6);
        Assert.Equal(0.04, res.Words[0].Height, 6);
        Assert.True(res.TextAngleUsable);
        Assert.Equal(0, res.RotationAppliedDegrees);

        var layout = OcrOverlayBuilder.ToPageTextLayout(res);
        Assert.Equal(PageTextSource.Ocr, layout.Source);
        Assert.Contains("Hello", layout.RawText);
        Assert.Contains("World", layout.RawText);
        // 同一行英文词间补空格
        Assert.Contains("Hello World", layout.RawText);
        Assert.Equal("Hello World", TextSelectionModel.NormalizeSelectedText(layout.RawText));
        // 两个字词按词分组（不是拆散字母）
        Assert.Equal(2, layout.Words.Count);
        Assert.Equal(5, layout.Words[0].EndCharIndexExclusive - layout.Words[0].StartCharIndex);
    }

    [Theory]
    [InlineData(90)]
    [InlineData(180)]
    [InlineData(270)]
    public void OcrOverlay_RotationInverse_MapsWordBackToOriginalPage(int rotation)
    {
        // 旋转后图（按 RotateBgra 公式）：原图 1000×2000 → 旋转后 2000×1000（90/270）或 1000×2000（180）
        // 词框位于旋转后图左上 (0.1, 0.2, 0.3, 0.1)
        const double u = 0.1, v = 0.2, w = 0.3, h = 0.1;
        var (rotW, rotH) = rotation is 90 or 270 ? (2000, 1000) : (1000, 2000);
        var pixelWords = new List<(string, double, double, double, double)>
        {
            ("词", u * rotW, v * rotH, w * rotW, h * rotH),
        };
        var res = OcrOverlayBuilder.FromPixelWords(0, pixelWords, [0], [0], rotW, rotH, rotation, 0, "zh-Hans");
        var o = res.Words[0];
        Assert.Equal(rotation, res.RotationAppliedDegrees);

        switch (rotation)
        {
            case 90:
                // 原 (u0,v0) = (v, 1-(u+w))，尺寸 (h, w)
                Assert.Equal(v, o.X, 6);
                Assert.Equal(1 - (u + w), o.Y, 6);
                Assert.Equal(h, o.Width, 6);
                Assert.Equal(w, o.Height, 6);
                break;
            case 180:
                Assert.Equal(1 - (u + w), o.X, 6);
                Assert.Equal(1 - (v + h), o.Y, 6);
                Assert.Equal(w, o.Width, 6);
                Assert.Equal(h, o.Height, 6);
                break;
            case 270:
                Assert.Equal(1 - (v + h), o.X, 6);
                Assert.Equal(u, o.Y, 6);
                Assert.Equal(h, o.Width, 6);
                Assert.Equal(w, o.Height, 6);
                break;
        }
        Assert.InRange(o.X, 0, 1);
        Assert.InRange(o.Y, 0, 1);
        Assert.InRange(o.X + o.Width, 0, 1.0001);
        Assert.InRange(o.Y + o.Height, 0, 1.0001);
    }

    [Fact]
    public void OcrOverlay_CjkWords_NoSpaceBetweenAndNewlineBetweenLines()
    {
        var words = new List<(string, double, double, double, double)>
        {
            ("中文", 100, 100, 200, 50),
            ("识别", 320, 100, 200, 50),
            ("第二行", 100, 200, 300, 50),
        };
        var res = OcrOverlayBuilder.FromPixelWords(0, words, [0, 0, 1], [0, 1, 0], 1000, 1000, 0, 0, "zh-Hans");
        var layout = OcrOverlayBuilder.ToPageTextLayout(res);
        Assert.Equal("中文识别\n第二行", layout.RawText);
        Assert.Equal("中文识别\n第二行", TextSelectionModel.NormalizeSelectedText(layout.RawText));
    }

    [Fact]
    public void OcrOverlay_LargeTextAngle_MarksLowQuality()
    {
        var words = new List<(string, double, double, double, double)> { ("A", 10, 10, 50, 20) };
        var res = OcrOverlayBuilder.FromPixelWords(0, words, [0], [0], 100, 100, 0, 12.5, "en-US");
        Assert.False(res.TextAngleUsable);
        Assert.Equal(12.5, res.TextAngleDegrees);
        var layout = OcrOverlayBuilder.ToPageTextLayout(res);
        Assert.True(layout.IsLowQuality);
    }

    [Fact]
    public void OcrOverlay_EmptyWords_ReturnsEmptyLayout()
    {
        var res = OcrOverlayBuilder.FromPixelWords(0, [], [], [], 1000, 1000, 0, 0, "en-US");
        var layout = OcrOverlayBuilder.ToPageTextLayout(res);
        Assert.Empty(layout.Chars);
        Assert.False(layout.HasSelectableText);
    }

    // MARK: - PageTextLayerManager（缓存 / 文档切换代际 / 无语言包降级 / 文本页不 OCR）

    [Fact]
    public async Task Manager_TextPage_DoesNotCallOcr()
    {
        var bytes = CreateTextPdf(lines: [("HELLO WORLD from GerbeePDF text layer test", 72, 60, 14)]);
        var ocrCalls = 0;
        using var mgr = new PageTextLayerManager(
            ocrOverride: (b, p, pw, ct) =>
            {
                Interlocked.Increment(ref ocrCalls);
                return Task.FromResult(new OcrOverlayPageResult(p, [], "en-US", 0, true, 0));
            });
        mgr.ResetDocument(bytes, null, 1, 0, autoOcr: true);
        var layout = await WaitForLayoutAsync(mgr, 0);
        Assert.NotNull(layout);
        Assert.Equal(PageTextSource.PdfText, layout!.Source);
        Assert.True(layout.EffectiveCharCount >= 20);
        Assert.Equal(0, ocrCalls);
    }

    [Fact]
    public async Task Manager_BlankPage_RunsAutoOcrOnceAndCachesResult()
    {
        var bytes = CreateTextPdf(lines: null);
        var ocrCalls = 0;
        using var mgr = new PageTextLayerManager(
            ocrOverride: (b, p, pw, ct) =>
            {
                Interlocked.Increment(ref ocrCalls);
                var words = new List<(string, double, double, double, double)>
                {
                    ("Scanned document text content for GerbeePDF overlay", 100, 100, 800, 60),
                    ("Second line of recognized text here", 100, 220, 700, 60),
                };
                return Task.FromResult(OcrOverlayBuilder.FromPixelWords(p, words, [0, 1], [0, 0], 1000, 2000, 0, 0, "en-US"));
            });
        mgr.ResetDocument(bytes, null, 1, 0, autoOcr: true);
        var layout = await WaitForLayoutAsync(mgr, 0);
        Assert.NotNull(layout);
        Assert.Equal(PageTextSource.Ocr, layout!.Source);
        Assert.Contains("Scanned", layout.RawText);
        Assert.Contains("Second", layout.RawText);
        Assert.True(layout.EffectiveCharCount >= 50);

        mgr.RequestPage(0);
        await Task.Delay(150);
        Assert.Equal(1, ocrCalls);
    }

    [Fact]
    public async Task Manager_NoOcrLanguages_DegradesGracefullyWithoutCrash()
    {
        var bytes = CreateTextPdf(lines: null);
        using var mgr = new PageTextLayerManager(
            preferredLanguages: ["zh-Hans"],
            ocrOverride: null,
            availabilityOverride: () => Array.Empty<OcrLanguageInfo>(),
            engineFactory: _ => throw new InvalidOperationException("不应创建引擎"));
        mgr.ResetDocument(bytes, null, 1, 0, autoOcr: true);
        var layout = await WaitForLayoutAsync(mgr, 0);
        Assert.NotNull(layout);
        Assert.False(layout!.HasSelectableText);
        var state = mgr.GetState();
        Assert.True(state.IsComplete);
        Assert.True(state.OcrUnavailable);
        Assert.Equal(0, state.OcrDonePages);
    }

    [Fact]
    public async Task Manager_NoOcrLanguages_TextPagesStillSelectable()
    {
        var bytes = CreateTextPdf(lines: [("Selectable PDF text even without OCR language pack", 72, 60, 14)]);
        using var mgr = new PageTextLayerManager(
            preferredLanguages: ["zh-Hans"],
            ocrOverride: null,
            availabilityOverride: () => Array.Empty<OcrLanguageInfo>(),
            engineFactory: _ => throw new InvalidOperationException("文本页不应初始化 OCR"));
        mgr.ResetDocument(bytes, null, 1, 0, autoOcr: true);
        var layout = await WaitForLayoutAsync(mgr, 0);
        Assert.NotNull(layout);
        Assert.Equal(PageTextSource.PdfText, layout!.Source);
        Assert.True(layout.HasSelectableText);
    }

    [Fact]
    public async Task Manager_DocumentSwitch_DiscardsStaleGenerationResults()
    {
        var docA = CreateTextPdf(lines: null);
        var docB = CreateTextPdf(lines: [("Document B has plenty of selectable PDF text content here", 72, 60, 14)]);
        var gate = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var started = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var callCount = 0;

        using var mgr = new PageTextLayerManager(
            ocrOverride: async (b, p, pw, ct) =>
            {
                Interlocked.Increment(ref callCount);
                started.TrySetResult(true);
                await gate.Task.ConfigureAwait(false);
                // 旧文档 A 的 OCR 返回（应被代际检查丢弃）
                var words = new List<(string, double, double, double, double)> { ("STALE", 10, 10, 400, 60) };
                return OcrOverlayBuilder.FromPixelWords(p, words, [0], [0], 1000, 1000, 0, 0, "en-US");
            });

        mgr.ResetDocument(docA, null, 1, 0, autoOcr: true);
        await Task.WhenAny(started.Task, Task.Delay(5000));

        // 切换到新文档（B 是文本页，立即就绪；旧 OCR 结果必须被丢弃）
        mgr.ResetDocument(docB, null, 1, 0, autoOcr: true);
        gate.SetResult(true);
        var layoutB = await WaitForLayoutAsync(mgr, 0);
        await Task.Delay(300);

        Assert.NotNull(layoutB);
        Assert.Equal(PageTextSource.PdfText, layoutB!.Source);
        Assert.DoesNotContain("STALE", layoutB.RawText);
        Assert.NotNull(mgr.TryGetLayout(0));
        Assert.Equal(PageTextSource.PdfText, mgr.TryGetLayout(0)!.Source);
    }

    [Fact]
    public async Task Manager_ManualRequestPage_TriggersSinglePageLoad()
    {
        var bytes = CreateTextPdf(lines: null);
        var calls = 0;
        using var mgr = new PageTextLayerManager(
            ocrOverride: (b, p, pw, ct) =>
            {
                Interlocked.Increment(ref calls);
                var words = new List<(string, double, double, double, double)>
                {
                    ("Manual page request should trigger OCR overlay for selection", 10, 10, 850, 60),
                };
                return Task.FromResult(OcrOverlayBuilder.FromPixelWords(p, words, [0], [0], 1000, 1000, 0, 0, "en-US"));
            });
        // autoOcr=false：打开时仅提取 PDF 文本层（空白页 → Source=None），不 OCR
        mgr.ResetDocument(bytes, null, 1, 0, autoOcr: false);
        await Task.Delay(300);
        Assert.Equal(0, calls);
        var before = mgr.TryGetLayout(0);
        Assert.NotNull(before);
        Assert.Equal(PageTextSource.None, before!.Source);
        Assert.False(before.HasSelectableText);

        // 手动请求后才 OCR
        mgr.RequestPage(0, allowOcr: true);
        var layout = await WaitForLayoutAsync(mgr, 0, expectSource: PageTextSource.Ocr);
        Assert.NotNull(layout);
        Assert.Equal(PageTextSource.Ocr, layout!.Source);
        Assert.True(layout.HasSelectableText);
        Assert.Equal(1, calls);
    }

    [Fact]
    public async Task WindowsOcr_RecognizePageForOverlay_ReturnsNormalizedWordsAndLayout()
    {
        var langs = WindowsOcrAvailability.GetInstalledLanguages();
        if (langs.Count == 0) return; // 环境无 OCR 语言包时跳过（与现有 WindowsOcr_RecognizesRasterScan... 一致）

        // 生成清晰文字页并栅格化为纯扫描 PDF（无文本层）
        var md = Path.Combine(_workDir, "ocr-overlay.md");
        File.WriteAllText(md, "# GerbeePDF 2026\n\nOffline Windows OCR Overlay Test");
        var vecPdf = Path.Combine(_workDir, "ocr-overlay-vec.pdf");
        Assert.Equal(1, PdfExtrasService.ImportToPdf(md, vecPdf, new ImportDocumentOptions(FontSize: 24)));

        var scanPdf = Path.Combine(_workDir, "ocr-overlay-scan.pdf");
        var scanVec = CreateTextPdf(lines:
        [
            ("GerbeePDF Windows OCR Overlay Test", 72, 120, 26),
            ("Selectable text without changing fonts", 72, 200, 22),
        ]);
        var scanIn = Path.Combine(_workDir, "ocr-overlay-vec2.pdf");
        File.WriteAllBytes(scanIn, scanVec);
        PdfDocumentOperations.RasterizeCompress(File.ReadAllBytes(scanIn), 200, 0.95, scanPdf, keepTextLayer: false, password: null);
        var scanBytes = File.ReadAllBytes(scanPdf);
        if (Environment.GetEnvironmentVariable("GERBEE_W29_DUMP_SCAN") is string dump && dump.Length > 0)
        {
            File.Copy(scanPdf, dump, overwrite: true);
        }
        Assert.Equal(PageTextSource.None, PdfTextGeometryExtractor.ExtractPdfTextLayout(scanBytes, 0).Source);

        var res = await WindowsOcrService.RecognizePageForOverlayAsync(
            scanBytes, 0, password: null, preferredLanguages: ["en-US", "zh-Hans"], dpi: 200, reuseEngine: null, cancellationToken: default);
        Assert.NotEmpty(res.Words);
        Assert.True(res.TextAngleUsable);
        foreach (var w in res.Words)
        {
            Assert.InRange(w.X, 0, 1);
            Assert.InRange(w.Y, 0, 1);
            Assert.InRange(w.X + w.Width, 0, 1.0001);
            Assert.InRange(w.Y + w.Height, 0, 1.0001);
            Assert.True(w.Width > 0 && w.Height > 0);
        }

        var layout = OcrOverlayBuilder.ToPageTextLayout(res);
        Assert.Equal(PageTextSource.Ocr, layout.Source);
        Assert.True(layout.HasSelectableText);
        var joined = layout.RawText.Replace(" ", "").ToUpperInvariant();
        Assert.Contains("GERBEEPDF", joined);
        Assert.Contains("OCR", joined);
    }

    [Fact]
    public async Task RequestPage_WhenAutoOcrDisabled_DoesNotRequeueScannedPageLoop()
    {
        var tempPdf = Path.Combine(Path.GetTempPath(), $"gerbee-scan-noloop-{Guid.NewGuid():N}.pdf");
        try
        {
            // 纯空白扫描页（0 文本字符）
            PdfEngineFacade.CreateBlankPdf(tempPdf, 1, "BlankScan");
            var bytes = File.ReadAllBytes(tempPdf);
            var readyCount = 0;
            var firstReady = new TaskCompletionSource<PageTextLayout>(TaskCreationOptions.RunContinuationsAsynchronously);
            using var mgr = new PageTextLayerManager();
            mgr.LayoutReady += (p, l) =>
            {
                Interlocked.Increment(ref readyCount);
                if (p == 0) firstReady.TrySetResult(l);
            };
            mgr.ResetDocument(bytes, null, 1, 0, autoOcr: false);

            var done = await Task.WhenAny(firstReady.Task, Task.Delay(5000));
            Assert.Equal(firstReady.Task, done);
            var layout = await firstReady.Task;
            Assert.NotNull(layout);
            var countAfterInitial = Volatile.Read(ref readyCount);
            Assert.Equal(1, countAfterInitial);

            // 模拟悬停/滚动反复 RequestPage(0, allowOcr: false)，绝不能再次入队（W-07）
            for (var i = 0; i < 5; i++) mgr.RequestPage(0, allowOcr: false);
            await Task.Delay(250);
            Assert.Equal(countAfterInitial, Volatile.Read(ref readyCount));
        }
        finally
        {
            if (File.Exists(tempPdf)) try { File.Delete(tempPdf); } catch { }
        }
    }

    [Fact]
    public async Task ResetDocument_IncrementsGenerationAndReusesCachedLayouts()
    {
        var tempPdf = Path.Combine(Path.GetTempPath(), $"gerbee-gen-cache-{Guid.NewGuid():N}.pdf");
        try
        {
            PdfEngineFacade.CreateBlankPdf(tempPdf, 1, "GenCache");
            using var mgr = new PageTextLayerManager();
            var gen0 = mgr.Generation;
            mgr.ResetDocument(tempPdf, null, 1, 0, autoOcr: false);
            var gen1 = mgr.Generation;
            Assert.True(gen1 > gen0);
            var first = await WaitForLayoutAsync(mgr, 0, timeoutMs: 5000);
            Assert.NotNull(first);

            // 携带标签缓存重新 ResetDocument：应立即命中缓存且代际递增（W-08）
            var cached = new Dictionary<int, PageTextLayout> { [0] = first! };
            mgr.ResetDocument(tempPdf, null, 1, 0, autoOcr: false, cachedLayouts: cached);
            Assert.True(mgr.Generation > gen1);
            Assert.True(mgr.GetState().IsComplete);
            Assert.Equal(mgr.Generation, mgr.GetState().Generation);
        }
        finally
        {
            if (File.Exists(tempPdf)) try { File.Delete(tempPdf); } catch { }
        }
    }

    private static async Task<PageTextLayout?> WaitForLayoutAsync(PageTextLayerManager mgr, int pageIndex, int timeoutMs = 15000, PageTextSource? expectSource = null)
    {
        var tcs = new TaskCompletionSource<PageTextLayout>(TaskCreationOptions.RunContinuationsAsynchronously);
        void Handler(int p, PageTextLayout l)
        {
            if (p == pageIndex && (expectSource is null || l.Source == expectSource)) tcs.TrySetResult(l);
        }
        mgr.LayoutReady += Handler;
        try
        {
            var existing = mgr.TryGetLayout(pageIndex);
            if (existing is not null && (expectSource is null || existing.Source == expectSource)) return existing;
            var done = await Task.WhenAny(tcs.Task, Task.Delay(timeoutMs)).ConfigureAwait(false);
            return done == tcs.Task ? await tcs.Task.ConfigureAwait(false) : mgr.TryGetLayout(pageIndex);
        }
        finally
        {
            mgr.LayoutReady -= Handler;
        }
    }
}

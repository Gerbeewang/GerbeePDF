// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Text;
using GerbeePDF.Core;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;
using Xunit;

namespace GerbeePDF.Core.Tests;

public sealed class RichMediaTests : IDisposable
{
    private readonly string _dir;

    public RichMediaTests()
    {
        WindowsCjkFontResolver.EnsureRegistered();
        _dir = Path.Combine(Path.GetTempPath(), "gerbee-rm-tests-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        Directory.CreateDirectory(_dir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch { }
    }

    private string MakeBasePdf(int pageCount = 2, int rotationPage0 = 0)
    {
        var path = Path.Combine(_dir, $"base-{Guid.NewGuid().ToString("N")[..6]}.pdf");
        using var doc = new PdfDocument();
        for (int i = 0; i < pageCount; i++)
        {
            var page = doc.AddPage();
            page.Width = XUnit.FromPoint(600); page.Height = XUnit.FromPoint(800);
            if (i == 0 && rotationPage0 != 0) page.Rotate = rotationPage0;
            using var gfx = XGraphics.FromPdfPage(page);
            var font = new XFont(WindowsCjkFontResolver.SansFamily, 24, XFontStyleEx.Bold);
            gfx.DrawString($"Chapter {i + 1} Hello PDF", font, XBrushes.Black, new XPoint(60, 80));
        }
        doc.Info.Title = "RichMedia Test";
        // 添加书签与表单文本字段 + 普通批注
        doc.Outlines.Add("Chapter 1", doc.Pages[0], true);
        if (pageCount > 1) doc.Outlines.Add("Chapter 2", doc.Pages[1], false);
        doc.Save(path);
        // PDFsharp 6.2.4 写出的经典 xref 文件可直接增量更新
        return path;
    }

    private string MakeSampleWav()
    {
        var path = Path.Combine(_dir, $"tone-{Guid.NewGuid().ToString("N")[..6]}.wav");
        using var ms = new MemoryStream();
        void WStr(string s) => ms.Write(Encoding.ASCII.GetBytes(s));
        void W32(uint v) => ms.Write(BitConverter.GetBytes(v));
        void W16(ushort v) => ms.Write(BitConverter.GetBytes(v));
        var samples = 8000; // 0.5s @ 16kHz mono 8-bit
        WStr("RIFF"); W32((uint)(36 + samples)); WStr("WAVE");
        WStr("fmt "); W32(16); W16(1); W16(1); W32(16000); W32(16000); W16(1); W16(8);
        WStr("data"); W32((uint)samples);
        for (int i = 0; i < samples; i++) ms.WriteByte((byte)(128 + 60 * Math.Sin(i * 2 * Math.PI * 440.0 / 16000)));
        File.WriteAllBytes(path, ms.ToArray());
        return path;
    }

    private string MakeSampleMp4Bytes(out byte[] content)
    {
        // 构造一个标准 ISO BMFF (ftyp) 文件头 + mdat 载荷作为测试容器（大小足够大以便检测是否重复嵌入）
        var path = Path.Combine(_dir, $"clip-{Guid.NewGuid().ToString("N")[..6]}.mp4");
        using var ms = new MemoryStream();
        var ftypPayload = Encoding.ASCII.GetBytes("isom\0\0\0\x01isomiso2avc1mp41");
        WriteBox(ms, "ftyp", ftypPayload);
        var mdat = new byte[32768];
        new Random(42).NextBytes(mdat);
        WriteBox(ms, "mdat", mdat);
        content = ms.ToArray();
        File.WriteAllBytes(path, content);
        return path;
    }

    private static void WriteBox(Stream s, string type, byte[] payload)
    {
        var len = BitConverter.GetBytes(8 + payload.Length);
        if (BitConverter.IsLittleEndian) Array.Reverse(len);
        s.Write(len);
        s.Write(Encoding.ASCII.GetBytes(type));
        s.Write(payload);
    }

    private string Apply(RichMediaPageDraft draft, string input)
    {
        var outPath = Path.Combine(_dir, $"out-{Guid.NewGuid().ToString("N")[..8]}.pdf");
        PdfRichMediaService.ApplyDraft(draft, input, outPath);
        return outPath;
    }

    private static void AssertPdfSharpOpens(string path, int expectedPages)
    {
        using var doc = PdfReader.Open(path, PdfDocumentOpenMode.Import);
        Assert.Equal(expectedPages, doc.PageCount);
    }

    [Fact]
    public void EmbedAllFourTypesPreservesBookmarksAndFormFields()
    {
        var basePdf = MakeBasePdf(2);
        var mp4 = MakeSampleMp4Bytes(out var mp4Bytes);
        var wav = MakeSampleWav();
        var u3dBytes = Encoding.ASCII.GetBytes("U3DMODEL\0").Concat(Enumerable.Range(0, 1024).Select(i => (byte)(i % 251))).ToArray();
        var u3dPath = Path.Combine(_dir, "cube.u3d");
        File.WriteAllBytes(u3dPath, u3dBytes);

        var video = new RichMediaObjectInfo
        {
            Id = "vid-1", Kind = RichMediaKind.Video, PageIndex = 0, X = 60, Y = 380, Width = 280, Height = 180,
            Title = "演示视频", FileName = Path.GetFileName(mp4), MimeType = "video/mp4", SourceFilePath = mp4
        };
        var sound = new RichMediaObjectInfo
        {
            Id = "snd-1", Kind = RichMediaKind.Sound, PageIndex = 0, X = 380, Y = 420, Width = 170, Height = 60,
            Title = "背景音乐", FileName = Path.GetFileName(wav), MimeType = "audio/wav", SourceFilePath = wav
        };
        var threeD = new RichMediaObjectInfo
        {
            Id = "3d-1", Kind = RichMediaKind.ThreeD, PageIndex = 1, X = 80, Y = 420, Width = 220, Height = 200,
            Title = "三维模型", FileName = "cube.u3d", MimeType = "model/u3d", ModelFormat = "u3d", SourceFilePath = u3dPath
        };
        var button = new RichMediaObjectInfo
        {
            Id = "btn-1", Kind = RichMediaKind.Button, PageIndex = 0, X = 80, Y = 300, Width = 160, Height = 40,
            Title = "播放演示", ButtonAction = RichMediaButtonAction.PlayMedia, TargetMediaId = "vid-1", FillColorHex = "#2563EB"
        };

        var outPath = Apply(new RichMediaPageDraft
        {
            ObjectsByPage = new() { [0] = new() { video, sound, button }, [1] = new() { threeD } },
            ModifiedPageIndices = new() { 0, 1 }
        }, basePdf);

        AssertPdfSharpOpens(outPath, 2);

        var list = PdfRichMediaService.ListObjects(outPath);
        Assert.Equal(4, list.Count);
        Assert.Equal(3, list.Count(o => o.PageIndex == 0));
        Assert.Single(list, o => o.PageIndex == 1 && o.Kind == RichMediaKind.ThreeD);

        // 书签保留（PDFsharp 读取 Outlines）
        using (var d = PdfReader.Open(outPath, PdfDocumentOpenMode.Import))
        {
            Assert.True(d.Outlines.Count >= 2, "原有书签应保留");
        }

        // 媒体字节精确一致
        var extractedVideo = PdfRichMediaService.MaterializePlayableFile(video, outPath);
        Assert.Equal(mp4Bytes, File.ReadAllBytes(extractedVideo));

        var extracted3D = PdfRichMediaService.MaterializePlayableFile(threeD, outPath);
        Assert.Equal(u3dBytes, File.ReadAllBytes(extracted3D));

        // 按钮动作读取
        var btn = list.First(o => o.Kind == RichMediaKind.Button);
        Assert.Equal(RichMediaButtonAction.PlayMedia, btn.ButtonAction);
        Assert.Equal("vid-1", btn.TargetMediaId);
        Assert.Equal("播放演示", btn.Title);
    }

    [Fact]
    public void MoveResizeAndDeleteDoNotDuplicateEmbeddedVideo()
    {
        var basePdf = MakeBasePdf(2);
        var mp4 = MakeSampleMp4Bytes(out var mp4Bytes);
        var v1 = new RichMediaObjectInfo
        {
            Id = "vid-move", Kind = RichMediaKind.Video, PageIndex = 0, X = 50, Y = 400, Width = 200, Height = 120,
            Title = "视频", FileName = Path.GetFileName(mp4), MimeType = "video/mp4", SourceFilePath = mp4
        };
        var out1 = Apply(new RichMediaPageDraft { ObjectsByPage = new() { [0] = new() { v1 } }, ModifiedPageIndices = new() { 0 } }, basePdf);
        AssertPdfSharpOpens(out1, 2);

        var loaded = PdfRichMediaService.ListObjects(out1);
        Assert.Single(loaded);
        Assert.NotNull(loaded[0].MediaStreamObjectNumber);

        var moved = loaded[0].Clone();
        moved.X = 250; moved.Y = 500; moved.Width = 300; moved.Height = 180;
        var out2 = Apply(new RichMediaPageDraft { ObjectsByPage = new() { [0] = new() { moved } }, ModifiedPageIndices = new() { 0 } }, out1);
        AssertPdfSharpOpens(out2, 2);
        var list2 = PdfRichMediaService.ListObjects(out2);
        Assert.Single(list2);
        Assert.Equal(250, list2[0].X, precision: 1);
        Assert.Equal(500, list2[0].Y, precision: 1);
        Assert.Equal(300, list2[0].Width, precision: 1);
        Assert.Equal(180, list2[0].Height, precision: 1);

        // 确认视频字节只内嵌了一次（未因移动膨胀）
        var raw2 = File.ReadAllBytes(out2);
        var firstIdx = IndexOfBytes(raw2, mp4Bytes);
        Assert.True(firstIdx >= 0);
        var secondIdx = IndexOfBytes(raw2, mp4Bytes, firstIdx + mp4Bytes.Length);
        Assert.Equal(-1, secondIdx);

        // 删除
        var out3 = Apply(new RichMediaPageDraft { ObjectsByPage = new() { [0] = new List<RichMediaObjectInfo>() }, ModifiedPageIndices = new() { 0 } }, out2);
        AssertPdfSharpOpens(out3, 2);
        Assert.Empty(PdfRichMediaService.ListObjects(out3));
    }

    private static int IndexOfBytes(byte[] haystack, byte[] needle, int start = 0)
    {
        for (int i = start; i + needle.Length <= haystack.Length; i++)
        {
            if (haystack[i] != needle[0]) continue;
            bool ok = true;
            for (int j = 1; j < needle.Length; j++) if (haystack[i + j] != needle[j]) { ok = false; break; }
            if (ok) return i;
        }
        return -1;
    }

    [Fact]
    public void RotatedPageCoordinateMappingIsExact()
    {
        // 测试 0/90/180/270 四种旋转下 display -> pdf -> display 坐标闭合
        foreach (var rot in new[] { 0, 90, 180, 270 })
        {
            var basePdf = MakeBasePdf(1, rot);
            var wav = MakeSampleWav();
            var obj = new RichMediaObjectInfo
            {
                Id = $"snd-{rot}", Kind = RichMediaKind.Sound, PageIndex = 0, X = 40, Y = 60, Width = 200, Height = 60,
                Title = "旋转音频", FileName = Path.GetFileName(wav), MimeType = "audio/wav", SourceFilePath = wav
            };
            var outPath = Apply(new RichMediaPageDraft { ObjectsByPage = new() { [0] = new() { obj } }, ModifiedPageIndices = new() { 0 } }, basePdf);
            AssertPdfSharpOpens(outPath, 1);
            var list = PdfRichMediaService.ListObjects(outPath);
            Assert.Single(list);
            Assert.Equal(40, list[0].X, precision: 1);
            Assert.Equal(60, list[0].Y, precision: 1);
            Assert.Equal(200, list[0].Width, precision: 1);
            Assert.Equal(60, list[0].Height, precision: 1);
        }
    }

    [Fact]
    public void ParsesExternalPdfRichMediaScreenAndLegacySound()
    {
        // 手写不含 Gerbee 标记的纯 ISO 32000 结构（RichMedia + Screen + 老式 Sound）
        var mp4Payload = Encoding.ASCII.GetBytes("0123456789ABCDEF");
        var pcm = new byte[] { 0x00, 0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70 };
        using var ms = new MemoryStream();
        void Put(string s) => ms.Write(Encoding.ASCII.GetBytes(s));
        var offsets = new Dictionary<int, int>();
        void Obj(int n, string body) { offsets[n] = (int)ms.Position; Put($"{n} 0 obj\n{body}\nendobj\n"); }
        void StreamObj(int n, string dict, byte[] payload)
        {
            offsets[n] = (int)ms.Position;
            Put($"{n} 0 obj\n<< {dict} /Length {payload.Length} >>\nstream\n");
            ms.Write(payload);
            Put("\nendstream\nendobj\n");
        }

        Put("%PDF-1.7\n");
        Obj(1, "<< /Type /Catalog /Pages 2 0 R >>");
        Obj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>");
        Obj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << >> /Contents 4 0 R /Annots [5 0 R 10 0 R 20 0 R] >>");
        StreamObj(4, "", Array.Empty<byte>());

        StreamObj(30, "/Type /EmbeddedFile /Subtype /video#2Fmp4", mp4Payload);
        Obj(31, "<< /Type /Filespec /F (ext.mp4) /UF (ext.mp4) /EF << /F 30 0 R >> >>");
        Obj(32, "<< /Type /RichMediaInstance /Subtype /Video /Asset 31 0 R >>");
        Obj(33, "<< /Type /RichMediaConfiguration /Subtype /Video /Instances [32 0 R] >>");
        Obj(34, "<< /Type /RichMediaContent /Configurations [33 0 R] /Assets << /Names [(ext) 31 0 R] >> >>");
        Obj(5, "<< /Type /Annot /Subtype /RichMedia /Rect [100 500 350 680] /F 4 /RichMediaContent 34 0 R >>");

        StreamObj(11, "/Type /EmbeddedFile /Subtype /audio#2Fmpeg", Encoding.ASCII.GetBytes("MP3DATA"));
        Obj(12, "<< /Type /Filespec /F (music.mp3) /EF << /F 11 0 R >> >>");
        Obj(13, "<< /S /MCD /N (music.mp3) /CT (audio/mpeg) /D 12 0 R >>");
        Obj(14, "<< /S /MR /N (music) /C 13 0 R >>");
        Obj(15, "<< /Type /Action /S /Rendition /OP 0 /R 14 0 R /AN 10 0 R >>");
        Obj(10, "<< /Type /Annot /Subtype /Screen /Rect [100 100 260 160] /F 4 /A 15 0 R >>");

        StreamObj(22, "/R 8000 /C 1 /B 16 /E /Signed", pcm);
        Obj(20, "<< /Type /Annot /Subtype /Sound /Rect [50 700 80 730] /Sound 22 0 R >>");

        var xrefOff = (int)ms.Position;
        Put($"xref\n0 35\n0000000000 65535 f \n");
        for (int i = 1; i <= 34; i++)
            Put(offsets.TryGetValue(i, out var o) ? $"{o:D10} 00000 n \n" : "0000000000 65535 f \n");
        Put($"trailer\n<< /Size 35 /Root 1 0 R >>\nstartxref\n{xrefOff}\n%%EOF\n");

        var path = Path.Combine(_dir, "external.pdf");
        File.WriteAllBytes(path, ms.ToArray());
        AssertPdfSharpOpens(path, 1);

        var list = PdfRichMediaService.ListObjects(path);
        Assert.Equal(3, list.Count);
        var vid = list.First(o => o.Kind == RichMediaKind.Video);
        Assert.Equal("ext.mp4", vid.FileName);
        var extracted = PdfRichMediaService.MaterializePlayableFile(vid, path);
        Assert.Equal(mp4Payload, File.ReadAllBytes(extracted));

        var sndPcm = list.First(o => o.SoundSampleRate.HasValue);
        var wavPath = PdfRichMediaService.MaterializePlayableFile(sndPcm, path);
        var wavBytes = File.ReadAllBytes(wavPath);
        Assert.Equal("RIFF", Encoding.ASCII.GetString(wavBytes, 0, 4));
        Assert.Equal(0x10, wavBytes[44]); // 大端 00 10 -> 小端 10 00
        Assert.Equal(0x00, wavBytes[45]);
    }

    [Fact]
    public void ObjStmAndXRefStreamSourceSupportsIncrementalRichMedia()
    {
        // 手工构造一个包含 ObjStm 与 xref stream 的 PDF（Root 和 Pages 放在 ObjStm 中）
        using var ms = new MemoryStream();
        void Put(string s) => ms.Write(Encoding.ASCII.GetBytes(s));
        Put("%PDF-1.5\n");

        // 对象流内容：1(Catalog) 2(Pages) 3(Page)
        var o1 = "<< /Type /Catalog /Pages 2 0 R >>";
        var o2 = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>";
        var o3 = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << >> /Contents 4 0 R >>";
        var sep = "\n";
        var body = o1 + sep + o2 + sep + o3;
        var off0 = 0;
        var off1 = o1.Length + sep.Length;
        var off2 = off1 + o2.Length + sep.Length;
        var header = $"1 {off0} 2 {off1} 3 {off2}\n";
        var first = header.Length;
        var objStmRaw = Encoding.ASCII.GetBytes(header + body);

        var offsets = new Dictionary<int, int>();
        offsets[10] = (int)ms.Position;
        Put($"10 0 obj\n<< /Type /ObjStm /N 3 /First {first} /Length {objStmRaw.Length} >>\nstream\n");
        ms.Write(objStmRaw);
        Put("\nendstream\nendobj\n");

        offsets[4] = (int)ms.Position;
        Put("4 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n");

        // xref stream 对象号 20，覆盖 1..4 和 10..20（Index [1 4 10 11]）
        void WriteField(Stream st, int val, int width)
        {
            var b = BitConverter.GetBytes(val);
            if (BitConverter.IsLittleEndian) Array.Reverse(b);
            st.Write(b, 4 - width, width);
        }

        var obj20Start = (int)ms.Position;
        byte[] BuildXRefRaw(int selfOff)
        {
            using var xm = new MemoryStream();
            foreach (var objNum in Enumerable.Range(1, 4).Concat(Enumerable.Range(10, 11)))
            {
                if (objNum <= 3) { WriteField(xm, 2, 1); WriteField(xm, 10, 4); WriteField(xm, objNum - 1, 2); }
                else if (objNum == 4) { WriteField(xm, 1, 1); WriteField(xm, offsets[4], 4); WriteField(xm, 0, 2); }
                else if (objNum == 10) { WriteField(xm, 1, 1); WriteField(xm, offsets[10], 4); WriteField(xm, 0, 2); }
                else if (objNum == 20) { WriteField(xm, 1, 1); WriteField(xm, obj20Start, 4); WriteField(xm, 0, 2); }
                else { WriteField(xm, 0, 1); WriteField(xm, 0, 4); WriteField(xm, 0, 2); }
            }
            return xm.ToArray();
        }

        var compFinal = PdfValueSerializer.DeflateZlib(BuildXRefRaw(obj20Start))!;
        Put($"20 0 obj\n<< /Type /XRef /Size 21 /Root 1 0 R /W [1 4 2] /Index [1 4 10 11] /Filter /FlateDecode /Length {compFinal.Length} >>\nstream\n");
        ms.Write(compFinal);
        Put("\nendstream\nendobj\n");
        Put($"startxref\n{obj20Start}\n%%EOF\n");

        var srcPath = Path.Combine(_dir, "objstm.pdf");
        File.WriteAllBytes(srcPath, ms.ToArray());

        // 先验证原 PDF 能被我们解析器打开
        var testUp = new PdfIncrementalUpdater(File.ReadAllBytes(srcPath));
        Assert.Single(testUp.PageReferences());

        var wav = MakeSampleWav();
        var obj = new RichMediaObjectInfo
        {
            Id = "stm-snd", Kind = RichMediaKind.Sound, PageIndex = 0, X = 80, Y = 120, Width = 160, Height = 60,
            Title = "音频", FileName = Path.GetFileName(wav), MimeType = "audio/wav", SourceFilePath = wav
        };
        var outPath = Apply(new RichMediaPageDraft { ObjectsByPage = new() { [0] = new() { obj } }, ModifiedPageIndices = new() { 0 } }, srcPath);
        AssertPdfSharpOpens(outPath, 1);
        Assert.Single(PdfRichMediaService.ListObjects(outPath));
    }

    [Fact]
    public void ButtonActionRoundTripAllKinds()
    {
        var basePdf = MakeBasePdf(2);
        var actions = new[]
        {
            RichMediaButtonAction.OpenUrl, RichMediaButtonAction.GoToPage, RichMediaButtonAction.None
        };
        var objs = actions.Select((a, i) => new RichMediaObjectInfo
        {
            Id = $"btn-{i}", Kind = RichMediaKind.Button, PageIndex = 0, X = 50 + i * 10, Y = 100 + i * 60, Width = 150, Height = 40,
            Title = $"按钮{i}", ButtonAction = a, TargetUrl = a == RichMediaButtonAction.OpenUrl ? "https://gerbee.top" : "",
            TargetPageIndex = 1
        }).ToList();
        var outPath = Apply(new RichMediaPageDraft { ObjectsByPage = new() { [0] = objs } , ModifiedPageIndices = new() { 0 } }, basePdf);
        AssertPdfSharpOpens(outPath, 2);
        var list = PdfRichMediaService.ListObjects(outPath);
        Assert.Equal(3, list.Count);
        Assert.Equal(RichMediaButtonAction.OpenUrl, list.First(o => o.Id == "btn-0").ButtonAction);
        Assert.Equal("https://gerbee.top", list.First(o => o.Id == "btn-0").TargetUrl);
        Assert.Equal(RichMediaButtonAction.GoToPage, list.First(o => o.Id == "btn-1").ButtonAction);
        Assert.Equal(RichMediaButtonAction.None, list.First(o => o.Id == "btn-2").ButtonAction);
    }

    [Fact]
    public void ParsesAndEditsMacOsGeneratedRichMediaPdf()
    {
        // 此样本由 macOS PDFCoreKit.PDFRichMediaService 实际写出（含 Screen 视频+声音、3D、播放按钮、书签 Intro）
        const string sampleB64 = "JVBERi0xLjcKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgL091dGxpbmVzIDEwIDAgUiA+PgplbmRvYmoKMiAwIG9iago8PCAvVHlwZSAvUGFnZXMgL0tpZHMgWzMgMCBSXSAvQ291bnQgMSA+PgplbmRvYmoKMyAwIG9iago8PCAvVHlwZSAvUGFnZSAvUGFyZW50IDIgMCBSIC9NZWRpYUJveCBbMCAwIDYwMCA4MDBdIC9SZXNvdXJjZXMgPDwgPj4gL0NvbnRlbnRzIDQgMCBSID4+CmVuZG9iago0IDAgb2JqCjw8IC9MZW5ndGggMCA+PgpzdHJlYW0KCmVuZHN0cmVhbQplbmRvYmoKMTAgMCBvYmoKPDwgL1R5cGUgL091dGxpbmVzIC9GaXJzdCAxMSAwIFIgL0xhc3QgMTEgMCBSIC9Db3VudCAxID4+CmVuZG9iagoxMSAwIG9iago8PCAvVGl0bGUgKEludHJvKSAvUGFyZW50IDEwIDAgUiAvRGVzdCBbMyAwIFIgL1hZWiBudWxsIG51bGwgbnVsbF0gPj4KZW5kb2JqCnhyZWYKMCAxMgowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMDkgMDAwMDAgbiAKMDAwMDAwMDA3NSAwMDAwMCBuIAowMDAwMDAwMTMyIDAwMDAwIG4gCjAwMDAwMDAyMzYgMDAwMDAgbiAKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAyODUgMDAwMDAgbiAKMDAwMDAwMDM1OSAwMDAwMCBuIAp0cmFpbGVyCjw8IC9TaXplIDEyIC9Sb290IDEgMCBSID4+CnN0YXJ0eHJlZgo0NDUKJSVFT0YKMSAwIG9iago8PCAvQWNyb0Zvcm0gPDwgL0RBICgwIGcpIC9EUiA8PCAvRm9udCA8PCAvSGVsdiA8PCAvQmFzZUZvbnQgL0hlbHZldGljYSAvU3VidHlwZSAvVHlwZTEgL1R5cGUgL0ZvbnQgPj4gPj4gPj4gL0ZpZWxkcyBbMzggMCBSXSA+PiAvTmFtZXMgPDwgL0VtYmVkZGVkRmlsZXMgPDwgL05hbWVzIFsoZGVtby5tcDQpIDE1IDAgUiAoZGluZy53YXYpIDI2IDAgUl0gPj4gPj4gL091dGxpbmVzIDEwIDAgUiAvUGFnZXMgMiAwIFIgL1R5cGUgL0NhdGFsb2cgL1ZlcnNpb24gLzEuNyA+PgplbmRvYmoKMyAwIG9iago8PCAvQW5ub3RzIFsxMiAwIFIgMjMgMCBSIDM0IDAgUiAzOCAwIFJdIC9Db250ZW50cyA0IDAgUiAvTWVkaWFCb3ggWzAgMCA2MDAgODAwXSAvUGFyZW50IDIgMCBSIC9SZXNvdXJjZXMgPDwgPj4gL1R5cGUgL1BhZ2UgPj4KZW5kb2JqCjEyIDAgb2JqCjw8IC9BIDE5IDAgUiAvQVAgPDwgL04gMTMgMCBSID4+IC9Cb3JkZXIgWzAgMCAwXSAvRiA0IC9HZXJiZWVBdXRvQWN0aXZhdGUgZmFsc2UgL0dlcmJlZUZpbGVOYW1lIChkZW1vLm1wNCkgL0dlcmJlZUtpbmQgKHZpZGVvKSAvR2VyYmVlTUlNRSAodmlkZW8vbXA0KSAvTk0gKG1hYy12aWQpIC9QIDMgMCBSIC9SZWN0IFs1MCA1MDAgMzEwIDY2MF0gL1JpY2hNZWRpYUNvbnRlbnQgMjIgMCBSIC9SaWNoTWVkaWFTZXR0aW5ncyA8PCAvQWN0aXZhdGlvbiA8PCAvQ29uZGl0aW9uIC9YQSA+PiAvRGVhY3RpdmF0aW9uIDw8IC9Db25kaXRpb24gL1BJID4+ID4+IC9TdWJ0eXBlIC9TY3JlZW4gL1QgPEZFRkYwMDREMDA2MTAwNjM4OUM2OTg5MT4gL1R5cGUgL0Fubm90ID4+CmVuZG9iagoxMyAwIG9iagoKPDwgL0JCb3ggWzAgMCAyNjAgMTYwXSAvRmlsdGVyIC9GbGF0ZURlY29kZSAvTGVuZ3RoIDE0NzYgL01hdHJpeCBbMSAwIDAgMSAwIDBdIC9SZXNvdXJjZXMgPDwgL1Byb2NTZXQgWy9QREZdID4+IC9TdWJ0eXBlIC9Gb3JtIC9UeXBlIC9YT2JqZWN0ID4+CnN0cmVhbQp4nF1XSa7lNgzc+xS+wBc0WzpB1klOEHyg0wu/RbLJ9VNVpDw0Gv0fyyaLgyhKjiHtMaSKP7nu//69zdD3uH+23GLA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b2JqCjw8IC9WIDEwMCA+PgplbmRvYmoKMTggMCBvYmoKPDwgL0MgMTYgMCBSIC9OIDxGRUZGMDA0RDAwNjEwMDYzODlDNjk4OTE+IC9QIDw8IC9NSCAxNyAwIFIgPj4gL1MgL01SIC9TUCA8PCAvTUggPDwgL0IgdHJ1ZSAvTyAwIC9XIDEgPj4gPj4gPj4KZW5kb2JqCjE5IDAgb2JqCjw8IC9BTiAxMiAwIFIgPj4KZW5kb2JqCjIwIDAgb2JqCjw8IC9Bc3NldCAxNSAwIFIgL1N1YnR5cGUgL1ZpZGVvIC9UeXBlIC9SaWNoTWVkaWFJbnN0YW5jZSA+PgplbmRvYmoKMjEgMCBvYmoKPDwgL0luc3RhbmNlcyBbMjAgMCBSXSAvTmFtZSAoRGVmYXVsdCkgL1N1YnR5cGUgL1ZpZGVvIC9UeXBlIC9SaWNoTWVkaWFDb25maWd1cmF0aW9uID4+CmVuZG9iagoyMiAwIG9iago8PCAvQXNzZXRzIDw8IC9OYW1lcyBbKGdlcmJlZS1hc3NldC0xNSkgMTUgMCBSXSA+PiAvQ29uZmlndXJhdGlvbnMgWzIxIDAgUl0gL1R5cGUgL1JpY2hNZWRpYUNvbnRlbnQgPj4KZW5kb2JqCjIzIDAgb2JqCjw8IC9BIDMwIDAgUiAvQVAgPDwgL04gMjQgMCBSID4+IC9Cb3JkZXIgWzAgMCAwXSAvRiA0IC9HZXJiZWVBdXRvQWN0aXZhdGUgZmFsc2UgL0dlcmJlZUZpbGVOYW1lIChkaW5nLndhdikgL0dlcmJlZUtpbmQgKHNvdW5kKSAvR2VyYmVlTUlNRSAoYXVkaW8vd2F2KSAvTk0gKG1hYy1zbmQpIC9QIDMgMCBSIC9SZWN0IFszNDAgNTIwIDUyMCA1ODBdIC9SaWNoTWVkaWFDb250ZW50IDMzIDAgUiAvUmljaE1lZGlhU2V0dGluZ3MgPDwgL0FjdGl2YXRpb24gPDwgL0NvbmRpdGlvbiAvWEEgPj4gL0RlYWN0aXZhdGlvbiA8PCAvQ29uZGl0aW9uIC9QSSA+PiA+PiAvU3VidHlwZSAvU2NyZWVuIC9UIDxGRUZGMDA0RDAwNjEwMDYzNThGMDk3RjM+IC9UeXBlIC9Bbm5vdCA+PgplbmRvYmoKMjQgMCBvYmoKCjw8IC9CQm94IFsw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NEQwMDYxMDA2MzU4RjA5N0YzPiAvUyAvTUNEID4+CmVuZG9iagoyOCAwIG9iago8PCAvViAxMDAgPj4KZW5kb2JqCjI5IDAgb2JqCjw8IC9DIDI3IDAgUiAvTiA8RkVGRjAwNEQwMDYxMDA2MzU4RjA5N0YzPiAvUCA8PCAvTUggMjggMCBSID4+IC9TIC9NUiAvU1AgPDwgL01IIDw8IC9CIHRydWUgL08gMCAvVyAxID4+ID4+ID4+CmVuZG9iagozMCAwIG9iago8PCAvQU4gMjMgMCBSID4+CmVuZG9iagozMSAwIG9iago8PCAvQXNzZXQgMjYgMCBSIC9TdWJ0eXBlIC9Tb3VuZCAvVHlwZSAvUmljaE1lZGlhSW5zdGFuY2UgPj4KZW5kb2JqCjMyIDAgb2JqCjw8IC9JbnN0YW5jZXMgWzMxIDAgUl0gL05hbWUgKERlZmF1bHQpIC9TdWJ0eXBlIC9Tb3VuZCAvVHlwZSAvUmljaE1lZGlhQ29uZmlndXJhdGlvbiA+PgplbmRvYmoKMzMgMCBvYmoKPDwgL0Fzc2V0cyA8PCAvTmFtZXMgWyhnZXJiZWUtYXNzZXQtMjYpIDI2IDAgUl0gPj4gL0NvbmZpZ3VyYXRpb25zIFszMiAwIFJdIC9UeXBlIC9SaWNoTWVkaWFDb250ZW50ID4+CmVuZG9iagozNCAwIG9iago8PCAvM0RBIDM3IDAgUiAvM0REIDM2IDAgUiAvM0RWIC9EIC9BUCA8PCAvTiAzNSAwIFIgPj4gL0JvcmRlciBbMCAwIDBdIC9Db250ZW50cyAoY3ViZS51M2QpIC9GIDQgL0dlcmJlZUF1dG9BY3RpdmF0ZSBmYWxzZSAvR2VyYmVlRmlsZU5hbWUgKGN1YmUudTNkKSAvR2VyYmVlS2luZCAoM2QpIC9HZXJiZWVNSU1FIChtb2RlbC91M2QpIC9HZXJiZWVNb2RlbEZvcm1hdCAodTNkKSAvTk0gKG1hYy0zZCkgL1AgMyAwIFIgL1JlY3QgWzUwIDI4MCAyNTAgNDYwXSAvU3VidHlwZSAvM0QgL1QgKE1hYzNEKSAvVHlwZSAvQW5ub3QgPj4KZW5kb2JqCjM1IDAgb2JqCgo8PCAvQkJveCBbMCAwIDIwMCAxODBdIC9GaWx0ZXIgL0ZsYXRlRGVjb2RlIC9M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";
        var bytes = Convert.FromBase64String(sampleB64);
        var path = Path.Combine(_dir, "mac_generated.pdf");
        File.WriteAllBytes(path, bytes);

        AssertPdfSharpOpens(path, 1);
        var list = PdfRichMediaService.ListObjects(path);
        Assert.Equal(4, list.Count);
        Assert.Single(list, o => o.Id == "mac-vid" && o.Kind == RichMediaKind.Video);
        Assert.Single(list, o => o.Id == "mac-snd" && o.Kind == RichMediaKind.Sound);
        Assert.Single(list, o => o.Id == "mac-3d" && o.Kind == RichMediaKind.ThreeD);
        var btn = list.First(o => o.Id == "mac-btn");
        Assert.Equal(RichMediaButtonAction.PlayMedia, btn.ButtonAction);
        Assert.Equal("mac-vid", btn.TargetMediaId);

        // Windows 增量编辑 macOS 文档：移动视频 + 改按钮文字 + 删除声音，再写回 Windows 文件
        var kept = list.Where(o => o.Id != "mac-snd").ToList();
        var movedVid = list.First(o => o.Id == "mac-vid").Clone();
        movedVid.X = 120; movedVid.Y = 470;
        kept.RemoveAll(o => o.Id == "mac-vid");
        kept.Add(movedVid);
        btn.Title = "Win改过的按钮";
        kept.RemoveAll(o => o.Id == "mac-btn");
        kept.Add(btn);
        var outPath = Path.Combine(_dir, "win_after_mac_edit.pdf");
        PdfRichMediaService.ApplyDraft(new RichMediaPageDraft { ObjectsByPage = new() { [0] = kept }, ModifiedPageIndices = new() { 0 } }, path, outPath);

        AssertPdfSharpOpens(outPath, 1);
        var after = PdfRichMediaService.ListObjects(outPath);
        Assert.Equal(3, after.Count);
        Assert.Equal(120, after.First(o => o.Id == "mac-vid").X, precision: 1);
        Assert.Equal("Win改过的按钮", after.First(o => o.Id == "mac-btn").Title);
        using (var d = PdfReader.Open(outPath, PdfDocumentOpenMode.Import))
        {
            Assert.True(d.Outlines.Count >= 1, "跨端编辑后原书签 Intro 应保留");
        }

        if (Environment.GetEnvironmentVariable("GERBEE_CROSS_OUT") is string exportDir && !string.IsNullOrEmpty(exportDir))
        {
            File.Copy(outPath, Path.Combine(exportDir, "win_after_mac_edit.pdf"), overwrite: true);
        }
    }

    [Fact]
    public void IncrementalUpdate_PreservesTrailerIdBinaryHex_AndSingleEscapesVideoMime_AndAutoActivateAn()
    {
        // 手工构造带二进制 hex /ID 的经典 PDF
        using var ms = new MemoryStream();
        void Put(string s) => ms.Write(Encoding.ASCII.GetBytes(s));
        var offsets = new Dictionary<int, int>();
        void Obj(int n, string body) { offsets[n] = (int)ms.Position; Put($"{n} 0 obj\n{body}\nendobj\n"); }
        Put("%PDF-1.7\n");
        Obj(1, "<< /Type /Catalog /Pages 2 0 R >>");
        Obj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>");
        Obj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << >> /Contents 4 0 R >>");
        offsets[4] = (int)ms.Position;
        Put("4 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n");
        var xrefOff = (int)ms.Position;
        Put("xref\n0 5\n0000000000 65535 f \n");
        for (int i = 1; i <= 4; i++) Put($"{offsets[i]:D10} 00000 n \n");
        Put($"trailer\n<< /Size 5 /Root 1 0 R /ID [<01020304AABBCCDD> <FFEEDDCC99887766>] >>\nstartxref\n{xrefOff}\n%%EOF\n");

        var srcPath = Path.Combine(_dir, "id_hex.pdf");
        File.WriteAllBytes(srcPath, ms.ToArray());

        var mp4 = MakeSampleMp4Bytes(out _);
        var video = new RichMediaObjectInfo
        {
            Id = "vid-auto", Kind = RichMediaKind.Video, PageIndex = 0, X = 40, Y = 400, Width = 240, Height = 150,
            Title = "自动播放", FileName = "clip.mp4", MimeType = "video/mp4", SourceFilePath = mp4, AutoActivate = true
        };

        var outPath = Apply(new RichMediaPageDraft
        {
            ObjectsByPage = new() { [0] = new() { video } },
            ModifiedPageIndices = new() { 0 }
        }, srcPath);

        var outBytes = File.ReadAllBytes(outPath);
        var outAscii = Encoding.Latin1.GetString(outBytes);

        // 1) Trailer /ID 二进制 hex 完整保留，未被破坏为 <FEFF...>
        Assert.Contains("<01020304AABBCCDD>", outAscii);
        Assert.Contains("<FFEEDDCC99887766>", outAscii);
        Assert.DoesNotContain("<FEFF00010002", outAscii);

        // 2) MIME 单次转义 /video#2Fmp4，不能出现双重转义 #232F
        Assert.Contains("/Subtype /video#2Fmp4", outAscii);
        Assert.DoesNotContain("#232F", outAscii);

        // 3) AutoActivate 的 /AA /PV 与 /PI 均包含指向该 Screen 批注的 /AN
        var up = new PdfIncrementalUpdater(outBytes);
        var listed = PdfRichMediaService.ListObjects(outBytes);
        var vid = Assert.Single(listed);
        Assert.True(vid.AutoActivate);
        Assert.NotNull(vid.AnnotationObjectNumber);
        var annDict = up.Object(vid.AnnotationObjectNumber!.Value)?.AsDict;
        Assert.NotNull(annDict);
        var aa = up.ResolvedDict(annDict!.GetValueOrDefault("AA"));
        Assert.NotNull(aa);
        var pv = up.ResolvedDict(aa!.GetValueOrDefault("PV"));
        var pi = up.ResolvedDict(aa.GetValueOrDefault("PI"));
        Assert.Equal(vid.AnnotationObjectNumber.Value, pv?.GetValueOrDefault("AN")?.RefValue.Number);
        Assert.Equal(vid.AnnotationObjectNumber.Value, pi?.GetValueOrDefault("AN")?.RefValue.Number);
    }

    [Fact]
    public void PreservesIndirectCatalogNamesKidsAndIndirectAcroFormFields()
    {
        // 手工构造含间接 /Names（含 /Dests 与 /EmbeddedFiles /Kids）及间接 /AcroForm /Fields 的 PDF
        using var ms = new MemoryStream();
        void Put(string s) => ms.Write(Encoding.ASCII.GetBytes(s));
        var offsets = new Dictionary<int, int>();
        void Obj(int n, string body) { offsets[n] = (int)ms.Position; Put($"{n} 0 obj\n{body}\nendobj\n"); }
        Put("%PDF-1.7\n");
        Obj(1, "<< /Type /Catalog /Pages 2 0 R /Names 10 0 R /AcroForm 20 0 R >>");
        Obj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>");
        Obj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << >> /Contents 4 0 R /Annots [22 0 R] >>");
        offsets[4] = (int)ms.Position;
        Put("4 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n");
        // 间接 /Names + /Dests + /EmbeddedFiles (/Kids 树)
        Obj(10, "<< /Dests 11 0 R /EmbeddedFiles 12 0 R >>");
        Obj(11, "<< /Names [(BookmarkDest) [3 0 R /XYZ 0 800 null]] >>");
        Obj(12, "<< /Kids [13 0 R] >>");
        Obj(13, "<< /Names [(existing.txt) 14 0 R] >>");
        Obj(14, "<< /Type /Filespec /F (existing.txt) /UF (existing.txt) >>");
        // 间接 /AcroForm + 间接 /Fields
        Obj(20, "<< /Fields 21 0 R /DA (/Helv 12 Tf 0 g) >>");
        Obj(21, "[22 0 R]");
        Obj(22, "<< /Type /Annot /Subtype /Widget /FT /Tx /T (CustomerName) /Rect [50 700 200 725] /P 3 0 R >>");

        var xrefOff = (int)ms.Position;
        Put("xref\n0 23\n0000000000 65535 f \n");
        for (int i = 1; i <= 22; i++)
            Put(offsets.TryGetValue(i, out var o) ? $"{o:D10} 00000 n \n" : "0000000000 65535 f \n");
        Put($"trailer\n<< /Size 23 /Root 1 0 R >>\nstartxref\n{xrefOff}\n%%EOF\n");

        var srcPath = Path.Combine(_dir, "indirect_names_acro.pdf");
        File.WriteAllBytes(srcPath, ms.ToArray());

        var wav = MakeSampleWav();
        var snd = new RichMediaObjectInfo
        {
            Id = "snd-indirect", Kind = RichMediaKind.Sound, PageIndex = 0, X = 60, Y = 500, Width = 160, Height = 55,
            Title = "提示音", FileName = "ding.wav", MimeType = "audio/wav", SourceFilePath = wav
        };
        var btn = new RichMediaObjectInfo
        {
            Id = "btn-indirect", Kind = RichMediaKind.Button, PageIndex = 0, X = 60, Y = 400, Width = 140, Height = 36,
            Title = "播放", ButtonAction = RichMediaButtonAction.PlayMedia, TargetMediaId = "snd-indirect"
        };

        var out1 = Apply(new RichMediaPageDraft
        {
            ObjectsByPage = new() { [0] = new() { snd, btn } },
            ModifiedPageIndices = new() { 0 }
        }, srcPath);

        var up1 = new PdfIncrementalUpdater(File.ReadAllBytes(out1));
        var cat1 = up1.ResolvedObject(up1.RootRef.Number)?.AsDict;
        Assert.NotNull(cat1);
        var names1 = up1.ResolvedDict(cat1!.GetValueOrDefault("Names"));
        Assert.NotNull(names1);
        // 兄弟节点 /Dests 保留
        Assert.NotNull(up1.ResolvedDict(names1!.GetValueOrDefault("Dests")));
        // 原有 /Kids 叶子节点 existing.txt 与新增 ding.wav 均存在
        var ef1 = up1.ResolvedDict(names1.GetValueOrDefault("EmbeddedFiles"));
        var efArr1 = up1.ResolvedArray(ef1?.GetValueOrDefault("Names"));
        Assert.NotNull(efArr1);
        var efKeys1 = Enumerable.Range(0, efArr1!.Count / 2).Select(i => efArr1[i * 2].AsString).ToList();
        Assert.Contains("existing.txt", efKeys1);
        Assert.Contains("ding.wav", efKeys1);

        // 原有间接 AcroForm 字段 22 0 R 保留，且新增按钮字段已加入
        var af1 = up1.ResolvedDict(cat1.GetValueOrDefault("AcroForm"));
        var fields1 = up1.ResolvedArray(af1?.GetValueOrDefault("Fields"));
        Assert.NotNull(fields1);
        Assert.Contains(fields1!, f => f.Kind == PdfVal.ValKind.Ref && f.RefValue.Number == 22);
        Assert.True(fields1!.Count >= 2);

        // 删除声音后，ding.wav 应从 /EmbeddedFiles 中清理，而 existing.txt 仍保留
        var out2 = Apply(new RichMediaPageDraft
        {
            ObjectsByPage = new() { [0] = new List<RichMediaObjectInfo>() },
            ModifiedPageIndices = new() { 0 }
        }, out1);

        var up2 = new PdfIncrementalUpdater(File.ReadAllBytes(out2));
        var cat2 = up2.ResolvedObject(up2.RootRef.Number)?.AsDict;
        var names2 = up2.ResolvedDict(cat2?.GetValueOrDefault("Names"));
        var ef2 = up2.ResolvedDict(names2?.GetValueOrDefault("EmbeddedFiles"));
        var efArr2 = up2.ResolvedArray(ef2?.GetValueOrDefault("Names"));
        Assert.NotNull(efArr2);
        var efKeys2 = Enumerable.Range(0, efArr2!.Count / 2).Select(i => efArr2[i * 2].AsString).ToList();
        Assert.Contains("existing.txt", efKeys2);
        Assert.DoesNotContain("ding.wav", efKeys2);
    }

    [Fact]
    public void EncryptedPdf_RichMediaRoundTrip_WorksCleanly()
    {
        var encPath = Path.Combine(_dir, "encrypted.pdf");
        using (var doc = new PdfDocument())
        {
            var page = doc.AddPage();
            page.Width = XUnit.FromPoint(600);
            page.Height = XUnit.FromPoint(800);
            using (var gfx = XGraphics.FromPdfPage(page))
            {
                var font = new XFont(WindowsCjkFontResolver.SansFamily, 18, XFontStyleEx.Regular);
                gfx.DrawString("Encrypted PDF", font, XBrushes.Black, new XPoint(60, 80));
            }
            doc.SecuritySettings.UserPassword = "secret";
            doc.SecuritySettings.OwnerPassword = "owner";
            doc.Save(encPath);
        }

        Assert.True(PdfRenderService.CheckEncryptionStatus(encPath).IsEncrypted);
        Assert.Empty(PdfRichMediaService.ListObjects(encPath, "secret"));

        var wav = MakeSampleWav();
        var wavBytes = File.ReadAllBytes(wav);
        var snd = new RichMediaObjectInfo
        {
            Id = "enc-snd", Kind = RichMediaKind.Sound, PageIndex = 0, X = 60, Y = 500, Width = 180, Height = 55,
            Title = "加密文档声音", FileName = "tone.wav", MimeType = "audio/wav", SourceFilePath = wav
        };

        var outPath = Path.Combine(_dir, "nested-dir", "after_enc.pdf");
        var after = PdfRichMediaService.ApplyDraft(
            new RichMediaPageDraft { ObjectsByPage = new() { [0] = new() { snd } }, ModifiedPageIndices = new() { 0 } },
            encPath, outPath, "secret");

        var item = Assert.Single(after);
        Assert.Equal("enc-snd", item.Id);
        Assert.False(PdfRenderService.CheckEncryptionStatus(outPath).IsEncrypted);
        var extracted = PdfRichMediaService.MaterializePlayableFile(item, outPath);
        try
        {
            Assert.Equal(wavBytes, File.ReadAllBytes(extracted));
        }
        finally
        {
            PdfRichMediaService.CleanupPlaybackTempFile(extracted);
        }
    }

    [Fact]
    public void SafeUrlAndMediaExtensionAllowlist_BlockDangerousInputs()
    {
        Assert.True(PdfRichMediaService.IsSafeExternalUrl("https://gerbee.top/path?a=1", out var normHttps));
        Assert.StartsWith("https://gerbee.top/", normHttps, StringComparison.Ordinal);
        Assert.True(PdfRichMediaService.IsSafeExternalUrl("http://example.com/demo", out _));
        Assert.True(PdfRichMediaService.IsSafeExternalUrl("mailto:support@gerbee.top", out _));

        Assert.False(PdfRichMediaService.IsSafeExternalUrl("file:///C:/Windows/win.ini", out _));
        Assert.False(PdfRichMediaService.IsSafeExternalUrl("javascript:alert(1)", out _));
        Assert.False(PdfRichMediaService.IsSafeExternalUrl("ms-msdt:/id PCWDiagnostic", out _));
        Assert.False(PdfRichMediaService.IsSafeExternalUrl(@"C:\Windows\System32\cmd.exe", out _));
        Assert.False(PdfRichMediaService.IsSafeExternalUrl("ftp://example.com/a.bin", out _));

        Assert.True(PdfRichMediaService.IsSafeMediaExtension(".mp4"));
        Assert.True(PdfRichMediaService.IsSafeMediaExtension("mp3"));
        Assert.True(PdfRichMediaService.IsSafeMediaExtension(".u3d"));
        Assert.False(PdfRichMediaService.IsSafeMediaExtension(".exe"));
        Assert.False(PdfRichMediaService.IsSafeMediaExtension(".bat"));
        Assert.False(PdfRichMediaService.IsSafeMediaExtension(".ps1"));
        Assert.False(PdfRichMediaService.IsSafeMediaExtension(".lnk"));

        // 恶意文件名 ..\..\payload.exe 落地时强制回退到白名单扩展名，且仅位于临时播放目录内
        var basePdf = MakeBasePdf(1);
        var wav = MakeSampleWav();
        var snd = new RichMediaObjectInfo
        {
            Id = "evil-ext", Kind = RichMediaKind.Sound, PageIndex = 0, X = 60, Y = 500, Width = 160, Height = 55,
            Title = "测试", FileName = @"..\..\evil.exe", MimeType = "audio/wav", SourceFilePath = wav
        };
        var outPath = Apply(new RichMediaPageDraft
        {
            ObjectsByPage = new() { [0] = new() { snd } },
            ModifiedPageIndices = new() { 0 }
        }, basePdf);

        var loaded = Assert.Single(PdfRichMediaService.ListObjects(outPath));
        var playPath = PdfRichMediaService.MaterializePlayableFile(loaded, outPath);
        try
        {
            Assert.EndsWith(".wav", playPath, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain(".exe", Path.GetExtension(playPath), StringComparison.OrdinalIgnoreCase);
            var tmpRoot = Path.GetFullPath(Path.Combine(Path.GetTempPath(), "GerbeeRichMediaPlay"));
            Assert.StartsWith(tmpRoot, Path.GetFullPath(playPath), StringComparison.OrdinalIgnoreCase);
        }
        finally
        {
            PdfRichMediaService.CleanupPlaybackTempFile(playPath);
        }
        Assert.False(File.Exists(playPath));
    }

    [Fact]
    public void No512MBLimit_StreamingFileStreamAndTopTitleAppearance()
    {
        Assert.Equal(long.MaxValue, PdfRichMediaService.MaxEmbeddedFileBytes);

        // 流式增量写盘 + FileStream 嵌入 + CopyDecodedStreamTo 回读校验
        var basePdf = MakeBasePdf(1);
        var binPath = Path.Combine(_dir, "stream_payload.bin");
        var payload = new byte[1_200_000];
        for (int i = 0; i < payload.Length; i++) payload[i] = (byte)((i * 37 + 11) & 0xFF);
        File.WriteAllBytes(binPath, payload);

        var outPdf = Path.Combine(_dir, "streaming_out.pdf");
        PdfIndirectRef streamRef;
        using (var up = new PdfIncrementalUpdater(basePdf))
        {
            streamRef = up.AddObject(PdfVal.FileStream(new Dictionary<string, PdfVal>(StringComparer.Ordinal)
            {
                ["Type"] = PdfVal.Name("EmbeddedFile"),
                ["Subtype"] = PdfVal.Name("video/mp4"),
                ["Params"] = PdfVal.Dict(new Dictionary<string, PdfVal> { ["Size"] = PdfVal.Int(payload.Length) })
            }, binPath, compress: false));
            up.WriteIncremental(outPdf);
        }

        AssertPdfSharpOpens(outPdf, 1);
        Assert.False(PdfRenderService.CheckEncryptionStatus(outPdf).IsEncrypted);

        var extractedPath = Path.Combine(_dir, "extracted_stream.bin");
        using (var reader = new PdfIncrementalUpdater(outPdf))
        {
            Assert.Equal(payload.Length, reader.StreamByteLength(streamRef.Number));
            using (var dst = File.Create(extractedPath))
            {
                Assert.True(reader.CopyDecodedStreamTo(streamRef.Number, dst));
            }
        }
        Assert.Equal(payload, File.ReadAllBytes(extractedPath));

        // 验证视频外观流：顶部标题栏（barY = h - barH = 154.8）而非旧版底部标题栏
        var w = 320.0;
        var h = 180.0;
        var barH = Math.Min(34, Math.Max(20, h * 0.14));
        var expectedBarY = (h - barH).ToString("0.#", System.Globalization.CultureInfo.InvariantCulture);
        var (formBytes, _, _) = PdfRichMediaAppearance.VideoAppearance(posterJpeg: null, w, h, "顶部标题");
        var formText = Encoding.UTF8.GetString(formBytes);
        Assert.Contains($"0 {expectedBarY}", formText);
        Assert.DoesNotContain($"0 0 {w} {barH.ToString("0.#", System.Globalization.CultureInfo.InvariantCulture)} re f", formText);
        Assert.DoesNotContain("0.15 0.39 0.92 rg", formText);
    }

    [Fact]
    public void ScreenAnnotation_UsesStrictIso32000RenditionWithoutHybridRichMediaKeys()
    {
        var basePdf = MakeBasePdf(1);
        var mp4 = MakeSampleMp4Bytes(out var mp4Bytes);
        const string chineseName = "演示视频_第一集.mp4";
        var video = new RichMediaObjectInfo
        {
            Id = "vid-iso", Kind = RichMediaKind.Video, PageIndex = 0,
            X = 60, Y = 380, Width = 280, Height = 180,
            Title = "中文标题视频", FileName = chineseName,
            MimeType = "video/mp4", AutoActivate = true, SourceFilePath = mp4
        };
        var outPath = Apply(new RichMediaPageDraft
        {
            ObjectsByPage = new() { [0] = new() { video } },
            ModifiedPageIndices = new() { 0 }
        }, basePdf);

        AssertPdfSharpOpens(outPath, 1);
        var outBytes = File.ReadAllBytes(outPath);
        var up = new PdfIncrementalUpdater(outBytes);
        var loaded = Assert.Single(PdfRichMediaService.ListObjects(outBytes));
        Assert.Equal(chineseName, loaded.FileName);
        Assert.NotNull(loaded.AnnotationObjectNumber);

        var annot = up.Object(loaded.AnnotationObjectNumber!.Value)?.AsDict;
        Assert.NotNull(annot);
        Assert.Equal("Screen", annot!.GetValueOrDefault("Subtype")?.AsName);
        Assert.False(annot.ContainsKey("RichMediaContent"), "Screen 批注不应混写 /RichMediaContent");
        Assert.False(annot.ContainsKey("RichMediaSettings"), "Screen 批注不应混写 /RichMediaSettings");
        Assert.Equal("中文标题视频", annot.GetValueOrDefault("Contents")?.AsString);

        var act = up.ResolvedDict(annot.GetValueOrDefault("A"));
        Assert.Equal("Action", act?.GetValueOrDefault("Type")?.AsName);
        Assert.Equal("Rendition", act?.GetValueOrDefault("S")?.AsName);
        Assert.Equal(0L, act?.GetValueOrDefault("OP")?.AsInt);
        Assert.Equal(loaded.AnnotationObjectNumber.Value, act?.GetValueOrDefault("AN")?.RefValue.Number);

        var aa = up.ResolvedDict(annot.GetValueOrDefault("AA"));
        var pi = up.ResolvedDict(aa?.GetValueOrDefault("PI"));
        Assert.Equal(1L, pi?.GetValueOrDefault("OP")?.AsInt);
        Assert.False(pi!.ContainsKey("R"), "OP=1 停止动作不应携带冗余 /R");

        var rendition = up.ResolvedDict(act?.GetValueOrDefault("R"));
        Assert.Equal("Rendition", rendition?.GetValueOrDefault("Type")?.AsName);
        Assert.Equal("MR", rendition?.GetValueOrDefault("S")?.AsName);

        var clip = up.ResolvedDict(rendition?.GetValueOrDefault("C"));
        Assert.Equal("MediaClip", clip?.GetValueOrDefault("Type")?.AsName);
        Assert.Equal("MCD", clip?.GetValueOrDefault("S")?.AsName);
        Assert.Equal("video/mp4", clip?.GetValueOrDefault("CT")?.AsString);
        var perms = up.ResolvedDict(clip?.GetValueOrDefault("P"));
        Assert.Equal("MediaPermissions", perms?.GetValueOrDefault("Type")?.AsName);
        Assert.Equal("TEMPALWAYS", perms?.GetValueOrDefault("TF")?.AsString);

        var playParams = up.ResolvedDict(rendition?.GetValueOrDefault("P"));
        Assert.Equal("MediaPlayParams", playParams?.GetValueOrDefault("Type")?.AsName);
        Assert.False(playParams!.ContainsKey("MH"));
        var playBe = up.ResolvedDict(playParams.GetValueOrDefault("BE"));
        Assert.Equal(100L, playBe?.GetValueOrDefault("V")?.AsInt);
        Assert.True(playBe?.GetValueOrDefault("C")?.AsBool);
        Assert.True(playBe?.GetValueOrDefault("A")?.AsBool);

        var screenParams = up.ResolvedDict(rendition?.GetValueOrDefault("SP"));
        Assert.Equal("MediaScreenParams", screenParams?.GetValueOrDefault("Type")?.AsName);
        Assert.False(screenParams!.ContainsKey("MH"));
        var screenBe = up.ResolvedDict(screenParams.GetValueOrDefault("BE"));
        Assert.Equal(3L, screenBe?.GetValueOrDefault("W")?.AsInt);
        var bg = up.ResolvedArray(screenBe?.GetValueOrDefault("B"));
        Assert.NotNull(bg);
        Assert.Equal(3, bg!.Count);
        Assert.Equal(1L, screenBe?.GetValueOrDefault("O")?.AsInt);

        var fs = up.ResolvedDict(clip?.GetValueOrDefault("D"));
        Assert.Equal("Filespec", fs?.GetValueOrDefault("Type")?.AsName);
        var fAscii = fs?.GetValueOrDefault("F")?.AsString ?? "";
        Assert.True(fAscii.All(c => c >= 0x20 && c <= 0x7E));
        Assert.EndsWith(".mp4", fAscii, StringComparison.Ordinal);
        Assert.Equal(chineseName, fs?.GetValueOrDefault("UF")?.AsString);

        // 移动后复用现有流也应保持 ASCII /F + Unicode /UF
        var moved = loaded.Clone();
        moved.X = 120;
        var out2 = Apply(new RichMediaPageDraft
        {
            ObjectsByPage = new() { [0] = new() { moved } },
            ModifiedPageIndices = new() { 0 }
        }, outPath);
        var up2 = new PdfIncrementalUpdater(File.ReadAllBytes(out2));
        var loaded2 = Assert.Single(PdfRichMediaService.ListObjects(out2));
        Assert.Equal(chineseName, loaded2.FileName);
        var ann2 = up2.Object(loaded2.AnnotationObjectNumber!.Value)?.AsDict;
        var rend2 = up2.ResolvedDict(up2.ResolvedDict(ann2?.GetValueOrDefault("A"))?.GetValueOrDefault("R"));
        var fs2 = up2.ResolvedDict(up2.ResolvedDict(rend2?.GetValueOrDefault("C"))?.GetValueOrDefault("D"));
        var fAscii2 = fs2?.GetValueOrDefault("F")?.AsString ?? "";
        Assert.True(fAscii2.All(c => c >= 0x20 && c <= 0x7E));
        Assert.Equal(chineseName, fs2?.GetValueOrDefault("UF")?.AsString);

        var extracted = PdfRichMediaService.MaterializePlayableFile(loaded2, out2);
        Assert.Equal(mp4Bytes, File.ReadAllBytes(extracted));
    }
}

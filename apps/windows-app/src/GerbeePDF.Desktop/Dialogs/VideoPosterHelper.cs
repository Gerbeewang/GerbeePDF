// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GerbeePDF.Core;
using Windows.Graphics.Imaging;
using Windows.Media.Editing;
using Windows.Storage;
using Windows.Storage.Streams;

namespace GerbeePDF.Desktop.Dialogs;

/// <summary>
/// Windows 原生视频静帧与封面提取器（零第三方依赖）：
/// - 首选 WinRT Windows.Media.Editing.MediaComposition 精确按时间点抽帧（并智能避开纯黑/纯白淡入帧）；
/// - 失败时回退 ShellThumbnailHelper；
/// - 支持将用户上传的任意 WIC 图片（JPG/PNG/BMP/WebP/TIFF 等）规范编码为 RGB JPEG。
/// </summary>
public static class VideoPosterHelper
{
    public sealed record VideoInfo(TimeSpan Duration, uint Width, uint Height);

    public static async Task<VideoInfo?> TryGetVideoInfoAsync(string videoPath)
    {
        if (string.IsNullOrEmpty(videoPath) || !File.Exists(videoPath)) return null;
        try
        {
            var file = await StorageFile.GetFileFromPathAsync(videoPath);
            var clip = await MediaClip.CreateFromFileAsync(file);
            var props = clip.GetVideoEncodingProperties();
            return new VideoInfo(clip.OriginalDuration, props.Width, props.Height);
        }
        catch (Exception ex)
        {
            PdfRichMediaService.LogDiagnostic($"TryGetVideoInfoAsync failed for {videoPath}: {ex.Message}");
            return null;
        }
    }

    public static async Task<byte[]?> TryExtractFrameJpegAsync(string videoPath, TimeSpan position, int maxSide = 960)
    {
        if (string.IsNullOrEmpty(videoPath) || !File.Exists(videoPath)) return null;
        try
        {
            var file = await StorageFile.GetFileFromPathAsync(videoPath);
            var clip = await MediaClip.CreateFromFileAsync(file);
            var comp = new MediaComposition();
            comp.Clips.Add(clip);

            var props = clip.GetVideoEncodingProperties();
            int w = props.Width > 0 ? (int)props.Width : 640;
            int h = props.Height > 0 ? (int)props.Height : 360;
            var scale = Math.Min(1.0, maxSide / (double)Math.Max(w, h));
            int outW = Math.Max(16, (int)Math.Round(w * scale));
            int outH = Math.Max(16, (int)Math.Round(h * scale));

            var maxDur = clip.OriginalDuration > TimeSpan.FromMilliseconds(80)
                ? clip.OriginalDuration - TimeSpan.FromMilliseconds(50)
                : TimeSpan.Zero;
            var clamped = position < TimeSpan.Zero ? TimeSpan.Zero : (position > maxDur ? maxDur : position);

            using var stream = await comp.GetThumbnailAsync(clamped, outW, outH, VideoFramePrecision.NearestFrame);
            if (stream == null) return null;
            return await EncodeWinRtStreamToJpegAsync(stream, outW, outH);
        }
        catch (Exception ex)
        {
            PdfRichMediaService.LogDiagnostic($"TryExtractFrameJpegAsync failed for {videoPath} @ {position}: {ex.Message}");
            return null;
        }
    }

    public static byte[]? TryExtractDefaultPosterJpeg(string videoPath, int maxSide = 960)
    {
        try
        {
            return Task.Run(() => TryExtractDefaultPosterJpegAsync(videoPath, maxSide)).GetAwaiter().GetResult();
        }
        catch
        {
            return ShellThumbnailHelper.TryGetThumbnailJpeg(videoPath, maxSide);
        }
    }

    public static async Task<byte[]?> TryExtractDefaultPosterJpegAsync(string videoPath, int maxSide = 960)
    {
        if (string.IsNullOrEmpty(videoPath) || !File.Exists(videoPath)) return null;
        try
        {
            var file = await StorageFile.GetFileFromPathAsync(videoPath);
            var clip = await MediaClip.CreateFromFileAsync(file);
            var comp = new MediaComposition();
            comp.Clips.Add(clip);

            var props = clip.GetVideoEncodingProperties();
            int w = props.Width > 0 ? (int)props.Width : 640;
            int h = props.Height > 0 ? (int)props.Height : 360;
            var scale = Math.Min(1.0, maxSide / (double)Math.Max(w, h));
            int outW = Math.Max(16, (int)Math.Round(w * scale));
            int outH = Math.Max(16, (int)Math.Round(h * scale));

            var dur = clip.OriginalDuration;
            var safeMax = dur > TimeSpan.FromMilliseconds(80) ? dur - TimeSpan.FromMilliseconds(50) : TimeSpan.Zero;
            var candidates = new List<TimeSpan>();
            if (dur > TimeSpan.Zero)
            {
                candidates.Add(TimeSpan.FromSeconds(Math.Min(0.1, dur.TotalSeconds * 0.02)));
                candidates.Add(TimeSpan.FromSeconds(Math.Min(0.5, dur.TotalSeconds * 0.08)));
                candidates.Add(TimeSpan.FromSeconds(Math.Min(1.5, dur.TotalSeconds * 0.15)));
                candidates.Add(TimeSpan.FromSeconds(dur.TotalSeconds * 0.25));
                candidates.Add(TimeSpan.FromSeconds(dur.TotalSeconds * 0.50));
            }
            else
            {
                candidates.AddRange(new[] { TimeSpan.FromMilliseconds(100), TimeSpan.FromMilliseconds(500), TimeSpan.FromSeconds(1) });
            }

            byte[]? fallback = null;
            var seenBuckets = new HashSet<int>();
            foreach (var rawT in candidates)
            {
                var t = rawT < TimeSpan.Zero ? TimeSpan.Zero : (rawT > safeMax ? safeMax : rawT);
                var bucket = (int)Math.Round(t.TotalSeconds * 20);
                if (!seenBuckets.Add(bucket)) continue;

                using var stream = await comp.GetThumbnailAsync(t, outW, outH, VideoFramePrecision.NearestFrame);
                if (stream == null) continue;
                var jpeg = await EncodeWinRtStreamToJpegAsync(stream, outW, outH);
                if (jpeg == null || jpeg.Length == 0) continue;
                fallback ??= jpeg;
                var (mean, variance) = EvaluateJpegInformativeness(jpeg);
                // 优先选择非纯黑、非纯白且有画面细节的静帧
                if (mean > 18 && mean < 245 && variance > 25)
                {
                    return jpeg;
                }
            }
            if (fallback != null) return fallback;
        }
        catch (Exception ex)
        {
            PdfRichMediaService.LogDiagnostic($"MediaComposition default poster failed for {videoPath}: {ex.Message}");
        }

        // 回退 Shell 缩略图
        return ShellThumbnailHelper.TryGetThumbnailJpeg(videoPath, maxSide);
    }

    private static async Task<byte[]?> EncodeWinRtStreamToJpegAsync(ImageStream stream, int targetW, int targetH)
    {
        try
        {
            stream.Seek(0);
            var decoder = await Windows.Graphics.Imaging.BitmapDecoder.CreateAsync(stream);
            using var ms = new InMemoryRandomAccessStream();
            var encoder = await Windows.Graphics.Imaging.BitmapEncoder.CreateAsync(Windows.Graphics.Imaging.BitmapEncoder.JpegEncoderId, ms);
            var softwareBmp = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore);
            encoder.SetSoftwareBitmap(softwareBmp);
            encoder.BitmapTransform.ScaledWidth = (uint)Math.Max(16, Math.Min(targetW, (int)decoder.PixelWidth));
            encoder.BitmapTransform.ScaledHeight = (uint)Math.Max(16, Math.Min(targetH, (int)decoder.PixelHeight));
            var props = new BitmapPropertySet
            {
                { "ImageQuality", new BitmapTypedValue(0.86f, Windows.Foundation.PropertyType.Single) }
            };
            await encoder.BitmapProperties.SetPropertiesAsync(props);
            await encoder.FlushAsync();

            var size = (int)ms.Size;
            var outBytes = new byte[size];
            ms.Seek(0);
            await ms.ReadAsync(outBytes.AsBuffer(), (uint)size, InputStreamOptions.None);
            return outBytes;
        }
        catch
        {
            try
            {
                stream.Seek(0);
                using var netStream = stream.AsStreamForRead();
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.StreamSource = netStream;
                bmp.EndInit();
                bmp.Freeze();
                return EncodeBitmapSourceToJpeg(bmp);
            }
            catch
            {
                return null;
            }
        }
    }

    public static byte[]? EncodeImageFileToJpeg(string imagePath, int maxSide = 1280)
    {
        try
        {
            using var fs = new FileStream(imagePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var decoder = System.Windows.Media.Imaging.BitmapDecoder.Create(fs, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
            var frame = decoder.Frames[0];
            double scale = Math.Min(1.0, maxSide / (double)Math.Max(1, Math.Max(frame.PixelWidth, frame.PixelHeight)));
            int outW = Math.Max(1, (int)Math.Round(frame.PixelWidth * scale));
            int outH = Math.Max(1, (int)Math.Round(frame.PixelHeight * scale));

            var dv = new DrawingVisual();
            using (var ctx = dv.RenderOpen())
            {
                ctx.DrawRectangle(Brushes.White, null, new Rect(0, 0, outW, outH));
                ctx.DrawImage(frame, new Rect(0, 0, outW, outH));
            }
            var rtb = new RenderTargetBitmap(outW, outH, 96, 96, PixelFormats.Pbgra32);
            rtb.Render(dv);
            rtb.Freeze();
            return EncodeBitmapSourceToJpeg(rtb);
        }
        catch (Exception ex)
        {
            PdfRichMediaService.LogDiagnostic($"EncodeImageFileToJpeg failed for {imagePath}: {ex.Message}");
            return null;
        }
    }

    public static byte[]? EncodeBitmapSourceToJpeg(BitmapSource source, int quality = 86)
    {
        try
        {
            var encoder = new JpegBitmapEncoder { QualityLevel = Math.Clamp(quality, 20, 100) };
            encoder.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(source));
            using var ms = new MemoryStream();
            encoder.Save(ms);
            return ms.ToArray();
        }
        catch
        {
            return null;
        }
    }

    public static BitmapImage? LoadBitmapFromBytes(byte[]? bytes)
    {
        if (bytes == null || bytes.Length == 0) return null;
        try
        {
            var bmp = new BitmapImage();
            using var ms = new MemoryStream(bytes);
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.StreamSource = ms;
            bmp.EndInit();
            bmp.Freeze();
            return bmp;
        }
        catch
        {
            return null;
        }
    }

    private static (double MeanLuma, double Variance) EvaluateJpegInformativeness(byte[] jpeg)
    {
        var bmp = LoadBitmapFromBytes(jpeg);
        if (bmp == null) return (128, 100);
        try
        {
            const int sw = 32, sh = 32;
            var scaled = new TransformedBitmap(bmp, new ScaleTransform(sw / (double)Math.Max(1, bmp.PixelWidth), sh / (double)Math.Max(1, bmp.PixelHeight)));
            var conv = new FormatConvertedBitmap(scaled, PixelFormats.Bgra32, null, 0);
            var px = new byte[sw * sh * 4];
            conv.CopyPixels(px, sw * 4, 0);
            double sum = 0, sumSq = 0;
            int count = sw * sh;
            for (int i = 0; i + 3 < px.Length; i += 4)
            {
                double luma = 0.299 * px[i + 2] + 0.587 * px[i + 1] + 0.114 * px[i];
                sum += luma;
                sumSq += luma * luma;
            }
            double mean = sum / count;
            double variance = Math.Max(0, sumSq / count - mean * mean);
            return (mean, variance);
        }
        catch
        {
            return (128, 100);
        }
    }
}

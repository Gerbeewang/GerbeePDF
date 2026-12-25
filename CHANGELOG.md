# 更新日志 / Changelog

所有重要变更都会记录在此文件。版本号遵循 `vX.Y.Z`。

## v0.2.1 — 2026-12-25

### 中文
- **修复侧边栏右键「旋转 90°」看不到效果**：旋转/删页/提取后自动打开生成的新文件并保持当前页位置（此前只写新文件，界面仍显示旧文档，看起来像没反应）。
- **新增保存与另存为**：`⌘S` 保存（写回当前文件）、`⇧⌘S` 另存为；加密文档与临时转换文档自动走另存为；「文件」菜单新增对应菜单项。
- **修复最小化后 Dock 点击不弹出窗口**：`applicationShouldHandleReopen` 会恢复最小化/隐藏窗口；新增窗口离屏自愈（窗口完全在屏幕外或尺寸异常时自动居中恢复）。
- **修复系统「打开方式 / open -a 带文件 / 拖到 Dock」不打开文件**：`onOpenURL` 现在分发 `file://` 到打开逻辑（此前只处理 `gerbeepdf://`），并支持直接把 HTML / Word / RTF / 文本 / Markdown 自动转为临时 PDF 打开。
- 新增功能同步补充到 `FEATURES_GUIDE.md`。

### English
- **Fixed sidebar “Rotate 90°” having no visible effect**: rotate/delete/extract now reopen the generated file and keep the current page (previously only wrote the new file while the UI kept showing the old document).
- **Added Save & Save As**: `⌘S` saves in place, `⇧⌘S` opens Save As; encrypted and temporary documents automatically fall back to Save As; File menu items added.
- **Fixed Dock click not restoring a minimized window**: `applicationShouldHandleReopen` now deminiaturizes/hides properly, plus off-screen window self-healing (re-centers if completely off-screen or abnormally small).
- **Fixed system “Open With / open -a with file / drag to Dock” not opening files**: `onOpenURL` now routes `file://` to the open logic (previously only handled `gerbeepdf://`), and auto-converts HTML/Word/RTF/text/Markdown to a temporary PDF when opened.
- New features documented in `FEATURES_GUIDE.md`.

## v0.2.0 — 2026-12-25

### 中文
- **新增 PDF 工具箱（PDFExtrasKit，独立引擎模块）**：覆盖 PDF24 常见但原来缺失的 10+ 项能力，均为纯系统框架（PDFKit / CoreGraphics / CoreText / CoreImage）实现，不引入第三方引擎。
- **提取内嵌图片**：解析 PDF 内嵌图像对象（XObject /Image，支持嵌套 Form 与 ICCBased 色彩空间），统一解码后按所选格式重新编码导出（PNG 无损 / JPG 可调质量，非逐字节原样），支持最小像素过滤与去重。已知限制：暂不支持透明通道（SMask）与 1/2/4/16 位、索引色图片。
- **页面裁剪 / 改纸张 / 拼版**：裁剪页面（矢量保留、文字可搜索）；修改页面尺寸（A4/A3/A5/Letter/Legal/自定义 + 等比缩放居中）；N 合 1（2×1、2×2、3×2…）；小册子（骑马钉双面顺序，自动补 4 的倍数）；海报分块（放大后切块拼接打印）；一页拆两半。
- **修复损坏 PDF**：可读文件逐页重写；无法打开时纯字节扫描 `N G obj` 对象并重建经典 xref 表、重新生成 trailer。
- **拍平批注与表单**：通过重绘把批注/表单外观烘焙进页面，输出不可再编辑文档（文字仍可搜索）。
- **颜色与色域**：整本转灰度、反色（负片）、亮度/对比度/饱和度调整、CMYK 输出。
- **编辑文档属性**：标题/作者/主题/关键词/创建器/生成器可读可写。
- **文档对比**：逐页比较两个 PDF（像素差异 + 文本差异），列出差异页与差异比例。
- **导入转 PDF**：HTML、Word（.doc/.docx/.odt）、RTF、纯文本、Markdown 转矢量 PDF（含轻量 Markdown 渲染与中文编码兜底）。
- **批量工作流**：把压缩、水印、页眉页脚、置属性、灰度/反色、拍平、OCR、导出图片、导出 Word 串成流水线一次执行。
- **打印**：⌘P 直接打印当前文档；工具栏「打印」面板支持直接打印或 N 合 1 拼版后打印；文件菜单新增「导入文档并转为 PDF… / 批量工作流… / 对比两个 PDF… / 修复 PDF…」。
- **CLI 扩展**：新增 `extract-images`、`crop`、`pagesize`、`nup`、`booklet`、`poster`、`halve`、`repair`、`flatten`、`color`、`metadata`、`compare`、`import`、`workflow` 命令。
- **测试**：新增 11 个 Extras 冒烟测试（共 17 个全部通过）。

### English
- **New PDF toolbox (`PDFExtrasKit`, standalone engine module)** covering 10+ capabilities PDF24 has that were previously missing; implemented entirely with system frameworks (PDFKit / CoreGraphics / CoreText / CoreImage), no third-party engines.
- **Extract embedded images** from PDF image XObjects (nested forms + ICCBased color spaces supported); every image is decoded and re-encoded to the selected format (lossless PNG / adjustable-quality JPG — not byte-identical to the embedded stream), with min-size filter and dedup. Known limits: no SMask transparency, and 1/2/4/16-bit and Indexed images are skipped.
- **Crop / resize / imposition**: crop pages (vector preserved, text searchable); change page size (A4/A3/A5/Letter/Legal/custom, aspect-fit centered); N-up; booklet (saddle-stitch ordering, padded to multiple of 4); poster tiling; halve pages.
- **Repair broken PDFs**: rewrite readable files page-by-page; for unopenable files, byte-scan `N G obj` objects, rebuild the classic xref table and trailer.
- **Flatten annotations & forms** by redrawing pages into a fresh PDF; output is non-editable while text stays searchable.
- **Color & gamut**: grayscale, invert, brightness/contrast/saturation, CMYK.
- **Edit document metadata**: title/author/subject/keywords/creator/producer read & write.
- **Compare PDFs**: page-by-page pixel + text diff with per-page ratio and status.
- **Import to PDF**: HTML, Word (.doc/.docx/.odt), RTF, plain text, Markdown → vector PDF (lightweight Markdown renderer, Chinese encoding fallback).
- **Batch workflow**: chain compress, watermark, header/footer, metadata, grayscale/invert, flatten, OCR, export images, export Word in one run.
- **Printing**: ⌘P prints the current document; toolbar Print panel supports direct print or N-up print-then-print; File menu adds “Import document to PDF… / Batch workflow… / Compare PDFs… / Repair PDF…”.
- **CLI extensions**: `extract-images`, `crop`, `pagesize`, `nup`, `booklet`, `poster`, `halve`, `repair`, `flatten`, `color`, `metadata`, `compare`, `import`, `workflow`.
- **Tests**: 11 new extras smoke tests (17 total, all green).

## v0.1.0 — 2026-12-25

### 中文
- **P0 核心首发**：本地查看 / 搜索 / 缩略图虚拟滚动；页面组织（合并、拆分、删页、旋转、提取、重排）；导出图片（PNG/JPG/DPI/灰度/透明）；基础压缩调大小（无损/轻/均衡/强/极限 + 目标体积）。
- **Finder 右键菜单**：Finder Sync 扩展，选中 PDF/JPG/PNG 后展示「用 GerbeePDF 打开 / 快速合并为 PDF / 压缩 PDF / 导出为图片」，合并按自然排序输出到同目录并自动防重名；扩展状态检测、系统设置引导与 Quick Action 兜底。
- **系统集成**：`Info.plist` 完整声明 PDF/PNG/JPG/JPEG 文档类型与 UTType；URL Scheme `gerbeepdf://` 连接扩展与主 App。
- **检查更新**：请求 GitHub Releases API 对比版本号，展示更新日志、下载进度、离线兜底提示；下载完成提示可重新注册扩展/重启 Finder。
- **打赏**：关于弹窗「请作者喝咖啡」，展示微信支付 / 支付宝收款码（`assets/donate-qr-placeholder`）。
- **双架构胖包**：`packaging/macos/build.sh` 一键产出 `GerbeePDF.app`（arm64 + x86_64）与 `GerbeePDF-macOS-Universal.dmg`（含 Applications 拖拽布局与 `SHA256SUMS.txt`）；预留签名/公证钩子与 GitHub Actions 自动构建 Release。
- **P1/P2 引擎**：轻量批注、水印、页眉页脚、书签、加密/解密、清理元数据、真涂黑脱敏、表单填充与本地签章、元素体积分析；离线 OCR（Vision）与 Word 导出双策略（可编辑 RTF；保版面依赖可选 LibreOffice）。
- **协议**：主仓库 `LICENSE` 为 MITNC-1.1；GPL/AGPL 风险组件不进入主仓库，详见 `THIRD_PARTY_NOTICES.md`。

### English
- **P0 core launch**: local viewing / search / virtualized thumbnails; page organization (merge, split, delete, rotate, extract, reorder); image export (PNG/JPG, DPI, grayscale, transparency); basic compression (lossless/light/balanced/strong/extreme + target size).
- **Finder context menu**: Finder Sync extension exposing Open with GerbeePDF / Quick Merge to PDF / Compress PDF / Export as Images, natural-order merging to the same folder with collision-safe naming, extension status detection, System Settings guidance and Quick Action fallback.
- **System integration**: complete document types & UTTypes for PDF/PNG/JPG/JPEG in `Info.plist`; `gerbeepdf://` URL scheme bridges extension and main app.
- **Update checker**: GitHub Releases API version comparison, changelog, download progress, offline fallback; post-download hint to re-register the extension / restart Finder.
- **Donation**: “Buy the author a coffee” panel showing WeChat Pay / Alipay QR codes from `assets/donate-qr-placeholder`.
- **Universal fat bundle**: one-command `packaging/macos/build.sh` producing `GerbeePDF.app` (arm64 + x86_64) and `GerbeePDF-macOS-Universal.dmg` with Applications drop layout and `SHA256SUMS.txt`; signing/notarization hooks and GitHub Actions release workflow included.
- **P1/P2 engines**: lightweight annotations, watermark, header/footer, bookmarks, encrypt/decrypt, metadata cleanup, true redaction, form fill & local signature stamp, element size analysis; offline OCR (Vision) and dual-strategy Word export (editable RTF; layout-preserving requires optional LibreOffice).
- **Licensing**: root `LICENSE` is MITNC-1.1; GPL/AGPL-risky components stay outside the main repo — see `THIRD_PARTY_NOTICES.md`.

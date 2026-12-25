# 更新日志 / Changelog

所有重要变更都会记录在此文件。版本号遵循 `vX.Y.Z`。

## v0.1.0 — 2026-12-25

### 中文
- **P0 核心首发**：本地查看 / 搜索 / 缩略图虚拟滚动；页面组织（合并、拆分、删页、旋转、提取、重排）；导出图片（PNG/JPG/DPI/灰度/透明）；基础压缩调大小（无损/轻/均衡/强/极限 + 目标体积）。
- **Finder 右键菜单**：Finder Sync 扩展，选中 PDF/JPG/PNG 后展示「用 GerbeePDF 打开 / 快速合并为 PDF / 压缩 PDF / 导出为图片」，合并按自然排序输出到同目录并自动防重名；扩展状态检测、系统设置引导与 Quick Action 兜底。
- **系统集成**：`Info.plist` 完整声明 PDF/PNG/JPG/JPEG 文档类型与 UTType；URL Scheme `gerbeepdf://` 连接扩展与主 App。
- **检查更新**：请求 GitHub Releases API 对比版本号，展示更新日志、下载进度、离线兜底提示；下载完成提示可重新注册扩展/重启 Finder。
- **打赏占位**：关于弹窗「请作者喝咖啡」，仅占位二维码槽位（`assets/donate-qr-placeholder`），不含真实收款信息。
- **双架构胖包**：`packaging/macos/build.sh` 一键产出 `GerbeePDF.app`（arm64 + x86_64）与 `GerbeePDF-macOS-Universal.dmg`（含 Applications 拖拽布局与 `SHA256SUMS.txt`）；预留签名/公证钩子与 GitHub Actions 自动构建 Release。
- **P1/P2 引擎**：轻量批注、水印、页眉页脚、书签、加密/解密、清理元数据、真涂黑脱敏、表单填充与本地签章、元素体积分析；离线 OCR（Vision）与 Word 导出双策略（可编辑 RTF；保版面依赖可选 LibreOffice）。
- **协议**：主仓库 `LICENSE` 为 MITNC-1.1；GPL/AGPL 风险组件不进入主仓库，详见 `THIRD_PARTY_NOTICES.md`。

### English
- **P0 core launch**: local viewing / search / virtualized thumbnails; page organization (merge, split, delete, rotate, extract, reorder); image export (PNG/JPG, DPI, grayscale, transparency); basic compression (lossless/light/balanced/strong/extreme + target size).
- **Finder context menu**: Finder Sync extension exposing Open with GerbeePDF / Quick Merge to PDF / Compress PDF / Export as Images, natural-order merging to the same folder with collision-safe naming, extension status detection, System Settings guidance and Quick Action fallback.
- **System integration**: complete document types & UTTypes for PDF/PNG/JPG/JPEG in `Info.plist`; `gerbeepdf://` URL scheme bridges extension and main app.
- **Update checker**: GitHub Releases API version comparison, changelog, download progress, offline fallback; post-download hint to re-register the extension / restart Finder.
- **Donation placeholder**: “Buy the author a coffee” button with a QR placeholder slot only (`assets/donate-qr-placeholder`), no real payment info.
- **Universal fat bundle**: one-command `packaging/macos/build.sh` producing `GerbeePDF.app` (arm64 + x86_64) and `GerbeePDF-macOS-Universal.dmg` with Applications drop layout and `SHA256SUMS.txt`; signing/notarization hooks and GitHub Actions release workflow included.
- **P1/P2 engines**: lightweight annotations, watermark, header/footer, bookmarks, encrypt/decrypt, metadata cleanup, true redaction, form fill & local signature stamp, element size analysis; offline OCR (Vision) and dual-strategy Word export (editable RTF; layout-preserving requires optional LibreOffice).
- **Licensing**: root `LICENSE` is MITNC-1.1; GPL/AGPL-risky components stay outside the main repo — see `THIRD_PARTY_NOTICES.md`.

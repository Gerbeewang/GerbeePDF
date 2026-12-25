# GerbeePDF

本地离线、无云端的 macOS PDF 桌面工作台（体验对标 Adobe Acrobat DC 的本地能力）。
**彻底不做**：云存储、分享链接、多人协作批注、云端 AI 摘要。所有处理在本机完成，大文件以文件路径流转。

- 授权：主仓库为 **MITNC-1.1**（Source-Available，非 OSI 开源），见 [LICENSE](LICENSE)
- 第三方与 GPL/AGPL 隔离说明：[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
- 版本记录：[CHANGELOG.md](CHANGELOG.md)

## 功能分层

### P0（首发已实现）
- 本地查看 / 文本搜索 / 缩略图虚拟滚动（`LazyVStack`）
- 页面组织：合并、拆分、删页、旋转、提取、重排（支持 PDF + JPG/PNG 混合拼页）
- 导出图片：PNG / JPG、可调 DPI（72–600）、质量、灰度、透明背景
- 基础压缩调大小：无损 / 轻度 / 均衡 / 强力 / 极限，支持“目标体积”自动逐级搜索
- Finder 右键菜单：用 GerbeePDF 打开 / 快速合并为 PDF / 压缩 PDF / 导出为图片
- 检查更新（GitHub Releases API）、关于弹窗与“请作者喝咖啡”占位槽位

### P1（引擎与 UI 已提供）
- 轻量批注（高亮 / 便签 / 自由文本）
- 水印、页眉页脚、书签（`CGPDFContextSetOutline` 持久化）
- 加密 / 解密、清理元数据
- 真涂黑脱敏（整页栅格化 + 覆盖黑块，底层文本不可提取）
- 基础填表与本地签章（Stamp 图片）
- 元素体积分析（按 PDF 对象近似统计）

### P2（可扩展模块，已实现基础版）
- 离线 OCR（Apple Vision `VNRecognizeTextRequest`；可选去背景增强；生成可搜索 PDF）
- 导出 Word 双策略：**可编辑**（RTF，可被 Word/WPS 打开）/ **保版面**（依赖可选 LibreOffice 扩展包，不随主仓库分发）

> OCR 与 Word 保版面属于“可切换/扩展模块”：系统自带能力不可用或未安装可选扩展时，功能会给出手动引导，不影响主程序启动。

## 目录结构

```
GerbeePDF/
├── apps/
│   ├── macos-app/
│   │   ├── Sources/GerbeePDFApp/          # SwiftUI 主 App（查看/组织/导出/压缩/更新/打赏/设置）
│   │   └── Sources/GerbeePDFFinderSync/   # Finder Sync Extension（右键菜单）
│   └── cli/                               # 命令行伴侣 gerbeepdf（发布包内名 gerbeepdf-cli）
├── engines/
│   ├── pdf-core/                          # 核心模型、页面组织、栅格化、搜索（PDFCoreKit）
│   ├── compress/                          # 压缩引擎（PDFCompressKit）
│   ├── convert/                           # P1 批注/水印/加密/脱敏/表单/分析（PDFConvertKit）
│   └── ocr/                               # P2 离线 OCR + Word 导出（PDFOCRKit）
├── packaging/macos/                       # 双架构打包脚本、Info.plist、entitlements、Quick Action 脚本
├── assets/donate-qr-placeholder/          # 打赏二维码占位槽位（不含真实收款信息）
├── tests/                                 # 测试目录
├── .github/workflows/build-release.yml    # GitHub Actions 自动构建 Release
├── Package.swift                          # SPM 工程（一次构建双架构）
├── LICENSE                                # MITNC-1.1
├── THIRD_PARTY_NOTICES.md
└── CHANGELOG.md
```

## 快速开始（开发）

要求：macOS 14+、Xcode 16+（含 Swift 5.9+ 工具链）。

```bash
# 调试构建
swift build

# 运行 CLI
swift run gerbeepdf help
swift run gerbeepdf info /path/to/file.pdf

# 运行 App（开发）
swift run GerbeePDFApp
```

## 双架构出包（Universal Binary）

```bash
bash packaging/macos/build.sh
```

输出：

```
dist/GerbeePDF.app                              # arm64 + x86_64 Universal
dist/GerbeePDF-macOS-Universal.dmg              # 含 Applications 拖拽布局 + 安装说明
dist/SHA256SUMS.txt
```

脚本内置硬校验：主 App、CLI、Finder 扩展三个二进制必须同时包含 `arm64` 与 `x86_64`，否则失败退出。

### 签名与公证（预留钩子）

默认使用 ad-hoc 签名，供本地测试与开源构建使用。正式分发时设置环境变量：

```bash
export SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export NOTARIZE=1
export NOTARY_PROFILE="gerbeepdf-notary"   # 或用 APPLE_ID / APPLE_TEAM_ID / APPLE_APP_PASSWORD
bash packaging/macos/build.sh
```

## Finder 右键菜单与兜底

1. 首次打开 App 后，进入 **系统设置 → 通用 → 登录项与扩展 → 文件扩展**，勾选 GerbeePDF。
2. 在 Finder 选中 1 个或多个 PDF / JPG / PNG，右键即可看到：
   - 用 GerbeePDF 打开
   - 快速合并为 PDF（按自然排序合并，输出到同目录并自动防重名）
   - 压缩 PDF
   - 导出为图片
3. 若右键菜单未刷新：在 App 内「访达右键菜单」面板点 **重新注册扩展 / 重启访达**，或重新登录系统。
4. 扩展无法启用时的兜底：运行 `bash packaging/macos/create-quick-action.sh` 安装 Automator 快速操作（合并 / 压缩），也可以把文件拖到主窗口/Dock 图标。

## 检查更新与打赏

- 关于弹窗与设置页均有“检查更新”，请求 GitHub Releases API 对比 `vX.Y.Z`，展示更新日志与下载进度；离线时给出提示和手动 Releases 链接。
- “请作者喝咖啡”仅提供**占位二维码槽位**（`assets/donate-qr-placeholder`），不含真实收款二维码或个人信息；由维护者确认后自行替换。

## 命令行工具 `gerbeepdf`

```bash
gerbeepdf info file.pdf
gerbeepdf text file.pdf --pages 1-3
gerbeepdf merge out.pdf a.pdf b.png
gerbeepdf split file.pdf --mode each --out ./out
gerbeepdf delete file.pdf --pages 2,4 --out out.pdf
gerbeepdf rotate file.pdf --pages 1 --degrees 90 --out out.pdf
gerbeepdf extract file.pdf --pages 1,3 --out out.pdf
gerbeepdf reorder file.pdf --order 3,1,2 --out out.pdf
gerbeepdf images file.pdf --out ./imgs --format jpg --dpi 150
gerbeepdf compress file.pdf --out small.pdf --preset balanced --target 2MB
gerbeepdf watermark file.pdf --text "机密" --out wm.pdf
gerbeepdf encrypt file.pdf --password secret --out enc.pdf
gerbeepdf decrypt enc.pdf --password secret --out dec.pdf
gerbeepdf redact file.pdf --page 1 --rect 40,740,200,40 --out red.pdf
gerbeepdf ocr scan.pdf --out searchable.pdf
```

## 架构与数据流

- **引擎层**（`engines/*`）是纯 Swift 库，基于系统框架 PDFKit / CoreGraphics / Vision；不依赖第三方商用 SDK。
- **App 层**只持有 `PDFDocument` 与路径，不做整本 PDF 的内存拷贝；缩略图按需异步渲染，列表使用虚拟滚动。
- **Finder 扩展**运行在沙盒中，只负责菜单与收集路径，通过 `gerbeepdf://` URL Scheme + App Group 容器 + 分布式通知三通道唤起主 App 处理文件。
- **合规隔离**：GPL/AGPL（如 Poppler、Ghostscript）或大体积引擎不进入主仓库；需要时以独立可选扩展包/外部二进制的方式由用户自行安装。

## 已知限制与后续方向

- PDFKit 写回会丢失 PDFOutline：书签功能通过 CoreGraphics 重新生成文档实现，会丢弃页内批注/表单（UI 已有橙色提示）。
- 栅格化压缩会移除可选中文本；可后续结合 OCR 生成可搜索文本层（`PDFOCRKit.makeSearchablePDF` 已提供）。
- 未做代码签名证书的公开构建会触发 Gatekeeper 提示，正式发布请走 `SIGN_IDENTITY` + 公证。
- 未实现 PDF 表单的完整外观生成、PDF/A、数字证书签名（PKI）等专业功能。

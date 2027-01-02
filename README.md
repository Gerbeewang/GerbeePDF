# GerbeePDF

本地离线、无云端的桌面 PDF 工作台（体验对标 Adobe Acrobat DC 的本地能力）：当前正式提供 **macOS Universal（arm64 + x86_64）** 版本，并已在同仓独立目录规划建设 **Windows x64** 客户端（见 [apps/windows-app/README.md](apps/windows-app/README.md)）。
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
- 检查更新（GitHub Releases API）、关于弹窗与“请作者喝咖啡”（微信 / 支付宝收款码）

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

### P3（v0.2.0 扩展工具箱，独立模块 PDFExtrasKit）
- 提取 PDF 内嵌图片（XObject /Image，支持嵌套 Form；统一解码后按所选格式重新编码为 PNG/JPG，支持最小像素过滤与去重）
- 页面裁剪、修改页面尺寸（A4/A3/A5/Letter/Legal/自定义，可等比缩放居中）
- N 合 1（每张纸多页）、小册子（骑马钉双面顺序）、海报分块（放大切块拼接打印）、一页拆两半
- 修复损坏 PDF（重建交叉引用表 / 重写文档结构）
- 拍平批注与表单（输出不可再编辑，文字仍可搜索）
- 颜色与色域：整本转灰度、反色、亮度/对比度/饱和度、CMYK
- 编辑文档属性（标题/作者/主题/关键词/创建器/生成器）
- 文档对比（逐页像素 + 文本差异）
- 导入转 PDF：HTML、Word（.doc/.docx/.odt）、RTF、纯文本、Markdown
- 批量工作流（压缩/水印/页眉页脚/属性/灰度/反色/拍平/OCR/导出图片/导出 Word）
- 打印：⌘P 直接打印；打印面板支持 N 合 1 拼版后打印

## 目录结构（双平台物理隔离）

macOS 与 Windows 源码、工程与打包目录严格隔离、互不串扰；双端共用静态资源统一放在 `assets/`，版本号与许可/换行符门禁统一由根目录 `VERSION` 与 `scripts/check-version-sync.sh` 校验。

```
GerbeePDF/
├── apps/
│   ├── macos-app/                         # [macOS 专属] SwiftUI 主 App + Finder Sync 扩展
│   │   ├── Sources/GerbeePDFApp/          # 查看/组织/导出/压缩/更新/打赏/设置
│   │   └── Sources/GerbeePDFFinderSync/   # Finder Sync Extension（右键菜单）
│   ├── cli/                               # [macOS 专属] 命令行伴侣 gerbeepdf（发布包内名 gerbeepdf-cli）
│   └── windows-app/                       # [Windows 专属] .NET 8 WPF 客户端、CLI(gerbeepdf-cli.exe) 与 xUnit 测试
├── engines/                               # [macOS 专属] Swift 引擎库（PDFCoreKit/Compress/Convert/OCR/Extras）
│   ├── pdf-core/                          # 核心模型、页面组织、栅格化、搜索（PDFCoreKit）
│   ├── compress/                          # 压缩引擎（PDFCompressKit）
│   ├── convert/                           # P1 批注/水印/加密/脱敏/表单/分析（PDFConvertKit）
│   ├── ocr/                               # P2 离线 OCR + Word 导出（PDFOCRKit）
│   └── extras/                            # P3 扩展工具箱（PDFExtrasKit）
├── tests/                                 # [macOS 专属] SwiftPM 单元测试与回归测试
├── Package.swift                          # [macOS 专属] SPM 工程（一次构建双架构）
├── packaging/
│   ├── macos/                             # [macOS 专属] 双架构打包脚本、Info.plist、entitlements、Quick Action
│   └── windows/                           # [Windows 专属] PowerShell 构建脚本、Inno Setup 6 脚本与 AppIcon.ico
├── assets/donate-qr-placeholder/          # [双端共享] 打赏收款码（微信 / 支付宝，运行时读取）
├── scripts/check-version-sync.sh          # [双端门禁] 版本一致、PDFsharp 许可红线与 CRLF 换行符校验
├── .github/workflows/
│   ├── ci-check.yml                       # push / PR 常驻保护（门禁 + 按路径触发 macOS/Windows 测试）
│   └── build-release.yml                  # Tag / 手动出包流水线（当前仍双端构建，单端发布须先完成适配）
├── VERSION                                # 全局发布编号（X.Y.Z），不等于两端均已发布该版本
├── AGENTS.md                              # 唯一权威工程规则（CLAUDE.md / Copilot / Cursor 均指向此处）
├── FEATURES_GUIDE.md                      # 唯一功能使用教程与功能索引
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

## 平台开发与发布策略

- **macOS 优先、Windows 按需维护**：新增功能默认只做 macOS，通过实机验收后可单独发布；Windows 默认修 Bug / 打补丁，不再自动跟做每个 macOS 新功能。
- **共用版本序列，独立发包**：一次发布可为「仅 macOS / 仅 Windows / 双端」，没有改动的平台不重新打包、不提醒空更新，保留上次实际发布版本；相同版本号不代表功能完全一致，平台差异以 [FEATURES_GUIDE.md](FEATURES_GUIDE.md) 和更新日志为准。
- **允许跳号，不改旧版**：例如 macOS 连续升级至 `2.0.0`，Windows 可仍为 `1.5.6`；之后 Windows 修复 Bug 时直接发布下一全局版本（如仅 Windows 的 `2.0.1`），不补发中间版本，也不向已公开的 `v2.0.0` Release 事后补包或改写 Tag。
- **实施前置条件**：当前 CI 和客户端仍依赖双端发包与共用 latest。首次单端正式发版前，必须先完成选择平台构建、按平台发现最新可用更新、国内镜像双平台独立指针及旧客户端兼容迁移，并完成回归与实际检查更新冒烟。**本节是目标策略，不表示这些适配已经完成。**所有 Agent 的完整执行规则以 [AGENTS.md](AGENTS.md) 为准。

## 检查更新与打赏

- 关于弹窗与设置页均有“检查更新”，请求 GitHub Releases API 对比 `vX.Y.Z`，展示更新日志与下载进度；离线时给出提示和手动 Releases 链接。单端发布启用后，检查更新必须只提示本平台实际可用的新版，不能把另一平台的新版本当成本平台更新。
- “请作者喝咖啡”展示微信支付 / 支付宝收款码（`assets/donate-qr-placeholder/`），由项目维护者提供，仅用于自愿打赏。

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

# 扩展工具（v0.2.0）
gerbeepdf extract-images file.pdf --out ./imgs
gerbeepdf crop file.pdf --rect 50,50,300,400 --out cropped.pdf
gerbeepdf pagesize file.pdf --size a4 --out a4.pdf
gerbeepdf nup file.pdf --out nup.pdf --cols 2 --rows 2
gerbeepdf booklet file.pdf --out booklet.pdf
gerbeepdf poster file.pdf --out poster.pdf --scale 2
gerbeepdf halve file.pdf --out half.pdf --vertical
gerbeepdf repair broken.pdf --out fixed.pdf
gerbeepdf flatten file.pdf --out flat.pdf
gerbeepdf color file.pdf --mode grayscale --out gray.pdf
gerbeepdf metadata file.pdf --out meta.pdf --title "标题" --author "作者"
gerbeepdf compare a.pdf b.pdf
gerbeepdf import page.html --out page.pdf
gerbeepdf workflow file.pdf --out out.pdf --steps "compress:balanced;watermark:机密;flatten"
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
- 颜色类处理（灰度/反色/调色/CMYK）会逐页栅格化，文字变为图像；可配合 OCR 重新生成可搜索文本层。
- 导入转 PDF 使用系统文本解析（HTML/Word/RTF/纯文本/Markdown），复杂排版（分栏、图表）可能与原版有差异。

## 需求提报模板（提需求前必读）

> 填写规则（不按模板填的直接打回，不排期）：
> 1. 一条需求填一份，别把三件事揉在一张表里。
> 2. 「场景」写人和事，不写实现方案；想加按钮/加菜单/用某算法，写到「参考」里。
> 3. 「期望结果」必须可观察、可验证——别人照着能判断做没做对。
> 4. 「验收标准」至少写 2 条；写不出来说明还没想清楚，先想清楚再提。
> 5. 提交前对照 [FEATURES_GUIDE.md](FEATURES_GUIDE.md) 查重：已有/近似功能写清楚「现有哪里不够」，不要提重复入口。

把下面模板整体复制出来填写：

```markdown
# GerbeePDF 需求提报

## 一、基本信息
- **需求标题**：（一句话，动宾结构，如「导出图片时保留透明背景」）
- **提报人 / 日期**：
- **平台**：☐ macOS  ☐ Windows  ☐ 双端
- **优先级**：☐ P0 不能用/丢数据  ☐ P1 严重影响效率  ☐ P2 锦上添花
- **类型**：☐ 新功能  ☐ 体验优化  ☐ Bug 修复  ☐ 性能问题

## 二、使用场景（先说人和事）
- **谁、在干什么**：
- **现在的做法**：
- **痛点在哪、多久一次**：（现在多花多少时间/步骤，出过什么错）
- **不做会怎样**：

## 三、期望结果
- **期望软件表现出什么**：（描述用户看到/操作到的结果，不写底层实现）
- **明确不做的边界**：（防止需求膨胀，如「只处理文字型 PDF，不用管扫描件」）
- **参考**：（可选：其它产品的哪个功能、截图、录屏、示例 PDF 路径）

## 四、验收标准（做完后照着勾，能实际点开验证）
1. 
2. 
3. 

## 五、补充材料
- **示例文件 / 截图 / 录屏**：
- **查重结论**：（对照 FEATURES_GUIDE.md：已有功能名 / 无重复 / 近似功能是 ____，需要增强的是 ____)
```

好需求 vs 坏需求对照：

| ❌ 坏例子 | ✅ 好例子 |
|---|---|
| 加个 AI 功能 | 背景：写论文要看大量 PDF，需要快速知道一篇论文讲什么。期望：选中 PDF 后一键生成 200 字以内的中文摘要。验收：① 中英文学术 PDF 都能出摘要；② 全程本地处理，不上传文件；③ 30 页以内 20 秒内出结果 |
| 压缩太烂了 | 场景：每周把 50MB 的合同扫描件压到 10MB 内发微信。现在「强力」档文字糊到看不清公章编号。期望：增加「保留小字清晰度」优先模式。验收：① 同档位下 8pt 以上文字可辨认；② 体积不高于原文件 25% |
| 界面太丑了 | 场景：暗色桌面下打开软件白底刺眼。期望：跟随系统深浅色模式。验收：① 系统切深色后重启 App 生效；② 阅读区、侧栏、弹窗全部适配，无白底残留 |

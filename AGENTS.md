# AGENTS.md


## 通用工作规则

- 任务完成后做冒烟测试：实际运行或打开验证结果，不只看代码。
- 回复用中文；说明改了什么、怎么验证的、还有什么没做。
- 不确定的地方先说清假设，不要默默猜。
- 动手前先读现有代码，沿用项目已有的写法、命名和结构。
- 改动保持最小范围，不顺手重构无关代码。
- 执行中遇到项目特有的约定、用户明确提出的要求、或反复踩坑的经验，主动写入当前项目的 `AGENTS.md`「项目特殊规则」一节，不要只留在对话里。

## Git 与版本号

- 每次完成代码改动后，主动在本地 `git commit`，留存一个历史版本；提交后询问用户是否要推送到 GitHub 仓库（`git push` 前必须得到确认）。
- 版本号格式 `vX.Y.Z`，基于项目当前版本递增：
  - 修 bug：末位 +1，例如 `v0.1.0` → `v0.1.1`
  - 加功能：中间位 +1，例如 `v0.1.1` → `v0.2.0`
  - 大版本更新：判断需要升大版本号时，先询问用户再改。
- 版本号写在项目已有的版本文件里（如 `package.json`、`pyproject.toml` 等），并同步更新 `CHANGELOG`（如果有）。
- 上传 GitHub 时（仓库描述、Release 说明、PR/Issue 等对外描述），必须中英文对照：一段中文、一段英文，交替撰写。


### 项目特殊规则（AI 自行维护）

> 以下规则由 AI 在执行过程中自动追加，用户无需手动填写。遇到项目特有的约定、用户明确要求、反复踩坑的经验时，直接写入本节。

- **双架构是硬门槛**：主 App、Finder 扩展、CLI 必须同时含 `arm64` 与 `x86_64`；`packaging/macos/build.sh` 已内置 `lipo -archs` 硬校验，任何改动后都要跑一遍并确认三个二进制均为 `x86_64 arm64`。
- **APFS 大小写不敏感坑**：App 可执行文件 `Contents/MacOS/GerbeePDF` 与 CLI `gerbeepdf` 会被视为同一文件而互相覆盖；包内 CLI 固定命名为 `gerbeepdf-cli`，不要改回。
- **Finder 扩展**：必须链接 `-e _NSExtensionMain` 且带 `com.apple.security.app-sandbox`（否则 pkd 拒绝加载）；扩展与主 App 的通信以 `gerbeepdf://` URL Scheme 为主通道（App Group 容器在未配置 entitlement 时对沙盒扩展不可见）。
- **PDFKit 写回限制**：`PDFDocument.write` 会丢失 `PDFOutline` 与部分元数据；书签用 `CGPDFContextSetOutline` 重建 PDF 持久化（会丢批注/表单）；加密文档解密需逐页复制到全新 `PDFDocument` 再写，否则仍带加密标记；清理元数据用 `doc.documentAttributes = [:]`。
- **压缩体积**：纯矢量小 PDF 栅格化后可能反而更大；`PDFCompressor` 若所有档位都不小于原文件，会保留原文件并给出提示。栅格化压缩以 JPEG 编码后回读的 CGImage 为源，才能让 CoreGraphics 用 `DCTDecode` 流嵌入。
- **签名与公证**：默认 ad-hoc 签名；正式包用环境变量 `SIGN_IDENTITY`（Developer ID Application）+ `NOTARIZE=1`（`NOTARY_PROFILE` 或 `APPLE_ID/APPLE_TEAM_ID/APPLE_APP_PASSWORD`）驱动，密钥不进仓库（`Config/Local.xcconfig` 已 gitignore）。
- **打赏二维码**：用户已明确提供并授权提交的微信/支付宝收款码放在 `assets/donate-qr-placeholder/`（`donate-wechat.png`、`donate-alipay.jpg`），由资源文件运行时读取、不硬编码进源码；以后若要更换仍先问用户。
- **合规**：根目录 `LICENSE` 是 MITNC-1.1（source-available，非 OSI 开源）；GPL/AGPL 风险或大体积引擎（Poppler、Ghostscript 等）禁止进主仓库，只作为独立可选扩展包/外部二进制，详见 `THIRD_PARTY_NOTICES.md`。
- **CI 产物路径**：`packaging/macos/build.sh` 必须用 `swift build ... --show-bin-path` 动态解析产物目录；本地 Swift 6.4 输出到 `<scratch>/out/Products/Release`，而 GitHub Actions（Xcode 16 / Swift 6.0）走 xcodebuild 后端输出到 `<scratch>/apple/...`，写死路径会让推 tag 自动发布在 `ls` 步骤失败。
- **本地验证习惯**：`swift test` 应保持全绿（17 个冒烟测试，含 OCR）；出包后用 `open dist/GerbeePDF.app` 实机启动并打开 PDF 截图确认，CLI 用 `gerbeepdf-cli info` 验证。
- **功能清单表格（唯一功能索引）**：根目录 `FEATURES_GUIDE.md` 是用户维护的「功能 → 怎么使用（使用教程）」两列表格。**以后每增加一个新功能，必须在 `FEATURES_GUIDE.md` 对应分类下继续向下补充一行（功能 + 操作教程）**；**用户提出想加新功能时，先读 `FEATURES_GUIDE.md` 查重**，已有相同/近似的功能就沿用或增强，不要重复造入口，确认无重复再开发。
- **代码审计报告约定**：本地代码审计专用文件夹为根目录下的 `audit/`，主报告文件为 `audit/BUG_AUDIT_REPORT.md`（已在 `.gitignore` 中配置忽略，普通可见文件夹、不放进 `.git/` 隐藏目录，也绝不提交或上传到 GitHub）。**以后只要用户提到「审计一下代码」（或复审代码、检查源码 Bug），必须在完成源码审计与验证后自动创建/更新 `audit/BUG_AUDIT_REPORT.md`**（核销已修好项，写清未修完或新引入的 Bug 位置、原因与解决方法）；若用户要求只审计不修代码，则仅更新该审计文档，不动业务源码。
- **双平台目录绝对隔离**：macOS 现有工程（`Package.swift`、`engines/`、`apps/macos-app/`、`apps/cli/`、`packaging/macos/`、`tests/`）与 Windows 工程（`apps/windows-app/`、`packaging/windows/`）严格隔离、互不串扰；双端共享静态资源统一放 `assets/`（如打赏收款码 `assets/donate-qr-placeholder/`，运行时读取不硬编码）。改动 Windows 时不得破坏 macOS 的 `swift test` 与 `packaging/macos/build.sh`。
- **双平台统一版本号与门禁校验**：根目录 `VERSION` 为统一版本基准（`X.Y.Z`）；Windows 工程（`apps/windows-app/Directory.Build.props`）与打包脚本（`packaging/windows/build.ps1`）直接读取 `VERSION`，macOS 仍由 `engines/pdf-core/Sources/PDFCoreKit/GerbeePDFInfo.swift` 驱动。每次升版必须保持根目录 `VERSION`、`GerbeePDFInfo.swift` 与 Git Tag（`vX.Y.Z`）严格一致，本地与 CI 均通过 `bash scripts/check-version-sync.sh` 强校验；同一个 GitHub Release 同时发布 `GerbeePDF-macOS-Universal.dmg`、`GerbeePDF-Windows-x64-Setup.exe` 与统一 `SHA256SUMS.txt`。
- **不再打包 Windows 便携版**：以后无需打包、上传或发布 `GerbeePDF-Windows-x64-Portable.zip`（所有 Windows 用户统一安装 `GerbeePDF-Windows-x64-Setup.exe`）；`packaging/windows/build.ps1` 与 `.github/workflows/build-release.yml` 仅产出 `Setup.exe` 与校验清单。既有源码中的 `.portable` 检测及对应单测暂保留不删，确保早期便携版用户检查更新时可正常打开 Releases 页面改下安装版。
- **Windows 依赖合规与命名红线**：`apps/windows-app/Directory.Packages.props` 中 `PDFsharp-WPF` 必须严格锁定 `6.2.4`（最终 MIT 版本），**严禁升至 `>= 6.5.0`**（6.5+ 已改为 AGPL-3.0 / 商业双许可）；禁止引入 `SixLabors.ImageSharp`（商业分割许可）及任何 GPL/AGPL 风险包（Poppler / Ghostscript / MuPDF / iText 等），由 `scripts/check-version-sync.sh` 自动拦截。受 Windows NTFS 大小写不敏感限制，Windows CLI 固定命名为 `gerbeepdf-cli.exe`，避免与 `GerbeePDF.exe` 冲突；便携版目录内置 `.portable` 标记，Windows `UpdateChecker` 严格只匹配对应形态的 Windows x64 资产，绝不回退下载 `.dmg`。
- **双端开发与发版节奏**：以后新增功能默认**先只做 macOS 版**，待用户在本机实机验收通过后，再对照 macOS 行为一比一实现 Windows 版（期间互不串改对方目录）；双端功能齐平后再统一升版本号（同步更新 `VERSION`、`GerbeePDFInfo.swift`、`CHANGELOG.md`、`FEATURES_GUIDE.md`）并打单 Tag 同步发布双平台 Release。
- **双端版本号语义与单端微调规则**：
  - `X.Y`（大/中版本号）代表双端核心功能基线对齐（以 `FEATURES_GUIDE.md` 能力清单为准；平台原生交互/布局允许按系统习惯差异化，不强求像素一致）。
  - 正式发版前的反复 UI/交互调优不升版本号、不打 Tag，通过 `workflow_dispatch` 出包实机打磨满意后再统一发版。
  - 正式发版后若仅修改了某一端（例如仅调整 Windows 按钮位置/UI 或修单端 Bug），也保持双端统一版本号，末位补丁号 `+1`（如 `v0.4.0` → `v0.4.1`），同步更新 `VERSION` 与 `GerbeePDFInfo.swift` 并打单 Tag 发布同一个双平台 Release（保证双端 `/releases/latest` 更新检查不串台）；同时在 `CHANGELOG.md` 开头明确标注平台标签（如 `[仅 Windows]` / `[仅 macOS]` / `[双端]`），无变更的一端注明“用户可跳过本版”，零散 UI 微调优先攒成一次 `.Z` 补丁发布。
- **压缩引擎并发与性能红线（双端）**：Windows 端 PDFiumCore 原生库**不支持进程内多线程并发 `FPDF_LoadPage` / 渲染**（实测会 `AccessViolationException` 或返回空页，开 `InitLibraryWithConfig` 也不能解决）；所有 PDFium 调用必须经 `PdfRenderService` 的 `PdfiumSync` 锁串行化，CPU 并行只放在 WIC JPEG 编码或 PDF 组装侧，且禁止在每页渲染循环里重复 `FPDF_LoadMemDocument`（会导致 O(N²) 字节拷贝）。macOS 端并行渲染必须由每个 worker 独立 `PDFDocument(url:)` 实例执行，禁止跨线程共享同一个 `PDFDocument` 调 `page.draw`；精确体积求解必须复用 `RasterCompressionSession` / `PdfRasterCompressionSession` 的位图缓存与去重 JPEG 字节预估（注意 `CGPDFContext` 会合并字节相同的 JPEG 页），严禁回退为「每轮二分都整本重新光栅化并落盘」。
- **跨平台编码、换行符与常驻 CI 护栏**：源码统一 UTF-8，`.gitattributes` 与 `.editorconfig` 锁定 `.sh` / `.swift` / `.yml` / `.md` / `VERSION` 为纯 LF、`.bat` / `.cmd` / `.iss` / `.sln` 为 CRLF、图片/图标/PDF 为 `binary`；`scripts/check-version-sync.sh` 与 `.github/workflows/ci-check.yml`（push / PR 常驻）自动拦截版本漂移、许可红线与 CRLF 污染。`CLAUDE.md`、`.github/copilot-instructions.md`、`.cursor/rules/gerbeepdf-isolation.mdc` 仅作极简跳转入口，唯一权威规则源始终是本文件 `AGENTS.md`。

- **AI 助手本地模型运行时**：本地 GGUF 大模型由 llama.cpp b13068 驱动，依赖通过 `bash scripts/bootstrap-llm.sh` 拉取到 `Vendor/llm-lib/`（gitignore，不入库），Helper 由 `bash scripts/build-llm-helper.sh` 编成 arm64+x86_64 fat 二进制 `build/helpers/LLMHelper`（x86_64 归档无 Metal dylib，arm64 才有 libggml-metal；打包脚本只对 Metal 放宽为 arm64，其余库必须 Universal）。模型权重不入库、不随包分发，由用户在 AI 助手内下载或导入到 `~/Library/Application Support/GerbeePDF/LLMModels`。AI 助手只有「本地模型 / 在线 API」两种用户可见引擎（已移除 Apple FoundationModels 与「快速抽取」入口；抽取式仅作内部兜底），在线 API 配置存 UserDefaults、Key 仅存系统钥匙串、首次使用需上传确认；主流服务商预设定义在 `engines/convert/.../AIProviderStore.swift` 的 `AIProviderPresets`。本地模型集成测试用 `GERBEE_LLM_TEST_MODEL=/path/to.gguf swift test --filter AILocalIntegrationTests`（未设环境变量时自动跳过）。
- **Windows 本地大模型运行时**：Windows 端由 `apps/windows-app/src/LLMHelper/LLMHelper.csproj`（`LLMHelper.exe`）托管 llama.cpp 官方 `llama-b13068-bin-win-cpu-x64` 的 `llama-server.exe`（MIT），打包时 `packaging/windows/build.ps1` 用 `dotnet publish -r win-x64 --self-contained true` 发布 LLMHelper（并下载/解压 llama.cpp 到 `Vendor/llm-win/win-cpu-x64`），按白名单复制 `LLMHelper.exe/.dll/.runtimeconfig.json/.deps.json` 与全套 llama DLL 到发布目录（避免覆盖主程序依赖）；模型权重不入库、由用户在应用内下载/导入到 `%LOCALAPPDATA%\GerbeePDF\LLMModels`。Windows AI 核心在 `apps/windows-app/src/GerbeePDF.Core/AI/`（AiProviderModels / AiPathsAndRegistry / AiLocalRuntime / AiEngineRouter / AiDocumentSummarizer / AiDocumentText），UI 在 `apps/windows-app/src/GerbeePDF.Desktop/Dialogs/AiAssistantDialog.cs`。Windows 端通过 `ssh gerbee@192.168.71.128` 在 VMware 虚拟机中构建测试（dotnet 在 `C:\Program Files\dotnet\x64\dotnet.exe`，源码 `C:\Work\GerbeePDF`）。
- **macOS 自动更新与 AppKit sheet 退出坑**：在任意窗口仍挂载 sheet（`window.attachedSheet != nil` 或 `!window.sheets.isEmpty`，如 SwiftUI `.sheet` 的 `UpdatePromptSheet` / `AboutView` / `SettingsView`）时，调用 `NSApp.terminate(nil)` 会静默返回、永不触发 `applicationShouldTerminate`，导致应用卡死；必须在 `terminate` 前先关闭弹窗绑定状态并递归 `endSheet` 清空全部 `attachedSheet`。此外，后台更新脚本必须在确认旧 `PID` 已完全退出（`EXITED=1`）后才可执行 `mv` / `ditto` 替换 `.app` 并重启，否则超时或取消退出时会覆盖运行中的旧应用。
- **Windows 打印预览渲染护栏**：`PrintPreviewDialog` 中禁止把 `DropShadowEffect` 直接挂在包裹 `SheetPreviewSurface` 的父 `Border` 上（应放独立兄弟阴影层），避免 WPF `ShaderEffect` 离屏缓存导致异步 `InvalidateVisual()` 在部分显卡/缩放环境下出现空白预览；`PreviewPageCache._inFlight` 必须维护等待回调列表（`Dictionary<int, List<Action>>`），防止 `RebuildPreview` 或 `ListBox` 虚拟化重建元素后丢失渲染完成通知。
- **AI 助手在线 API 铁律（双端）**：AI 助手的问答与总结流程**严禁静默降级到本地抽取式兜底**——任何配置缺失、未确认上传、网络或服务端报错必须明确呈现给用户并引导处理，绝不能吐出答非所问的抽取式句子。在线 API 模式默认直接通过 OpenAI 兼容 `type: "file"` 内联附件上传 PDF 原件给服务商阅读（免本地 OCR、打开即用），仅在该服务商返回 400/415/422 明确不支持 PDF 文件（或 PDF 已加密 / 超过 20MB）时才自动改为发送完整提取文本（80,000 字窗口）或扫描页图片给**同一在线 API**。本机未装本地模型而用户保存可用在线 API 或测试连接通过时，双端必须自动将默认引擎切为在线 API 并即时同步到 AI 助手界面。
- **Windows UI 与动效设计规范（仅限 Windows）**：后续所有 Windows 端页面与交互沿用 `Ui/MotionAndIcons.cs` 的浅色冷灰蓝现代风格（画布 `#F6F8FC`、主蓝 `#2563EB`、AI 浅紫 `#F5F3FF`/`#6D28D9`、更多浅蓝 `#EFF6FF`/`#1D4ED8`、边框 `#E5EAF2`、统一线框矢量图标、独立兄弟阴影层避免模糊文字）；统一使用快进稳出缓动 `cubic-bezier(0.2, 0.8, 0.2, 1)`（禁止弹跳特效），节奏为微交互 100–140ms、状态切换 150ms、分段/胶囊滑块 180–220ms、覆盖层入场 180ms / 退场 120ms，并自动检测 `SystemParameters.ClientAreaAnimation` 与高对比度以支持「减少动态效果」降级；工具栏保持单行自适应（窄屏折入 `»`，右侧仅留统一「关于」入口含通用设置/右键菜单/快捷键/更新，不恢复「全屏」按钮）；文档禁用按钮开启 `ShowOnDisabled` + 400ms 延迟气泡说明原因；二级「全部 PDF 工具」采用窗内动画覆盖层 `MoreToolsOverlayControl`（支持 `Ctrl+K` 呼出、自动聚焦搜索、分类滑块、方向键导航与空态清空筛选）；编辑反馈使用底部非遮挡 Toast（3 秒自动淡出、内置「撤销」），后台任务使用状态栏 3px 细线进度条与彩色状态点（就绪/处理中/已保存/异常），不再使用阻塞整窗的暗色模态遮罩。
- **白名单镜像站与双端更新回退**：双端更新器统一优先访问 GitHub Releases（10 秒超时），超时或失败自动切换至官方国内镜像站 `http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/latest.json` 及镜像安装包，且凡走镜像源下载的安装包强制要求 `SHA256SUMS.txt` 校验通过（macOS 同步在 `packaging/macos/Info.plist` 仅对 `www.gerbee.top` 放行 ATS HTTP 例外，并继续校验 Bundle ID 与 `codesign`）。CI 发版实时同步地址与令牌均存放在 GitHub Secrets（`MIRROR_SYNC_URL` / `MIRROR_SYNC_TOKEN`），严禁写入仓库明文。
- **富媒体独立通道与增量写入红线（双端）**：富媒体（视频/声音/3D/按钮）统一走与阅读/组织/文字编辑互斥的 `isRichMediaMode` 独立模式（macOS `RichMediaWorkspaceView` + `RichMediaReaderOverlayView`；Windows `RichMediaWorkspaceControl` + `FloatingMediaPlayerWindow` + 阅读页富媒体叠层），草稿通过 `PDFRichMediaService` / `PdfRichMediaService` 做 **PDF 增量更新（Incremental Update）** 写入，严禁用 `PDFDocument.write` 或 `AddPage` 重拼页来回写含富媒体的文档（会丢自定义字典或重建大纲）。关键实现约束：① 增量写入若原文件最新 xref 为 **xref stream / ObjStm**，增量段也必须写 **xref stream** 并包含自身条目（混用 classic xref + Prev 指向 xref stream 会被 macOS CGPDF/PDFKit 拒绝打开）；ObjStm 切片按 `nums[(idx+1)*2+1]` 计算下一个对象偏移；② 富媒体外观流 `/AP` 内的中文按钮文字必须用 CoreText / GlyphTypeface 转矢量路径，不能依赖未内嵌的 `/Font` 资源（PDFKit 对非间接 Font 内联引用不画字），且视频 `/AP` 不再烘焙静态蓝色播放圆钮，播放按钮只由阅读叠加层在悬停时绘制；③ 编辑态画布绘制纯页面内容（macOS `CGContext.drawPDFPage`、Windows `PdfRenderService.RenderPageToBgra(..., renderAnnotations: false)`）以避免拖动富媒体时出现残影；④ Windows 富媒体画布覆盖层必须用 `Canvas`（不能用 `Grid`，否则 `Canvas.SetLeft/Top` 全部失效导致所有对象居中重叠），覆盖层识别用固定 `Tag` 而非 `Children` 下标（底图异步插入会挤乱下标）；WPF 异步 `await Task.Run` 后更新 UI 显式经 `Dispatcher.InvokeAsync` 调度回 UI 线程；⑤ Windows 阅读页禁止将 `DropShadowEffect` 直接挂在包裹 `MediaElement` 的父 `Border` 上（应放独立兄弟阴影层），页内播放器尺寸不得缩小于原视频框 `rectW/rectH`，`WPF-UI` `Slider` 必须包一层 `Background="Transparent"` 命中容器并手动算点跳时，`MediaElement` 退出全屏恢复播放时须在 `Closing` 捕获进度并先 `Play()` 再设 `Position` + 一次性纠偏校验；⑥ Windows 测试/构建走 SSH VMware 虚拟机，不直接覆盖远端 `C:\Work\GerbeePDF`，统一在隔离目录构建测试，推送 tar 包时必须清理 AppleDouble `._*` 文件（否则 C# 编译报 CS2015）。

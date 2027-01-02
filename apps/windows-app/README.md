# GerbeePDF for Windows (x64)

> 本目录承载 GerbeePDF 的 **Windows x64 桌面客户端与命令行伴侣**，与仓库内现有 macOS 客户端（`Package.swift`、`engines/`、`apps/macos-app/`、`apps/cli/`、`packaging/macos/`、`tests/`）**严格物理隔离**、共仓维护；共用全局版本序列，按平台独立发包，允许 Windows 跳过中间版本（启用前须完成下文所述的更新通道与 CI 适配）。
>
> 动手开发前请先完整阅读根目录 [`AGENTS.md`](../../AGENTS.md) 与 [`FEATURES_GUIDE.md`](../../FEATURES_GUIDE.md)。

---

## 一、目录分层与隔离边界

| 路径 | 职责 | 说明 |
|---|---|---|
| `apps/windows-app/GerbeePDF.Windows.sln` | Windows 独立解决方案 | 与根目录 SwiftPM 完全隔离 |
| `apps/windows-app/Directory.Build.props` | 统一工程属性与版本注入 | 直接读取仓库根目录 `VERSION`，禁止硬编码版本号 |
| `apps/windows-app/Directory.Packages.props` | NuGet 中央包版本锁定 | 锁定允许类开源版本（含 `PDFsharp-WPF 6.2.4` MIT 红线） |
| `apps/windows-app/src/GerbeePDF.Core/` | 核心业务引擎层 | PDF 读写、合并/拆分、压缩、导出、搜索、加密、版面、修复、对比、工作流、更新资产筛选 |
| `apps/windows-app/src/GerbeePDF.Ocr/` | 离线 OCR 模块 | 对接 `Windows.Media.Ocr` 系统原生离线识别；无语言包时优雅降级不崩启动 |
| `apps/windows-app/src/GerbeePDF.Desktop/` | WPF 主程序 (`GerbeePDF.exe`) | `.NET 8 + WPF + WPF-UI` Fluent 界面、PDFium 虚拟滚动阅读与工具面板 |
| `apps/windows-app/src/GerbeePDF.Cli/` | 命令行伴侣 (`gerbeepdf-cli.exe`) | 受 Windows NTFS 大小写不敏感限制，固定命名 `gerbeepdf-cli.exe` 避免与 `GerbeePDF.exe` 冲突 |
| `apps/windows-app/src/LLMHelper/` | 本地大模型推理组件 (`LLMHelper.exe`) | 托管 llama.cpp `llama-server.exe`，stdin/stdout JSON 协议按需加载 GGUF，空闲退出释放内存 |
| `apps/windows-app/tests/GerbeePDF.Core.Tests/` | xUnit 单元与端到端冒烟测试 | 覆盖版本同步、更新白名单、PDFsharp/PdfPig/PDFium 链路及 OCR 容错 |
| `packaging/windows/` | Windows 打包资产 | `build.ps1`、`GerbeePDF.iss`（Inno Setup 6）、`AppIcon.ico`、签名钩子说明 |
| `assets/` | 双端共享静态资源 | 打赏收款码 `assets/donate-qr-placeholder/`（运行时读取，不硬编码） |

---

## 二、已确认技术栈与许可证红线

主仓库采用根目录 [`LICENSE`](../../LICENSE)（**MITNC-1.1**，Source-Available），第三方合规登记见 [`THIRD_PARTY_NOTICES.md`](../../THIRD_PARTY_NOTICES.md)。

| 能力域 | 选型 | 锁定版本 | 许可证 | 说明与红线 |
|---|---|---|---|---|
| 桌面 UI 框架 | **.NET 8 + WPF** (`net8.0-windows10.0.19041.0`) + `WPF-UI` + `CommunityToolkit.Mvvm` | `WPF-UI 4.3.0` / `Mvvm 8.4.2` | MIT | 兼顾 Win10/Win11、原生打印、自包含便携版体积与 WinRT OCR 直接调用 |
| PDF 渲染 / 搜索 / 拍平 | **`PDFiumCore`**（底层 `bblanchon/pdfium-binaries` win-x64 `pdfium.dll`） | `157.0.8100` | Apache-2.0 / BSD-3-Clause | 仅打包 `win-x64` 运行时；严禁替换为 MuPDF/Poppler |
| PDF 结构读写 / 合并 / 加密 / 拼版 | **`PDFsharp-WPF`** | **严格锁定 `6.2.4`** | **MIT（仅限 ≤ 6.2.4）** | **红线警告：6.5.0+ 已切换为 AGPL-3.0 / 商业双许可，严禁升级！** |
| 文本定位 / 内嵌提图 / 体积分析 | **`PdfPig`** (`UglyToad.PdfPig`) | `0.1.12` | Apache-2.0 | 纯托管 C#，无原生依赖 |
| 离线 OCR | **`Windows.Media.Ocr`** | Windows OS 内置 | 系统组件 | 零再分发负担；缺失语言包时提示用户到「Windows 设置 → 语言」安装 |
| 本地大模型推理 | **llama.cpp b13068**（Windows CPU x64） | 官方预编译运行时 | MIT | `LLMHelper.exe` 托管 `llama-server.exe`；模型权重不随包分发，由用户在应用内下载/导入 |
| 图像编解码与压缩重编码 | **Windows WIC** (`System.Windows.Media.Imaging`) | Windows OS 内置 | 系统组件 | **禁止引入 `SixLabors.ImageSharp`**（商业分割许可）；复杂滤镜必要时可选 MIT 的 `SkiaSharp` |
| 安装包打包 | **Inno Setup 6** (`ISCC.exe`) | 6.x | Inno Setup License | 产出 `GerbeePDF-Windows-x64-Setup.exe`，支持免 UAC 按用户安装与 HKCU 右键菜单 |
| 可选外部工具（不进主仓） | LibreOffice (`soffice.exe`) / Tesseract | 运行时检测本机路径 | MPL-2.0 / Apache-2.0 | 与 macOS 一致，未安装仅给引导；**严禁将 Poppler / Ghostscript / MuPDF / iText 打进主仓** |

> 所有许可红线（`PDFsharp < 6.5.0`、禁用包列表）、版本一致性与 `.sh`/`VERSION` CRLF 约束均由 [`scripts/check-version-sync.sh`](../../scripts/check-version-sync.sh) 与常驻 CI [`ci-check.yml`](../../.github/workflows/ci-check.yml) 自动强制拦截。

---

## 三、分阶段实施路线图（对照 `FEATURES_GUIDE.md`）

| 阶段 | 状态 | 对照 `FEATURES_GUIDE.md` 目标范围 | 里程碑验收 |
|---|---|---|---|
| **Phase 0：隔离骨架与双平台 CI** | ✅ 已完成 | 工程骨架、统一 `VERSION` 与许可/CRLF 门禁、双平台发布流水线、基础引擎与更新白名单单测 | macOS `swift test` & `build.sh` 全绿；Windows 跑通 `dotnet test` 并产出 Setup EXE + Portable ZIP |
| **Phase 1：Windows MVP（对标 macOS P0）** | ✅ 已完成（v0.3.5） | **一、查看与阅读**（PDFium 渲染、缩放、尺寸浮层、F11 全屏、加密解锁、缩略图拖拽、阅读/组织切换、全文搜索高亮）；**二、页面组织**（合并 PDF/图、拆分自选目录、删页、旋转、多选、提取/重排）；**三、导出图片与压缩**（含目标体积与不膨胀保护）；**九、基础与 N 合 1 打印**；**十、HKCU 四项资源管理器右键菜单**；**十一、会话暂存、25 步撤销重做、保存/另存为、检查更新下载器、设置、关于、打赏、更新日志** | Windows 11 实机 20/20 单元测试 + 桌面 UI 截屏验证通过 |
| **Phase 2：办公增强（对标 macOS P1 + P2）** | ✅ 已完成（v0.3.5） | **五、批注/填表/本地签章/书签/水印/页眉页脚/拍平**；**六、加密解密/真涂黑脱敏/元数据/属性/Windows.Media.Ocr 离线 OCR 与可搜索 PDF**；**七、导出 Word（RTF + 可选 LibreOffice）与元素体积分析**；**十二、`gerbeepdf-cli.exe` 全部 29 条命令齐平** | Windows 11 实机 29 条 CLI 全命令 + 扫描件 OCR 检索闭环通过 |
| **Phase 3：全功能对齐（对标 macOS P3）** | ✅ 已完成（v0.3.5） | **三、提取内嵌图片**；**四、裁剪/改页面尺寸/N 合 1/小册子/海报分块/一页拆两半**；**七、导入转 PDF（MD/HTML/DOCX/DOC/ODT/RTF/TXT）/对比两个 PDF/修复/颜色与色域**；**八、批量工作流** | 与 macOS `v0.3.5` 及 `FEATURES_GUIDE.md` 全 12 类能力 100% 对齐 |

---

## 四、全局版本序列与按平台发布策略

完整约定以根目录 [`AGENTS.md`](../../AGENTS.md) 的「全局发布版本号与平台实际版本分离」「双端独立开发与按需发包」「独立发布的更新通道与 CI 前置门槛」为准。

- **开发范围**：新功能默认只做 macOS；Windows 默认维护现有功能、修 Bug / 打补丁，仅在用户明确要求时移植新功能。Windows 不必等功能齐平才发布，也不因 macOS 发版而重打无改动安装包。
- **版本号来源不变，语义改为全局序列**：根目录 `VERSION`（`X.Y.Z`）仍由 `Directory.Build.props` 与 `packaging/windows/build.ps1` 编译期读取，与 `GerbeePDFInfo.swift` 及本次 Git Tag（`vX.Y.Z`）保持一致；未发包平台的已安装版本不随源码元数据变化。Windows 下次有实际更新时可直接跳到当前全局版本系列，例如从 `1.5.6` 升到仅 Windows 的 `2.0.1`，期间 macOS 已发布 `2.0.0` 则保持不动；同号不表示功能齐平。
- **只发布本次目标平台产物（适配后的要求）**：macOS 对应 `GerbeePDF-macOS-Universal.dmg`，Windows 对应 `GerbeePDF-Windows-x64-Setup.exe`，可单端或双端发布；标准名 `SHA256SUMS.txt` 覆盖本次实际安装包。不得复用旧安装包冒充新版，不改写旧 Tag、不事后向旧单端 Release 补包，也不再打包 `Portable.zip`。
- **当前实现限制与启用门槛**：[`build-release.yml`](../../.github/workflows/build-release.yml) 目前仍无条件双端构建并要求两端产物；双端更新器读取共用 `/releases/latest` 或镜像 `latest.json`。在完成 CI 显式选择平台、双端按本平台资产查找最新稳定 Release、镜像独立维护各平台最新版本及旧客户端兼容迁移前，**不能直接按新策略执行首个单端正式发布**。仅对白名单 latest 结果检查缺包后停止查询仍不够，必须能继续找到较早但比本机新的本平台版本。
- **现有更新资产白名单隔离**（`UpdateAssetSelector.cs`；不等于已实现按平台查找 Release）：
  - 安装版仅匹配 `Windows` + `x64` + `Setup*.exe`；
  - 早期便携版（检测到程序目录存在 `.portable`）仅匹配 `Windows` + `x64` + `Portable*.zip`，缺包时保留打开 Releases 页面改下安装版的兼容路径；
  - 绝不回退下载 `.dmg` 或把 `SHA256SUMS.txt` 当安装包；镜像安装包继续强制校验标准 `SHA256SUMS.txt`，本地构建的 `SHA256SUMS-windows.txt` 不能直接替代正式发布清单。
- **发版验收**：覆盖单端发版不误报另一端、Windows 多版本跳号、全局最新无 Windows 包仍可找到较早可用更新、GitHub / 镜像一致性；实际操作客户端检查更新并验证包和校验文件来自选中的同一 Release。

---

## 五、本地开发与多端验证方式

### 1. Windows 10/11 本地构建与测试

```powershell
# 运行单元测试与核心引擎冒烟（PDFsharp + PdfPig + PDFium + OCR 可用性）
dotnet test apps/windows-app/GerbeePDF.Windows.sln -c Release

# 一键测试 + 自包含发布 + 生成 Setup.exe
pwsh -NoProfile -ExecutionPolicy Bypass -File packaging/windows/build.ps1
```

### 2. macOS / 跨平台门禁与 CI 验证

- 任何平台提交前必跑版本、许可与 CRLF 门禁：

```bash
bash scripts/check-version-sync.sh
```

- 普通 `push` 到 `main` 与 PR 会自动触发 [`ci-check.yml`](../../.github/workflows/ci-check.yml)，按变更路径分别运行 macOS `swift test` 与 Windows `dotnet test`。
- 需要完整实测双端安装包出包（不发正式 Release）时，可在 GitHub Actions 手动触发 [`build-release.yml`](../../.github/workflows/build-release.yml) 的 `workflow_dispatch`，下载 `GerbeePDF-Release-Bundle` 在 Windows 实机进行安装与便携版冒烟验证。

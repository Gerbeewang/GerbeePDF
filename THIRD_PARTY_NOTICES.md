# GerbeePDF / Third-Party Notices

GerbeePDF 采用分层授权：根目录 `LICENSE` 为 MITNC-1.1（Source-Available，非 OSI 开源）。
GPL/AGPL 传染风险或体积过大的转换/OCR 引擎一律不进入主仓库，只通过独立可选扩展包提供。

## 主仓库（MITNC-1.1 / 原创代码）

| 组件 | 说明 | 授权 |
|---|---|---|
| `apps/macos-app` | macOS 主 App（SwiftUI + PDFKit + Vision） | MITNC-1.1（见根 `LICENSE`） |
| `apps/cli` | macOS 命令行伴侣工具 `gerbeepdf` | MITNC-1.1 |
| `apps/windows-app` | Windows x64 客户端（.NET 8 WPF + CLI `gerbeepdf-cli.exe` + 核心服务与测试） | MITNC-1.1 |
| `engines/pdf-core` | macOS 页面组织、栅格化、合并/拆分、导出图片 | MITNC-1.1 |
| `engines/compress` | macOS 压缩调大小（PDFKit 写选项 + JPEG 重编码 + 栅格降采样） | MITNC-1.1 |
| `engines/convert` | macOS 批注、水印、页眉页脚、书签、加密/解密、元数据、涂黑、表单签章、体积分析 | MITNC-1.1 |
| `engines/ocr` | macOS 离线 OCR（Apple Vision `VNRecognizeTextRequest`，系统框架） | MITNC-1.1 |
| `engines/extras` | macOS 扩展工具箱（提取图片/裁剪/拼版/修复/拍平/色彩/对比/导入/工作流） | MITNC-1.1 |

## 系统框架（随操作系统分发，无需再分发）

### macOS（Apple SDK）
- PDFKit、Quartz / CoreGraphics、Vision、AppKit、SwiftUI、Foundation、UniformTypeIdentifiers、FinderSync、UserNotifications
- 这些框架由 macOS 系统提供，GerbeePDF 仅动态链接调用，不随仓库分发其源码或二进制。

### Windows（Windows 10/11 SDK & .NET Runtime）
- WPF (`PresentationFramework` / `PresentationCore`)、Windows Imaging Component (WIC)、`Windows.Media.Ocr`（系统原生离线 OCR，随 Windows 10 2004+ / Windows 11 提供，不随仓库分发其源码或系统语言包）

## Windows 端第三方允许类依赖（NuGet / 编译时引入，无修改）

| 名称 | 版本 | 来源 URL | 授权 | 是否修改 | 说明 |
|---|---|---|---|---|---|
| `PDFiumCore`（含 `bblanchon/pdfium-binaries` win-x64 `pdfium.dll`） | `157.0.8100` | https://www.nuget.org/packages/PDFiumCore/ | Apache-2.0（底层 PDFium 为 BSD-3-Clause；`pdfium-binaries` 脚本为 MIT；内置 FreeType/ICU/OpenJPEG/LCMS2 等均为允许类开源协议） | 否 | Windows PDF 渲染、文本搜索、表单/批注拍平 |
| `PDFsharp-WPF` | `6.2.4`（严格锁版） | https://www.nuget.org/packages/PDFsharp-WPF/6.2.4 | **MIT**（注意：6.5.0+ 已变更为 AGPL-3.0 / 商业双许可，已通过 CI 门禁严禁升级） | 否 | Windows PDF 结构读写、合并/拆分/加密/拼版/书签 |
| `PdfPig` (`UglyToad.PdfPig`) | `0.1.12` | https://www.nuget.org/packages/PdfPig/ | Apache-2.0 | 否 | 文本定位、内嵌图片提取、对象体积分析 |
| `WPF-UI` | `4.3.0` | https://www.nuget.org/packages/WPF-UI/ | MIT | 否 | Windows Fluent UI 主题与控件 |
| `CommunityToolkit.Mvvm` | `8.4.2` | https://www.nuget.org/packages/CommunityToolkit.Mvvm/ | MIT | 否 | MVVM 架构基础组件 |
| `Microsoft.NET.Test.Sdk` / `xunit` / `xunit.runner.visualstudio` | `17.13.0` / `2.9.3` / `2.8.2` | https://www.nuget.org/ | MIT / Apache-2.0 | 否 | 仅用于测试工程，不随安装包分发 |
| Inno Setup 6（打包工具） | 6.x | https://jrsoftware.org/isinfo.php | Inno Setup License | 否 | 仅用于生成 Windows 安装包 `Setup.exe`，允许免费分发 |


### Windows / macOS 本地大模型运行时（AI 助手）
| 名称 | 版本 | 来源 URL | 授权 | 是否修改 | 说明 |
|---|---|---|---|---|---|
| llama.cpp（`LLMHelper` 进程封装） | b13068 | https://github.com/ggml-org/llama.cpp/releases/tag/b13068 | MIT | 否 | 本地 GGUF 大模型推理（macOS 使用 Metal/CPU 动态库；Windows 使用 llama.cpp 官方 CPU x64 预编译运行时 + `LLMHelper.exe`）。模型权重不随仓库或安装包分发，由用户在应用内下载或导入；模型按各自 Hugging Face 卡片许可（本项目目录中的 Qwen3.5 系列为 Apache-2.0）。 |

## 可选扩展包 / 外部工具（不随主仓库分发）

| 名称 | 用途 | 典型授权 | 集成方式 |
|---|---|---|---|
| LibreOffice (headless) | PDF → Word 保版面 / 可编辑导出 | MPL-2.0 | 可选外部扩展包，检测系统安装，未安装时只给引导 |
| Tesseract | 备用 OCR 引擎（Vision 不可用时） | Apache-2.0 | 可选扩展包，通过配置路径调用 |
| Poppler / pdfimages / qpdf | 高级解析、体积分析、修复 | GPL / AGPL | **禁止进入主仓库**；只作为独立可选扩展包/外部二进制，由用户自行安装 |
| Ghostscript | 高压缩、PDF/A 转换 | AGPL | **禁止进入主仓库**；只作为独立可选扩展包/外部二进制 |

> 如果未来引入任何第三方源码/二进制，必须在本文件追加条目（名称、版本、来源 URL、授权、是否修改），
> 并确认其授权与主仓库 MITNC-1.1 兼容；GPL/AGPL 依赖只允许存在于独立可选扩展包中。

## 图标与打赏素材

- `assets/donate-qr-placeholder/` 存放项目维护者提供的微信支付 / 支付宝收款码，仅用于自愿打赏。
- 收款码不在源码中硬编码，由资源文件在运行时读取。

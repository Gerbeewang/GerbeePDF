# GerbeePDF / Third-Party Notices

GerbeePDF 采用分层授权：根目录 `LICENSE` 为 MITNC-1.1（Source-Available，非 OSI 开源）。
GPL/AGPL 传染风险或体积过大的转换/OCR 引擎一律不进入主仓库，只通过独立可选扩展包提供。

## 主仓库（MITNC-1.1 / 原创代码）

| 组件 | 说明 | 授权 |
|---|---|---|
| `apps/macos-app` | macOS 主 App（SwiftUI + PDFKit + Vision） | MITNC-1.1（见根 `LICENSE`） |
| `apps/cli` | 命令行伴侣工具 `gerbeepdf` | MITNC-1.1 |
| `engines/pdf-core` | 页面组织、栅格化、合并/拆分、导出图片 | MITNC-1.1 |
| `engines/compress` | 压缩调大小（PDFKit 写选项 + JPEG 重编码 + 栅格降采样） | MITNC-1.1 |
| `engines/convert` | 批注、水印、页眉页脚、书签、加密/解密、元数据、涂黑、表单签章、体积分析 | MITNC-1.1 |
| `engines/ocr` | 离线 OCR（Apple Vision `VNRecognizeTextRequest`，系统框架） | MITNC-1.1 |

## 系统框架（Apple SDK，随 macOS 分发，无需再分发）

- PDFKit、Quartz / CoreGraphics、Vision、AppKit、SwiftUI、Foundation、UniformTypeIdentifiers、FinderSync、UserNotifications
- 这些框架由 macOS 系统提供，GerbeePDF 仅动态链接调用，不随仓库分发其源码或二进制。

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

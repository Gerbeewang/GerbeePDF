# CLAUDE.md — GerbeePDF 规则入口

> 本文件仅作跨工具引导入口，**唯一权威规则源为根目录 `AGENTS.md`**。

## 动手前必读

1. 完整阅读根目录 **`AGENTS.md`**（含「通用工作规则」「Git 与版本号」「项目特殊规则」）。
2. 新增或修改功能前，先阅读 **`FEATURES_GUIDE.md`** 查重并沿用现有入口；涉及 Windows 客户端请同时阅读 **`apps/windows-app/README.md`**。

## 不可违背的硬隔离红线（摘要）

- **双平台目录硬隔离**：macOS（`Package.swift`、`engines/`、`apps/macos-app/`、`apps/cli/`、`packaging/macos/`、`tests/`）与 Windows（`apps/windows-app/`、`packaging/windows/`）严格物理隔离、互不串扰；双端共享静态资源统一放 `assets/`。
- **版本与换行符门禁**：根目录 `VERSION`、`engines/pdf-core/Sources/PDFCoreKit/GerbeePDFInfo.swift` 与 Git Tag 必须一致；`.sh`、`.swift`、`.yml`、`.md`、`VERSION` 严禁混入 CRLF。提交前必跑 `bash scripts/check-version-sync.sh`。
- **许可证红线**：主仓授权 MITNC-1.1；Windows 侧 `PDFsharp-WPF` 严禁升至 `>= 6.5.0`（须锁定 `6.2.4` MIT），严禁引入 Poppler / Ghostscript / MuPDF / iText / `SixLabors.ImageSharp` 等 GPL/AGPL 或商业受限包。

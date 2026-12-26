# GitHub Copilot Instructions — GerbeePDF

> 本文件仅作 Copilot 引导入口，**唯一权威规则源为根目录 `AGENTS.md`**，请勿在此处之外另立规则。

## 修改代码前必须先读

1. 根目录 **`AGENTS.md`**（工作规则、版本号规范与全部项目特殊规则）。
2. 根目录 **`FEATURES_GUIDE.md`**（唯一功能索引，开发新功能前必先查重）。
3. 涉及 Windows 客户端改动时，先读 **`apps/windows-app/README.md`**。

## 核心硬红线

- **双平台目录硬隔离**：macOS 目录（`Package.swift`、`engines/`、`apps/macos-app/`、`apps/cli/`、`packaging/macos/`、`tests/`）与 Windows 目录（`apps/windows-app/`、`packaging/windows/`）严格隔离；改一端不得破坏另一端的测试与打包。
- **编码与版本门禁**：源码统一 UTF-8；`.sh` / `.swift` / `.yml` / `.md` / `VERSION` 强制 LF；每次改动必须通过 `bash scripts/check-version-sync.sh`。
- **合规红线**：主仓 MITNC-1.1；Windows 依赖 `PDFsharp-WPF` 严格锁定 `6.2.4`（严禁升至 `>= 6.5.0` AGPL-3.0），禁止引入 Poppler、Ghostscript、MuPDF、iText、`SixLabors.ImageSharp`。

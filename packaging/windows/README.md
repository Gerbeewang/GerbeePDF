# GerbeePDF Windows 打包说明

## 依赖环境（Windows 10/11 x64）

- [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0)（8.0.x）
- [Inno Setup 6](https://jrsoftware.org/isinfo.php)（GitHub Actions `windows-latest` 已预装）

## 一键构建与出包

在仓库根目录以 PowerShell 执行：

```powershell
pwsh -File packaging/windows/build.ps1
```

产出位于 `dist/`：

- `dist/GerbeePDF-Windows-x64-Setup.exe`：Inno Setup 6 安装包（默认免管理员权限按用户安装，可选管理员安装，支持 PDF 右键菜单与干净卸载）
- `dist/GerbeePDF-Windows-x64-Portable.zip`：绿色便携版（内置 `.portable` 标记，应用内检查更新将严格匹配便携版）
- `dist/SHA256SUMS-windows.txt`：本地校验清单（正式 GitHub Release 由 CI `release` Job 生成覆盖双端的统一 `SHA256SUMS.txt`）

## Authenticode 代码签名钩子（预留）

默认不签名，供本地与开源构建使用；正式分发时通过环境变量注入凭据（切勿写入仓库）：

- `WIN_SIGN_PFX_PATH`（本地 PFX 证书路径）或 `WIN_SIGN_CERT_BASE64`（CI Secret Base64 编码的 PFX）
- `WIN_SIGN_CERT_PASSWORD`（证书密码）
- `WIN_SIGN_TIMESTAMP_URL`（可选，默认 `http://timestamp.digicert.com`）

## 版本同步与合规门禁

- Windows 工程与打包脚本均直接读取仓库根目录 `VERSION`，不硬编码版本号。
- CI 在构建前会运行 `bash scripts/check-version-sync.sh` 校验 `VERSION`、macOS `GerbeePDFInfo.swift`、Git Tag 一致性，并拦截 `PDFsharp >= 6.5.0`（AGPL-3.0）及禁用 GPL/AGPL 依赖。

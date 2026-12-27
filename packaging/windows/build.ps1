#Requires -Version 5.1
<#
.SYNOPSIS
    GerbeePDF Windows x64 一键构建与打包脚本
.DESCRIPTION
    产出：
      dist/GerbeePDF-Windows-x64-Setup.exe      Inno Setup 安装包
      dist/GerbeePDF-Windows-x64-Portable.zip   绿色便携版（含 .portable 标记）
      dist/SHA256SUMS-windows.txt               Windows 产物校验值
#>
param(
    [switch]$SkipTests
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Assert-PE64Binary {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "缺少关键二进制文件: $Path"
    }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 64 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) {
        throw "不是有效的 Windows PE 文件: $Path"
    }
    $peOffset = [BitConverter]::ToInt32($bytes, 60)
    if ($peOffset -lt 0 -or ($peOffset + 6) -gt $bytes.Length) {
        throw "PE 头偏移非法: $Path"
    }
    $machine = [BitConverter]::ToUInt16($bytes, $peOffset + 4)
    if ($machine -ne 0x8664) {
        throw ("二进制架构不是 x64 (0x8664)，实际值 0x{0:X4}: {1}" -f $machine, $Path)
    }
    Write-Host ("    [OK] x64 PE: {0}" -f (Split-Path -Leaf $Path))
}

function Invoke-AuthenticodeSignIfConfigured {
    param([Parameter(Mandatory)][string]$FilePath)
    $pfxPath = $env:WIN_SIGN_PFX_PATH
    $pfxBase64 = $env:WIN_SIGN_CERT_BASE64
    $pfxPassword = $env:WIN_SIGN_CERT_PASSWORD
    $timestampUrl = if ($env:WIN_SIGN_TIMESTAMP_URL) { $env:WIN_SIGN_TIMESTAMP_URL } else { 'http://timestamp.digicert.com' }

    if ([string]::IsNullOrWhiteSpace($pfxPath) -and [string]::IsNullOrWhiteSpace($pfxBase64)) {
        return
    }

    $tempPfx = $null
    try {
        if ([string]::IsNullOrWhiteSpace($pfxPath)) {
            $tempPfx = Join-Path ([System.IO.Path]::GetTempPath()) ("gerbee-sign-" + [Guid]::NewGuid().ToString('N') + ".pfx")
            [System.IO.File]::WriteAllBytes($tempPfx, [Convert]::FromBase64String($pfxBase64))
            $pfxPath = $tempPfx
        }

        $signtool = Get-Command signtool.exe -ErrorAction SilentlyContinue
        if (-not $signtool) {
            $kits = Get-ChildItem -Path 'C:\Program Files (x86)\Windows Kits\10\bin' -Filter 'signtool.exe' -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -match '\\x64\\' } |
                Sort-Object FullName -Descending |
                Select-Object -First 1
            if ($kits) { $signtool = $kits.FullName }
        } else {
            $signtool = $signtool.Source
        }

        if (-not $signtool) {
            throw "已配置签名凭据，但未找到 signtool.exe"
        }

        Write-Host "==> Authenticode 签名: $(Split-Path -Leaf $FilePath)"
        & $signtool sign /fd SHA256 /f $pfxPath /p $pfxPassword /tr $timestampUrl /td SHA256 $FilePath
        if ($LASTEXITCODE -ne 0) {
            throw "signtool 签名失败（退出码 $LASTEXITCODE）: $FilePath"
        }
    }
    finally {
        if ($tempPfx -and (Test-Path -LiteralPath $tempPfx)) {
            Remove-Item -LiteralPath $tempPfx -Force -ErrorAction SilentlyContinue
        }
    }
}

$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root

$VersionFile = Join-Path $Root 'VERSION'
if (-not (Test-Path -LiteralPath $VersionFile)) {
    throw "缺少根目录 VERSION 文件: $VersionFile"
}
$Version = (Get-Content -LiteralPath $VersionFile -Raw).Trim()
if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw "VERSION 格式非法: '$Version'（期望 X.Y.Z）"
}

$SlnPath = Join-Path $Root 'apps\windows-app\GerbeePDF.Windows.sln'
$DesktopProj = Join-Path $Root 'apps\windows-app\src\GerbeePDF.Desktop\GerbeePDF.Desktop.csproj'
$CliProj = Join-Path $Root 'apps\windows-app\src\GerbeePDF.Cli\GerbeePDF.Cli.csproj'
$DistDir = Join-Path $Root 'dist'
$BuildRoot = Join-Path $Root 'build\windows'
$DesktopStage = Join-Path $BuildRoot 'stage-desktop'
$CliStage = Join-Path $BuildRoot 'stage-cli'
$MergedStage = Join-Path $BuildRoot 'stage-x64'
$PortableStage = Join-Path $BuildRoot 'portable-x64'
$PortableZip = Join-Path $DistDir 'GerbeePDF-Windows-x64-Portable.zip'
$SetupExe = Join-Path $DistDir 'GerbeePDF-Windows-x64-Setup.exe'
$ShaFile = Join-Path $DistDir 'SHA256SUMS-windows.txt'

Write-Host "==> GerbeePDF v$Version Windows x64 构建开始"

if (Test-Path -LiteralPath $BuildRoot) { Remove-Item -LiteralPath $BuildRoot -Recurse -Force }
New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
New-Item -ItemType Directory -Path $DesktopStage, $CliStage, $MergedStage, $PortableStage -Force | Out-Null
Remove-Item -LiteralPath $PortableZip, $SetupExe, $ShaFile -Force -ErrorAction SilentlyContinue

# 1. 还原与测试
Write-Host "==> dotnet restore"
dotnet restore $SlnPath
if ($LASTEXITCODE -ne 0) { throw "dotnet restore 失败" }

if (-not $SkipTests) {
    Write-Host "==> dotnet test (Release)"
    dotnet test $SlnPath -c Release --no-restore
    if ($LASTEXITCODE -ne 0) { throw "dotnet test 失败" }
}

# 2. 自包含发布（win-x64）
Write-Host "==> dotnet publish GerbeePDF.Cli (win-x64 self-contained)"
dotnet publish $CliProj -c Release -r win-x64 --self-contained true -o $CliStage
if ($LASTEXITCODE -ne 0) { throw "GerbeePDF.Cli 发布失败" }

Write-Host "==> dotnet publish GerbeePDF.Desktop (win-x64 self-contained)"
dotnet publish $DesktopProj -c Release -r win-x64 --self-contained true -o $DesktopStage
if ($LASTEXITCODE -ne 0) { throw "GerbeePDF.Desktop 发布失败" }

# 2.5 本地大模型运行时：LLMHelper + llama.cpp（Windows CPU x64）
Write-Host "==> 构建 LLMHelper（本地大模型推理组件）"
$HelperProj = Join-Path $Root 'apps\windows-app\src\LLMHelper\LLMHelper.csproj'
$HelperStage = Join-Path $BuildRoot 'stage-llmhelper'
New-Item -ItemType Directory -Path $HelperStage -Force | Out-Null
dotnet publish $HelperProj -c Release -r win-x64 --self-contained true -o $HelperStage
if ($LASTEXITCODE -ne 0) { throw "LLMHelper 构建失败" }

$LlmVendor = Join-Path $Root 'Vendor\llm-win\win-cpu-x64'
if (-not (Test-Path -LiteralPath (Join-Path $LlmVendor 'llama-server.exe'))) {
    Write-Host "==> 下载 llama.cpp Windows 运行库（b13068 cpu-x64）"
    $LlmZip = Join-Path $BuildRoot 'llama-win-cpu-x64.zip'
    $LlmUrl = 'https://github.com/ggml-org/llama.cpp/releases/download/b13068/llama-b13068-bin-win-cpu-x64.zip'
    New-Item -ItemType Directory -Path $LlmVendor -Force | Out-Null
    Invoke-WebRequest -Uri $LlmUrl -OutFile $LlmZip -UseBasicParsing
    & tar.exe -xf $LlmZip -C $LlmVendor
    if ($LASTEXITCODE -ne 0) { throw "llama.cpp 运行库解压失败" }
}

# 合并同一套 .NET 8 运行时，先放 CLI，再放 Desktop 保证主应用资源完整
Write-Host "==> 合并发布目录（共享 .NET 8 运行时与 pdfium.dll）"
Copy-Item -Path (Join-Path $CliStage '*') -Destination $MergedStage -Recurse -Force
Copy-Item -Path (Join-Path $DesktopStage '*') -Destination $MergedStage -Recurse -Force
# 复制 LLMHelper 与 llama.cpp 运行库到发布目录（主程序/CLI 均在同一目录）
$MergedHelpers = Join-Path $MergedStage 'Helpers'
New-Item -ItemType Directory -Path $MergedHelpers -Force | Out-Null
# 发布目录已包含 self-contained 的 LLMHelper.exe 及其 .NET 运行时与依赖 dll；按白名单复制避免覆盖主程序 e_sqlite3 等依赖
# 缺任何一个文件都必须中止：此前用 if (Test-Path) 静默跳过，缺 LLMHelper.dll 时安装包会带着
# 一个启动即报错的 AI 组件发出去，而后续门禁只检查 LLMHelper.exe 是否存在。
foreach ($f in @('LLMHelper.exe','LLMHelper.dll','LLMHelper.runtimeconfig.json','LLMHelper.deps.json')) {
    $src = Join-Path $HelperStage $f
    if (-not (Test-Path -LiteralPath $src)) {
        throw "LLMHelper 发布产物缺失: $src"
    }
    Copy-Item -LiteralPath $src -Destination $MergedStage -Force
    Copy-Item -LiteralPath $src -Destination $MergedHelpers -Force
}
Copy-Item -Path (Join-Path $LlmVendor '*') -Destination $MergedStage -Force
Copy-Item -LiteralPath (Join-Path $LlmVendor 'LICENSE') -Destination (Join-Path $MergedStage 'LICENSE.llama.cpp') -Force -ErrorAction SilentlyContinue
if (-not (Test-Path -LiteralPath (Join-Path $MergedStage 'llama-server.exe'))) {
    throw "发布目录缺少 llama-server.exe（本地大模型运行库）"
}
if (-not (Test-Path -LiteralPath (Join-Path $MergedStage 'LLMHelper.exe'))) {
    throw "发布目录缺少 LLMHelper.exe"
}

# 3. 架构与关键文件硬校验
Write-Host "==> 校验关键二进制与共享资源"
$MainExe = Join-Path $MergedStage 'GerbeePDF.exe'
$CliExe = Join-Path $MergedStage 'gerbeepdf-cli.exe'
Assert-PE64Binary -Path $MainExe
Assert-PE64Binary -Path $CliExe

$PdfiumCandidates = @(
    (Join-Path $MergedStage 'pdfium.dll'),
    (Join-Path $MergedStage 'runtimes\win-x64\native\pdfium.dll')
)
$PdfiumPath = $PdfiumCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $PdfiumPath) {
    throw "发布目录缺少 pdfium.dll（检查 PDFiumCore win-x64 运行时资产）"
}
Assert-PE64Binary -Path $PdfiumPath

foreach ($qr in @('donate-wechat.png', 'donate-alipay.jpg')) {
    $qrPath = Join-Path $MergedStage ("assets\donate-qr-placeholder\" + $qr)
    if (-not (Test-Path -LiteralPath $qrPath)) {
        throw "发布目录缺少共享打赏资源: $qrPath"
    }
}

# 4. 发布产物 CLI 冒烟验证
Write-Host "==> CLI 发布产物冒烟验证"
$cliOut = & $CliExe --version
if ($LASTEXITCODE -ne 0) { throw "gerbeepdf-cli --version 执行失败" }
Write-Host "    CLI 输出: $cliOut"
if ($cliOut -notmatch [regex]::Escape($Version)) {
    throw "CLI 输出版本号与 VERSION($Version) 不一致: $cliOut"
}

# 5. 可选 Authenticode 签名（配置环境变量后生效）
Invoke-AuthenticodeSignIfConfigured -FilePath $MainExe
Invoke-AuthenticodeSignIfConfigured -FilePath $CliExe

# 6. 打包绿色便携版 ZIP（带 .portable 标记，供 UpdateChecker 识别便携版）
Write-Host "==> 生成绿色便携版: $PortableZip"
Copy-Item -Path (Join-Path $MergedStage '*') -Destination $PortableStage -Recurse -Force
Copy-Item -LiteralPath (Join-Path $Root 'LICENSE') -Destination (Join-Path $PortableStage 'LICENSE.txt') -Force
Copy-Item -LiteralPath (Join-Path $Root 'THIRD_PARTY_NOTICES.md') -Destination (Join-Path $PortableStage 'THIRD_PARTY_NOTICES.md') -Force
Set-Content -LiteralPath (Join-Path $PortableStage '.portable') -Value "GerbeePDF Portable Mode Marker`n" -Encoding UTF8
Set-Content -LiteralPath (Join-Path $PortableStage '使用说明.txt') -Value @"
GerbeePDF v$Version (Windows x64 便携版 / Portable)

1. 解压后直接双击 GerbeePDF.exe 即可使用，无需安装。
2. 同目录下的 .portable 文件用于标识便携模式（检查更新时将只匹配 Portable.zip）。
3. 命令行工具为同目录下的 gerbeepdf-cli.exe。
4. 所有处理均在本地离线完成，无云端、无账号、无上传。
"@ -Encoding UTF8

Compress-Archive -Path (Join-Path $PortableStage '*') -DestinationPath $PortableZip -CompressionLevel Optimal -Force

# 7. 使用 Inno Setup 6 生成安装版 Setup.exe
Write-Host "==> 生成安装包: $SetupExe"
$Iscc = Get-Command iscc.exe -ErrorAction SilentlyContinue
if ($Iscc) {
    $IsccPath = $Iscc.Source
} elseif (Test-Path -LiteralPath 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe') {
    $IsccPath = 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe'
} elseif (Test-Path -LiteralPath 'C:\Program Files\Inno Setup 6\ISCC.exe') {
    $IsccPath = 'C:\Program Files\Inno Setup 6\ISCC.exe'
} else {
    throw "未找到 Inno Setup 6 编译器 (ISCC.exe)。请安装 Inno Setup 6 或在 GitHub Actions windows-latest 运行。"
}

$IssFile = Join-Path $Root 'packaging\windows\GerbeePDF.iss'
& $IsccPath `
    "/DMyAppVersion=$Version" `
    "/DStageDir=$MergedStage" `
    "/DOutputDir=$DistDir" `
    "/DRepoRoot=$Root" `
    $IssFile
if ($LASTEXITCODE -ne 0) { throw "ISCC 编译安装包失败（退出码 $LASTEXITCODE）" }
if (-not (Test-Path -LiteralPath $SetupExe)) {
    throw "未生成预期安装包: $SetupExe"
}

Invoke-AuthenticodeSignIfConfigured -FilePath $SetupExe

# 8. 生成 Windows 校验清单（与 Linux sha256sum / macOS shasum -a 256 同格式）
Write-Host "==> 生成 SHA256SUMS-windows.txt"
$lines = foreach ($artifact in @($SetupExe, $PortableZip)) {
    $hash = (Get-FileHash -LiteralPath $artifact -Algorithm SHA256).Hash.ToLowerInvariant()
    "{0}  {1}" -f $hash, (Split-Path -Leaf $artifact)
}
[System.IO.File]::WriteAllLines($ShaFile, $lines, [System.Text.UTF8Encoding]::new($false))
Get-Content -LiteralPath $ShaFile

Write-Host "==> 完成 Windows x64 构建:"
Write-Host "    Setup   : $SetupExe"
Write-Host "    Portable: $PortableZip"

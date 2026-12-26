#!/usr/bin/env bash
# GerbeePDF 双平台版本一致性、合规红线 & 换行符校验门禁
# 检查项：
#   1. 根目录 VERSION 格式合法（X.Y.Z）
#   2. 根目录 VERSION 与 macOS GerbeePDFInfo.swift 一致
#   3. 若传入 --tag vX.Y.Z（或 GITHUB_REF=refs/tags/vX.Y.Z），校验 Tag 与 VERSION 一致
#   4. 校验 Windows Directory.Packages.props 存在且 PDFsharp* 版本严格 < 6.5.0（MIT 红线）
#   5. 校验 Windows 依赖中不含禁用 AGPL/GPL/商业受限包（MuPDF/Ghostscript/Poppler/iText/ImageSharp）
#   6. 校验根目录 VERSION 与仓库内所有 .sh 脚本不含 CRLF（\r），防止跨平台污染
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TAG_ARG=""
while [ $# -gt 0 ]; do
    case "$1" in
        --tag)
            TAG_ARG="${2:-}"
            shift 2
            ;;
        *)
            echo "ERROR: 未知参数: $1" >&2
            exit 2
            ;;
    esac
done

# 1. 读取根目录 VERSION
if [ ! -f "$ROOT/VERSION" ]; then
    echo "ERROR: 缺少根目录 VERSION 文件" >&2
    exit 1
fi
ROOT_VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
if ! [[ "$ROOT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "ERROR: 根目录 VERSION 格式非法: '$ROOT_VERSION'（期望 X.Y.Z）" >&2
    exit 1
fi

# 2. 读取 macOS GerbeePDFInfo.swift 版本
MAC_INFO="$ROOT/engines/pdf-core/Sources/PDFCoreKit/GerbeePDFInfo.swift"
if [ ! -f "$MAC_INFO" ]; then
    echo "ERROR: 未找到 $MAC_INFO" >&2
    exit 1
fi
MAC_VERSION="$(grep -E 'public static let version' "$MAC_INFO" | sed -E 's/.*"([^"]+)".*/\1/' | tr -d '[:space:]')"
if [ "$MAC_VERSION" != "$ROOT_VERSION" ]; then
    echo "ERROR: macOS 版本不一致！VERSION='$ROOT_VERSION'，GerbeePDFInfo.swift='$MAC_VERSION'" >&2
    exit 1
fi

# 3. 校验 Windows Directory.Build.props 读取根 VERSION（禁止硬编码漂移）
WIN_PROPS="$ROOT/apps/windows-app/Directory.Build.props"
if [ ! -f "$WIN_PROPS" ]; then
    echo "ERROR: 未找到 $WIN_PROPS" >&2
    exit 1
fi
if ! grep -q "VERSION" "$WIN_PROPS"; then
    echo "ERROR: $WIN_PROPS 未从根目录 VERSION 读取版本号" >&2
    exit 1
fi

# 4. 校验 Git Tag（如果传入或处于 tag ref）
REF_TAG="$TAG_ARG"
if [ -z "$REF_TAG" ] && [[ "${GITHUB_REF:-}" == refs/tags/v* ]]; then
    REF_TAG="${GITHUB_REF#refs/tags/}"
fi
if [ -n "$REF_TAG" ]; then
    CLEAN_TAG="${REF_TAG#v}"
    if [ "$CLEAN_TAG" != "$ROOT_VERSION" ]; then
        echo "ERROR: Git Tag 与 VERSION 不一致！Tag='$REF_TAG'，VERSION='$ROOT_VERSION'" >&2
        exit 1
    fi
fi

# 5. 合规红线校验：检查 Windows 包版本锁定文件
WIN_PKGS="$ROOT/apps/windows-app/Directory.Packages.props"
if [ ! -f "$WIN_PKGS" ]; then
    echo "ERROR: 未找到 $WIN_PKGS" >&2
    exit 1
fi

# 5a. 禁止将 PDFsharp 升至 >= 6.5.0（6.5.0 起已改为 AGPL-3.0 / 商业双许可）
while IFS= read -r line; do
    if echo "$line" | grep -qiE 'Include="PDFsharp'; then
        ver="$(echo "$line" | sed -nE 's/.*Version="\[?([0-9]+\.[0-9]+(\.[0-9]+)?).*/\1/p')"
        if [ -z "$ver" ]; then
            echo "ERROR: 无法解析 PDFsharp 版本号: $line" >&2
            exit 1
        fi
        major="${ver%%.*}"
        rest="${ver#*.}"
        minor="${rest%%.*}"
        if [ "$major" -gt 6 ] || { [ "$major" -eq 6 ] && [ "$minor" -ge 5 ]; }; then
            echo "ERROR: 合规红线拦截！PDFsharp 版本 $ver >= 6.5.0（已切换 AGPL-3.0/商业许可），必须锁定 <= 6.2.4（MIT）！" >&2
            exit 1
        fi
        echo "OK: PDFsharp 许可校验通过（版本 $ver <= 6.2.4 MIT）"
    fi
done < "$WIN_PKGS"

# 5b. 禁止引入已知 GPL/AGPL 或商业受限包
FORBIDDEN_REGEX='Include="[^"]*(MuPDF|Ghostscript|Poppler|iText|SixLabors\.ImageSharp|Aspose|Syncfusion|IronPdf|Spire\.PDF)[^"]*"'
if grep -qiE "$FORBIDDEN_REGEX" "$WIN_PKGS"; then
    echo "ERROR: 合规红线拦截！Directory.Packages.props 中检测到禁止引入的受限或 GPL/AGPL 依赖：" >&2
    grep -niE "$FORBIDDEN_REGEX" "$WIN_PKGS" >&2
    exit 1
fi

# 6. 换行符安全校验：根目录 VERSION 与所有 .sh 脚本禁止包含 CRLF（\r）
CRLF_FOUND=0
check_no_cr() {
    local target="$1"
    local cr_count
    cr_count="$(LC_ALL=C tr -d -c '\r' < "$target" | wc -c | tr -d '[:space:]')"
    if [ "${cr_count:-0}" -gt 0 ]; then
        echo "ERROR: 检测到 CRLF（\\r）换行符污染: ${target}" >&2
        CRLF_FOUND=1
    fi
}

check_no_cr "$ROOT/VERSION"
while IFS= read -r sh_file; do
    [ -n "$sh_file" ] || continue
    check_no_cr "$sh_file"
done < <(find "$ROOT" \
    \( -path "$ROOT/.git" -o -path "$ROOT/.build" -o -path "$ROOT/build" -o -path "$ROOT/dist" -o -name "bin" -o -name "obj" \) -prune \
    -o -type f -name "*.sh" -print | sort)

if [ "$CRLF_FOUND" -ne 0 ]; then
    echo "ERROR: 换行符门禁拦截！请将上述文件转换为 LF（Unix）换行符后重试。" >&2
    exit 1
fi
echo "OK: CRLF 换行符巡检通过（VERSION 与全部 .sh 均为纯 LF）"

echo "OK: 版本一致性、许可红线与换行符校验全部通过（VERSION=${ROOT_VERSION}，macOS=${MAC_VERSION}${REF_TAG:+，Tag=${REF_TAG}}）"

#!/usr/bin/env bash
# GerbeePDF macOS 双架构一键打包脚本
# 输出:
#   dist/GerbeePDF.app                   Universal Binary (arm64 + x86_64)
#   dist/GerbeePDF-macOS-Universal.dmg   含 Applications 拖拽布局
#   dist/SHA256SUMS.txt
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

APP_NAME="GerbeePDF"
VERSION="$(grep -E 'public static let version' engines/pdf-core/Sources/PDFCoreKit/GerbeePDFInfo.swift | sed -E 's/.*"([^"]+)".*/\1/')"
BUILD_NUMBER="$(grep -E 'public static let build' engines/pdf-core/Sources/PDFCoreKit/GerbeePDFInfo.swift | sed -E 's/.*= ([0-9]+).*/\1/')"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
DMG="$DIST/$APP_NAME-macOS-Universal.dmg"
SCRATCH="$ROOT/build/macos"

echo "==> GerbeePDF v$VERSION (build $BUILD_NUMBER) 双架构构建"
rm -rf "$SCRATCH" "$APP" "$DMG" "$DIST/SHA256SUMS.txt"
mkdir -p "$SCRATCH" "$DIST"

# ---- 1. 双架构编译（SPM 一次构建 arm64 + x86_64） ----
# 显式传递当前 Xcode SDK 版本给链接器（minos 保持 14.0 兼容旧系统，sdk 写入真实 SDK 版本如 26.x/27.x），
# 防止 SwiftPM 默认把 LC_BUILD_VERSION.sdk 写成 14.0 导致 macOS 26+ 关闭原生 Liquid Glass 渲染管线。
SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || echo "14.0")"
echo "==> swift build (universal, minos=14.0, sdk=$SDK_VER)"
# swiftbuild 后端支持 -Xlinker 参数透传；Swift 6.0（如 Xcode 16）多架构构建走 xcodebuild 后端时，
# -Xlinker 会被拼接成单个字符串传给 clang（报 unknown argument: '-platform_version'），
# 而 xcodebuild 后端本身会自动写入真实 SDK 版本到 LC_BUILD_VERSION.sdk，因此该后端下不传 -Xlinker。
BUILD_SYSTEM_ARGS=(--build-system swiftbuild)
LINKER_PLATFORM_FLAGS=(-Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VER")
if ! swift build --help 2>/dev/null | grep -q "swiftbuild"; then
    BUILD_SYSTEM_ARGS=()
    LINKER_PLATFORM_FLAGS=()
fi
swift build -c release "${BUILD_SYSTEM_ARGS[@]}" --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" \
    "${LINKER_PLATFORM_FLAGS[@]}" --product GerbeePDFApp
swift build -c release "${BUILD_SYSTEM_ARGS[@]}" --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" \
    "${LINKER_PLATFORM_FLAGS[@]}" --product GerbeePDFFinderSync
swift build -c release "${BUILD_SYSTEM_ARGS[@]}" --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" \
    "${LINKER_PLATFORM_FLAGS[@]}" --product gerbeepdf

# 产物目录由 swift build 自己解析：swiftbuild 输出到 <scratch>/out/Products/Release，
# xcodebuild 后端输出到 <scratch>/apple/...，不能写死路径。
BIN_DIR="$(swift build -c release "${BUILD_SYSTEM_ARGS[@]}" --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" --show-bin-path)"
if [ ! -x "$BIN_DIR/GerbeePDFApp" ] || [ ! -x "$BIN_DIR/gerbeepdf" ] || [ ! -x "$BIN_DIR/GerbeePDFFinderSync" ]; then
    echo "ERROR: 产物目录缺少可执行文件: $BIN_DIR" >&2
    ls -la "$BIN_DIR" >&2 || true
    exit 1
fi
ls -la "$BIN_DIR"

# ---- 1.5 本地大模型运行时（LLMHelper + llama.cpp 双架构库） ----
echo "==> 构建本地大模型运行时（LLMHelper）"
if [ ! -s "$ROOT/Vendor/llm-lib/include/llama.h" ] || [ ! -d "$ROOT/Vendor/llm-lib/lib-x64" ]; then
    echo "==> 缺少 llama.cpp 依赖，自动执行 scripts/bootstrap-llm.sh"
    bash "$ROOT/scripts/bootstrap-llm.sh"
fi
# 重建条件必须包含 Vendor/llm-lib 变更：bootstrap 重新拉取后 main.cpp 未变，
# 若不重建 Helper 就会链接旧版头文件 ABI，运行时加载新版 dylib 会 Symbol not found 或崩溃。
LLM_STAMP="$ROOT/build/helpers/.llm-lib.stamp"
VENDOR_HASH="$(find "$ROOT/Vendor/llm-lib/include" "$ROOT/Vendor/llm-lib/lib-arm64" "$ROOT/Vendor/llm-lib/lib-x64" \
    \( -name '*.h' -o -name '*.dylib' \) -type f 2>/dev/null | sort | xargs shasum -a 256 2>/dev/null | shasum -a 256 | awk '{print $1}')"
NEED_HELPER_BUILD=0
[ ! -x "$ROOT/build/helpers/LLMHelper" ] && NEED_HELPER_BUILD=1
[ -n "$(find "$ROOT/Helpers/LLMHelper/main.cpp" -newer "$ROOT/build/helpers/LLMHelper" 2>/dev/null)" ] && NEED_HELPER_BUILD=1
if [ ! -f "$LLM_STAMP" ] || [ "$(cat "$LLM_STAMP" 2>/dev/null)" != "$VENDOR_HASH" ]; then
    echo "==> Vendor/llm-lib 已变更或缺少哈希戳，重建 LLMHelper"
    NEED_HELPER_BUILD=1
fi
if [ "$NEED_HELPER_BUILD" = "1" ]; then
    bash "$ROOT/scripts/build-llm-helper.sh"
    printf '%s' "$VENDOR_HASH" > "$LLM_STAMP"
fi
LLM_HELPER="$ROOT/build/helpers/LLMHelper"
LLM_VENDOR="$ROOT/Vendor/llm-lib"

# ---- 2. 组装 .app ----
echo "==> 组装 .app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" \
         "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/MacOS" \
         "$APP/Contents/Helpers" "$APP/Contents/Frameworks"
cp "$BIN_DIR/GerbeePDFApp" "$APP/Contents/MacOS/$APP_NAME"
cp "$BIN_DIR/gerbeepdf" "$APP/Contents/MacOS/gerbeepdf-cli"
cp "$BIN_DIR/GerbeePDFFinderSync" "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/MacOS/GerbeePDFFinderSync"
cp "$LLM_HELPER" "$APP/Contents/Helpers/LLMHelper"
chmod +x "$APP/Contents/Helpers/LLMHelper"
# llama.cpp 双架构运行库（按架构分别 lipo 成 universal dylib）
# 注意：llama.cpp 官方 b13068 的 x86_64 归档没有 libggml-metal（x86_64 走 CPU/BLAS），
# 因此 Metal 后端仅 arm64 提供；其余库均为 Universal（arm64 + x86_64）。
LLM_UNIVERSAL_LIBS=(libllama.1.1.1 libllama-common.1.1.1 libggml.1.2.0 libggml-base.1.2.0 \
                    libggml-cpu.1.2.0 libggml-blas.1.2.0 libggml-rpc.1.2.0)
LLM_ARM64_ONLY_LIBS=(libggml-metal.1.2.0)
link_llm_lib() {
    local lib="$1" base ver
    base="${lib%%.*}"; ver="${lib#*.}"
    ln -sf "$lib.dylib" "$APP/Contents/Frameworks/$base.1.dylib"
    ln -sf "$base.1.dylib" "$APP/Contents/Frameworks/$base.dylib"
}
for lib in "${LLM_UNIVERSAL_LIBS[@]}"; do
    arm64_lib="$LLM_VENDOR/lib-arm64/$lib.dylib"
    x64_lib="$LLM_VENDOR/lib-x64/$lib.dylib"
    if [ -f "$arm64_lib" ] && [ -f "$x64_lib" ]; then
        lipo -create "$arm64_lib" "$x64_lib" -output "$APP/Contents/Frameworks/$lib.dylib"
        link_llm_lib "$lib"
    elif [ -f "$arm64_lib" ]; then
        cp "$arm64_lib" "$APP/Contents/Frameworks/$lib.dylib"
        link_llm_lib "$lib"
    fi
done
for lib in "${LLM_ARM64_ONLY_LIBS[@]}"; do
    arm64_lib="$LLM_VENDOR/lib-arm64/$lib.dylib"
    if [ -f "$arm64_lib" ]; then
        cp "$arm64_lib" "$APP/Contents/Frameworks/$lib.dylib"
        link_llm_lib "$lib"
    fi
done
mkdir -p "$APP/Contents/Resources/Licenses"
cp "$LLM_VENDOR/LICENSE.llama.cpp" "$APP/Contents/Resources/Licenses/LICENSE.llama.cpp"
cp "$ROOT/packaging/macos/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/packaging/macos/FinderSyncInfo.plist" "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/Info.plist"
# 用 PlistBuddy 精确设置版本号（避免 sed 硬编码匹配旧版本号失效，也不误伤值为 1 的其它配置项）
for plist in "$APP/Contents/Info.plist" "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/Info.plist"; do
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "$plist"
done
# 校验主 App 与 Finder 扩展版本完全一致，且与 GerbeePDFInfo 同步
APP_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
EXT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/Info.plist")"
if [ "$APP_VER" != "$VERSION" ] || [ "$EXT_VER" != "$VERSION" ]; then
    echo "ERROR: 版本号不一致（期望 $VERSION，主 App $APP_VER，扩展 $EXT_VER）" >&2; exit 1
fi

# 资源：应用图标（透明底高清原图 + .icns）+ 打赏收款码
if [ ! -f "$ROOT/packaging/macos/AppIcon.icns" ]; then
    echo "ERROR: 缺少应用图标 $ROOT/packaging/macos/AppIcon.icns" >&2; exit 1
fi
cp "$ROOT/packaging/macos/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# 注入中文本地化资源包，确保访达打开/保存面板与系统组件按中文显示
cp -R "$ROOT/packaging/macos/zh_CN.lproj" "$APP/Contents/Resources/zh_CN.lproj"
cp -R "$ROOT/packaging/macos/zh-Hans.lproj" "$APP/Contents/Resources/zh-Hans.lproj"
mkdir -p "$APP/Contents/Resources/assets/app-icon"
if [ ! -f "$ROOT/assets/app-icon/gerbeepdf_icon_1024.png" ]; then
    echo "ERROR: 缺少透明底应用图标 $ROOT/assets/app-icon/gerbeepdf_icon_1024.png" >&2; exit 1
fi
cp "$ROOT/assets/app-icon/gerbeepdf_icon_1024.png" "$APP/Contents/Resources/assets/app-icon/gerbeepdf_icon_1024.png"
cp -R "$ROOT/assets/donate-qr-placeholder" "$APP/Contents/Resources/assets/donate-qr-placeholder"
mkdir -p "$APP/Contents/Resources/scripts"
cp "$ROOT/packaging/macos/create-quick-action.sh" "$APP/Contents/Resources/scripts/create-quick-action.sh"
chmod +x "$APP/Contents/Resources/scripts/create-quick-action.sh"

# PkgInfo
printf 'APPL????' > "$APP/Contents/PkgInfo"
printf 'XPC!????' > "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/PkgInfo"

# ---- 3. 双架构校验 ----
echo "==> 校验架构（必须同时包含 arm64 与 x86_64）"
for bin in "$APP/Contents/MacOS/$APP_NAME" "$APP/Contents/MacOS/gerbeepdf-cli" \
           "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/MacOS/GerbeePDFFinderSync" \
           "$APP/Contents/Helpers/LLMHelper"; do
    archs="$(lipo -archs "$bin")"
    echo "    $(basename "$bin"): $archs"
    if ! echo "$archs" | grep -q "arm64"; then echo "ERROR: $bin 缺少 arm64" >&2; exit 1; fi
    if ! echo "$archs" | grep -q "x86_64"; then echo "ERROR: $bin 缺少 x86_64" >&2; exit 1; fi
done
for dylib in "$APP/Contents/Frameworks"/lib*.dylib; do
    [ -L "$dylib" ] && continue
    archs="$(lipo -archs "$dylib")"
    case "$(basename "$dylib")" in
        libggml-metal.*)
            if ! echo "$archs" | grep -q "arm64"; then
                echo "ERROR: 运行库 $dylib 缺少 arm64: $archs" >&2
                exit 1
            fi
            ;;
        *)
            if ! echo "$archs" | grep -q "arm64" || ! echo "$archs" | grep -q "x86_64"; then
                echo "ERROR: 运行库 $dylib 不是双架构: $archs" >&2
                exit 1
            fi
            ;;
    esac
done
echo "    LLMHelper + llama.cpp 运行库架构校验通过（Metal 为 arm64 专用，其余为 Universal）"

# ---- 4. 签名（可选，环境变量驱动） ----
# 开发默认 ad-hoc 签名；设置 SIGN_IDENTITY 后走 Developer ID 深度签名
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
ENT_APP="$ROOT/packaging/macos/entitlements/App.entitlements"
ENT_EXT="$ROOT/packaging/macos/entitlements/FinderSync.entitlements"
if [ -n "$SIGN_IDENTITY" ]; then
    echo "==> 使用 Developer ID 签名: $SIGN_IDENTITY"
    for dylib in "$APP/Contents/Frameworks"/lib*.dylib; do
        [ -L "$dylib" ] && continue
        codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$dylib"
    done
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" \
        "$APP/Contents/Helpers/LLMHelper"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" \
        "$APP/Contents/MacOS/gerbeepdf-cli"
    codesign --force --options runtime --timestamp \
        --entitlements "$ENT_EXT" --sign "$SIGN_IDENTITY" \
        "$APP/Contents/PlugIns/$APP_NAME-finder.appex"
    codesign --force --options runtime --timestamp \
        --entitlements "$ENT_APP" --sign "$SIGN_IDENTITY" "$APP"
else
    echo "==> ad-hoc 签名（开发测试）"
    # 内嵌 CLI、Helper 与 dylib 需单独签名（--deep 不适用于带 entitlements 的扩展）
    # 子组件签名失败只警告并计数；但主 bundle 失败必须中止——否则会产出未签名的 DMG，
    # 表现为「本地模型加载失败」等难以定位的运行时错误。
    SIGN_FAILURES=0
    sign_adhoc() {
        if ! codesign --force --sign - --timestamp=none "$@" 2>&1; then
            echo "WARN: ad-hoc 签名失败: $*" >&2
            SIGN_FAILURES=$((SIGN_FAILURES + 1))
        fi
    }
    for dylib in "$APP/Contents/Frameworks"/lib*.dylib; do
        [ -L "$dylib" ] && continue
        sign_adhoc "$dylib"
    done
    sign_adhoc "$APP/Contents/Helpers/LLMHelper"
    sign_adhoc "$APP/Contents/MacOS/gerbeepdf-cli"
    sign_adhoc --entitlements "$ENT_EXT" "$APP/Contents/PlugIns/$APP_NAME-finder.appex"
    if ! codesign --force --sign - --timestamp=none --entitlements "$ENT_APP" "$APP" 2>&1; then
        echo "ERROR: 主 App ad-hoc 签名失败" >&2
        exit 1
    fi
    echo "    ad-hoc 签名完成（子组件失败 $SIGN_FAILURES 处）"
    # 自检：确认签名结构完整（Helper 与 dylib 未签名时 dyld 会拒绝加载）
    if ! codesign --verify --deep --strict "$APP" 2>&1; then
        echo "ERROR: 签名校验失败（codesign --verify）" >&2
        exit 1
    fi
fi

# ---- 5. 公证钩子（预留）：设置 NOTARIZE=1 且提供凭证时执行 ----
if [ "${NOTARIZE:-0}" = "1" ]; then
    echo "==> 公证（Notarization）钩子"
    if [ -z "$SIGN_IDENTITY" ]; then
        echo "ERROR: NOTARIZE=1 需要同时设置 SIGN_IDENTITY（Developer ID Application）" >&2
        exit 1
    fi
    NOTARIZE_ZIP="$SCRATCH/notarize.zip"
    ditto -c -k --keepParent "$APP" "$NOTARIZE_ZIP"
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        xcrun notarytool submit "$NOTARIZE_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    else
        : "${APPLE_ID:?NOTARIZE=1 需要 APPLE_ID}"
        : "${APPLE_TEAM_ID:?NOTARIZE=1 需要 APPLE_TEAM_ID}"
        : "${APPLE_APP_PASSWORD:?NOTARIZE=1 需要 APPLE_APP_PASSWORD}"
        xcrun notarytool submit "$NOTARIZE_ZIP" \
            --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD" --wait
    fi
    xcrun stapler staple "$APP"
fi

# ---- 6. 生成 DMG（含 Applications 拖拽布局） ----
echo "==> 生成 DMG"
DMG_STAGE="$SCRATCH/dmg-stage"
rm -rf "$DMG_STAGE"; mkdir -p "$DMG_STAGE"
# 用 ditto 完整保留扩展属性与签名结构
ditto "$APP" "$DMG_STAGE/$APP_NAME.app"
ln -s /Applications "$DMG_STAGE/Applications"
# 说明文件
cat > "$DMG_STAGE/安装说明.txt" <<TXT
GerbeePDF v${VERSION} macOS Universal

1. 把 GerbeePDF.app 拖到 Applications 文件夹。
2. 首次打开若提示“无法验证开发者”，在“系统设置 → 隐私与安全性”中点击“仍要打开”。
3. 启用访达右键菜单：系统设置 → 通用 → 登录项与扩展 → 文件扩展 → 勾选 GerbeePDF。
   若右键菜单未刷新，可在应用内“访达右键菜单”面板点击“重新注册扩展 / 重启访达”。
4. 全部处理均在本地离线完成，无云端、无账号、无上传。
5. AI 助手支持本地 GGUF 大模型（首次使用可在 AI 助手内一键下载，模型独立存放于
   ~/Library/Application Support/GerbeePDF/LLMModels，也可切换在线 API）。
TXT
hdiutil create -volname "${APP_NAME} ${VERSION}" -srcfolder "$DMG_STAGE" \
    -ov -format UDZO -imagekey zlib-level=9 "$DMG" >/dev/null
# 正式签名时对 DMG 本体也签名
if [ -n "$SIGN_IDENTITY" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG"
fi

# ---- 7. 清理 DMG 暂存副本，避免系统出现两个同名 GerbeePDF.app ----
rm -rf "$DMG_STAGE"

# ---- 8. SHA256SUMS ----
echo "==> 生成 SHA256SUMS.txt"
( cd "$DIST" && shasum -a 256 "$(basename "$DMG")" > SHA256SUMS.txt )
cat "$DIST/SHA256SUMS.txt"

echo "==> 完成: $DMG"
lipo -info "$APP/Contents/MacOS/$APP_NAME" 2>/dev/null || true
lipo -info "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/MacOS/GerbeePDFFinderSync" 2>/dev/null || true
vtool -show-build "$APP/Contents/MacOS/$APP_NAME" 2>/dev/null | grep -E "architecture|minos|sdk" || true

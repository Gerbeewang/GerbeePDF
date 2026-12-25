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
echo "==> swift build (universal)"
swift build -c release --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" \
    --product GerbeePDFApp
swift build -c release --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" \
    --product GerbeePDFFinderSync
swift build -c release --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" \
    --product gerbeepdf

# 产物目录由 swift build 自己解析：本地 swiftpm 输出到 <scratch>/out/Products/Release，
# 而 CI（Xcode 16 / Swift 6.0）走 xcodebuild 后端会输出到 <scratch>/apple/...，不能写死路径。
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" --show-bin-path)"
if [ ! -x "$BIN_DIR/GerbeePDFApp" ] || [ ! -x "$BIN_DIR/gerbeepdf" ] || [ ! -x "$BIN_DIR/GerbeePDFFinderSync" ]; then
    echo "ERROR: 产物目录缺少可执行文件: $BIN_DIR" >&2
    ls -la "$BIN_DIR" >&2 || true
    exit 1
fi
ls -la "$BIN_DIR"

# ---- 2. 组装 .app ----
echo "==> 组装 .app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" \
         "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/MacOS"
cp "$BIN_DIR/GerbeePDFApp" "$APP/Contents/MacOS/$APP_NAME"
cp "$BIN_DIR/gerbeepdf" "$APP/Contents/MacOS/gerbeepdf-cli"
cp "$BIN_DIR/GerbeePDFFinderSync" "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/MacOS/GerbeePDFFinderSync"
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

# 资源：图标 + 打赏占位
if [ -f "$ROOT/packaging/macos/AppIcon.icns" ]; then
    cp "$ROOT/packaging/macos/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
mkdir -p "$APP/Contents/Resources/assets"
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
           "$APP/Contents/PlugIns/$APP_NAME-finder.appex/Contents/MacOS/GerbeePDFFinderSync"; do
    archs="$(lipo -archs "$bin")"
    echo "    $(basename "$bin"): $archs"
    if ! echo "$archs" | grep -q "arm64"; then echo "ERROR: $bin 缺少 arm64" >&2; exit 1; fi
    if ! echo "$archs" | grep -q "x86_64"; then echo "ERROR: $bin 缺少 x86_64" >&2; exit 1; fi
done

# ---- 4. 签名（可选，环境变量驱动） ----
# 开发默认 ad-hoc 签名；设置 SIGN_IDENTITY 后走 Developer ID 深度签名
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
ENT_APP="$ROOT/packaging/macos/entitlements/App.entitlements"
ENT_EXT="$ROOT/packaging/macos/entitlements/FinderSync.entitlements"
if [ -n "$SIGN_IDENTITY" ]; then
    echo "==> 使用 Developer ID 签名: $SIGN_IDENTITY"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" \
        "$APP/Contents/MacOS/gerbeepdf-cli"
    codesign --force --options runtime --timestamp \
        --entitlements "$ENT_EXT" --sign "$SIGN_IDENTITY" \
        "$APP/Contents/PlugIns/$APP_NAME-finder.appex"
    codesign --force --options runtime --timestamp \
        --entitlements "$ENT_APP" --sign "$SIGN_IDENTITY" "$APP"
else
    echo "==> ad-hoc 签名（开发测试）"
    # 内嵌 CLI 需单独签名（--deep 不适用于带 entitlements 的扩展）
    codesign --force --sign - --timestamp=none "$APP/Contents/MacOS/gerbeepdf-cli" 2>&1 || true
    codesign --force --sign - --timestamp=none \
        --entitlements "$ENT_EXT" "$APP/Contents/PlugIns/$APP_NAME-finder.appex" 2>&1 || true
    codesign --force --sign - --timestamp=none \
        --entitlements "$ENT_APP" "$APP" 2>&1 || true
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

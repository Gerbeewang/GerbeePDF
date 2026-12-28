#!/usr/bin/env bash
# 拉取 GerbeePDF 本地大模型运行时依赖（llama.cpp b13068，MIT 许可）。
# 下载固定版本归档并校验 SHA-256，解压到 Vendor/llm-lib/（该目录不入库）。
# 不下载任何模型权重（GGUF 由用户在 App 内下载或导入，独立存放于 Application Support）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR_DIR="${VENDOR_DIR:-$ROOT/Vendor/llm-lib}"
CACHE_DIR="${DEPENDENCY_CACHE_DIR:-$ROOT/.build/dependency-cache}"

if [ "$(uname -s)" != "Darwin" ]; then
    echo "ERROR: 本地大模型运行时仅支持在 macOS 上构建" >&2
    exit 1
fi
for tool in curl shasum tar ditto lipo; do
    command -v "$tool" >/dev/null || { echo "ERROR: 缺少工具: $tool" >&2; exit 1; }
done

mkdir -p "$CACHE_DIR"
STAGE="$(mktemp -d "$CACHE_DIR/bootstrap-llm.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

verify_sha256() {
    local path="$1" expected="$2" actual
    actual="$(shasum -a 256 "$path" | awk '{print $1}')"
    if [ "$actual" != "$expected" ]; then
        echo "ERROR: SHA-256 校验失败: $path" >&2
        echo "  期望: $expected" >&2
        echo "  实际: $actual" >&2
        return 1
    fi
}

fetch() {
    local name="$1" url="$2" digest="$3"
    if [ -f "$CACHE_DIR/$name" ]; then
        echo "==> 校验缓存 $name"
        # 缓存损坏时必须删除后重新下载；否则坏文件留在原地，
        # 之后每次运行都在 `set -e` 下校验失败退出，用户只能手动清缓存才能恢复。
        if ! verify_sha256 "$CACHE_DIR/$name" "$digest"; then
            echo "==> 缓存损坏，删除后重新下载: $name" >&2
            rm -f "$CACHE_DIR/$name"
        fi
    fi
    if [ ! -f "$CACHE_DIR/$name" ]; then
        echo "==> 下载 $name"
        curl --fail --location --retry 3 --connect-timeout 20 --max-time 900 \
            --proto '=https' --proto-redir '=https' \
            --output "$STAGE/$name.download" "$url"
        verify_sha256 "$STAGE/$name.download" "$digest"
        mv "$STAGE/$name.download" "$CACHE_DIR/$name"
    fi
}

fetch "llama-b13068-bin-macos-arm64.tar.gz" \
  "https://github.com/ggml-org/llama.cpp/releases/download/b13068/llama-b13068-bin-macos-arm64.tar.gz" \
  "3b833b6852380c8e2d3f64ee4cb7b97f126c444bbc14cd16ee1e06776fa5c0fa"
fetch "llama-b13068-bin-macos-x64.tar.gz" \
  "https://github.com/ggml-org/llama.cpp/releases/download/b13068/llama-b13068-bin-macos-x64.tar.gz" \
  "49f63c44c4a053db332a30ab2cc6dc61b3b1e2d0d4a709a83c4f6c26922eeeba"
fetch "llama-b13068-source.tar.gz" \
  "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/refs/tags/b13068" \
  "bdc027797414d8fbf05606bfe1af331b0cdb6cfa9fb0da9fc4d713e3ce828139"

echo "==> 解压到 $VENDOR_DIR"
mkdir -p "$STAGE/unpack/x64"
tar -xzf "$CACHE_DIR/llama-b13068-bin-macos-arm64.tar.gz" -C "$STAGE/unpack"
tar -xzf "$CACHE_DIR/llama-b13068-bin-macos-x64.tar.gz" -C "$STAGE/unpack/x64"
tar -xzf "$CACHE_DIR/llama-b13068-source.tar.gz" -C "$STAGE/unpack"

ARM="$STAGE/unpack/llama-b13068"
X64="$STAGE/unpack/x64/llama-b13068"
SRC="$STAGE/unpack/llama.cpp-b13068"

LIBS=(libllama.1.1.1 libllama-common.1.1.1 libggml.1.2.0 libggml-base.1.2.0 \
      libggml-cpu.1.2.0 libggml-blas.1.2.0 libggml-rpc.1.2.0)
METAL=libggml-metal.1.2.0

rm -rf "$VENDOR_DIR"
mkdir -p "$VENDOR_DIR/include" "$VENDOR_DIR/lib-arm64" "$VENDOR_DIR/lib-x64"
ditto "$SRC/include" "$VENDOR_DIR/include"
ditto "$SRC/ggml/include" "$VENDOR_DIR/include/ggml"
cp "$ARM/LICENSE" "$VENDOR_DIR/LICENSE.llama.cpp"

copy_arch() {
    local arch="$1" src="$2"
    for spec in "${LIBS[@]}" "$METAL"; do
        local base="${spec%%.*}" ver="${spec#*.}"
        if [ -f "$src/$spec.dylib" ]; then
            cp "$src/$spec.dylib" "$VENDOR_DIR/lib-$arch/"
            ln -sf "$spec.dylib" "$VENDOR_DIR/lib-$arch/$base.1.dylib"
            ln -sf "$base.1.dylib" "$VENDOR_DIR/lib-$arch/$base.dylib"
        fi
    done
}
copy_arch arm64 "$ARM"
copy_arch x64 "$X64"

# 架构与关键头文件校验
# 注意：lipo 的语法是 `lipo <input_file> -verify_arch <arch_type>`。旧写法
# `lipo -verify_arch arm64 "$lib"` 在新版 macOS 上被容忍，但 Xcode 16 的 lipo
# 会报 "unknown architecture specification flag" 并直接失败（GitHub Actions 上必然触发）。
for lib in "$VENDOR_DIR/lib-arm64/"*.dylib; do
    if [ -L "$lib" ]; then continue; fi
    lipo "$lib" -verify_arch arm64
done
for lib in "$VENDOR_DIR/lib-x64/"*.dylib; do
    if [ -L "$lib" ]; then continue; fi
    lipo "$lib" -verify_arch x86_64
done
test -s "$VENDOR_DIR/include/llama.h"
test -s "$VENDOR_DIR/include/ggml/ggml-backend.h"
test -s "$VENDOR_DIR/lib-arm64/libggml-metal.1.2.0.dylib"
test -s "$VENDOR_DIR/lib-x64/libllama.1.1.1.dylib"

echo "==> 依赖就绪: $VENDOR_DIR"
echo "    llama.cpp b13068 (arm64 + x86_64)。模型权重不在此下载。"

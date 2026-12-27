#!/usr/bin/env bash
# 构建 LLMHelper（本地 GGUF 推理运行时，llama.cpp b13068，stdin/stdout 行分隔 JSON-RPC）。
# 产出：build/helpers/LLMHelper（arm64 与 x86_64 的 fat 可执行文件）
# 依赖：先运行 scripts/bootstrap-llm.sh 准备 Vendor/llm-lib。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/Vendor/llm-lib"
OUT_DIR="$ROOT/build/helpers"
OUT="$OUT_DIR/LLMHelper"
SRC="$ROOT/Helpers/LLMHelper/main.cpp"

if [ ! -s "$SRC" ]; then
    echo "ERROR: 缺少源文件 $SRC" >&2
    exit 1
fi
if [ ! -s "$VENDOR/include/llama.h" ] || [ ! -d "$VENDOR/lib-arm64" ] || [ ! -d "$VENDOR/lib-x64" ]; then
    echo "ERROR: 缺少 llama.cpp 依赖，请先运行 scripts/bootstrap-llm.sh" >&2
    exit 1
fi

mkdir -p "$OUT_DIR"
STAGE="$(mktemp -d "$OUT_DIR/.llmhelper.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# 注意：x86_64 归档没有 libggml-metal，Metal 后端仅 arm64 链接；x86_64 自动走 CPU/BLAS。
build_arch() {
    local arch="$1" libdir="$2"
    echo "==> 编译 LLMHelper ($arch)"
    if [ "$arch" = "arm64" ]; then
        clang++ -arch "$arch" -mmacosx-version-min=14.0 -std=c++17 -O2 \
            -o "$STAGE/LLMHelper-$arch" "$SRC" \
            -I"$VENDOR/include" -I"$VENDOR/include/ggml" \
            -L"$VENDOR/$libdir" \
            -lllama -lggml -lggml-base -lggml-cpu -lggml-blas -lggml-rpc -lllama-common -lggml-metal \
            -Wl,-rpath,@loader_path/../Frameworks
    else
        clang++ -arch "$arch" -mmacosx-version-min=14.0 -std=c++17 -O2 \
            -o "$STAGE/LLMHelper-$arch" "$SRC" \
            -I"$VENDOR/include" -I"$VENDOR/include/ggml" \
            -L"$VENDOR/$libdir" \
            -lllama -lggml -lggml-base -lggml-cpu -lggml-blas -lggml-rpc -lllama-common \
            -Wl,-rpath,@loader_path/../Frameworks
    fi
}
build_arch arm64 lib-arm64
build_arch x86_64 lib-x64

lipo -create "$STAGE/LLMHelper-arm64" "$STAGE/LLMHelper-x86_64" -output "$OUT"
chmod +x "$OUT"
echo "==> LLMHelper 架构: $(lipo -archs "$OUT")"
echo "    $(ls -lh "$OUT" | awk '{print $9, $5}')"

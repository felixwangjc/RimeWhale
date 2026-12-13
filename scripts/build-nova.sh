#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cache="$PWD/build/nova-v1"
mkdir -p "$cache"
expected=5f76983e19ce70d680a08cd899013aad79938ef756ba8e20f8b7b0eab6ad00e8
check() { [[ -f "$1" && "$(shasum -a 256 "$1" | cut -d' ' -f1)" == "$2" ]]; }
if ! check "$cache/gpt2-lm.gguf" "$expected"; then
    stage=$(mktemp -d "$cache/stage.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    curl -fLsS --retry 2 https://github.com/nova-ime/nova-model/releases/download/v1/gpt2.gguf -o "$stage/original.gguf"
    check "$stage/original.gguf" b72e0c8728e05454677373c700aba7860c8595c589d73b39683e3de2671708e3
    lib="$PWD/build/native-b11632"
    clang++ -std=c++17 -O2 -I"$lib/llama.cpp-b11632/ggml/include" scripts/nova-lm-only.cpp "$lib/obj/ggml/src/libggml-base.a" -framework Accelerate -o "$stage/convert"
    "$stage/convert" "$stage/original.gguf" "$stage/gpt2-lm.gguf"
    check "$stage/gpt2-lm.gguf" "$expected"
    mv "$stage/gpt2-lm.gguf" "$cache/"
fi
cp "$cache/gpt2-lm.gguf" "$1/nova-v1.gguf"
cp scripts/nova-lm-only.cpp scripts/build-nova.sh "$1/Licenses/"

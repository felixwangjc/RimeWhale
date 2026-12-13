#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/build/native-b11632"
source_dir="$root/llama.cpp-b11632"
obj="$root/obj"
[[ -f "$obj/ready" ]] && exit 0
mkdir -p "$root"
if [[ ! -d "$source_dir" ]]; then
    archive="$root/b11632.tar.gz"
    curl -fLsS --retry 2 https://codeload.github.com/ggml-org/llama.cpp/tar.gz/refs/tags/b11632 -o "$archive"
    echo "8e589ad1bf1f2a77b0d18b644b8c8e171e9172d340c4dbc8773a21ce1989d363  $archive" | shasum -a 256 -c -
    tar xzf "$archive" -C "$root"
fi
cmake_bin="${CMAKE:-cmake}"
"$cmake_bin" -S "$source_dir" -B "$obj" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
    -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DGGML_METAL=OFF -DGGML_BLAS=OFF -DGGML_OPENMP=OFF \
    -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF
"$cmake_bin" --build "$obj" --target llama --parallel 6
touch "$obj/ready"

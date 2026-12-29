#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--build-only" ) ]]; then
    echo "Usage: $0 [--build-only]" >&2
    exit 2
fi
squirrel="${SQUIRREL_APP:-/Library/Input Methods/Squirrel.app}/Contents"
ice="${RIME_DATA:-$HOME/Library/Rime}"
mkdir -p build
stage=$(mktemp -d "$PWD/build/bundle.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/RimeWhale.app"
bundle="$app/Contents"
res="$bundle/Resources"
fw="$bundle/Frameworks"
for file in "$squirrel/Frameworks/librime.1.dylib" "$squirrel/Frameworks/rime-plugins/librime-octagram.dylib" "$ice/build/rime_ice.table.bin" "$ice/build/rime_ice.prism.bin" "$ice/cn_dicts/8105.dict.yaml" "$ice/cn_dicts/41448.dict.yaml" "$ice/cn_dicts/base.dict.yaml"; do
    [[ -f "$file" ]] || { echo "Missing dependency: $file" >&2; exit 1; }
done
mkdir -p "$bundle/MacOS" "$fw" "$res/Rime/build" "$res/en.lproj" "$res/zh-Hans.lproj"
mkdir -p "$res/Licenses"
cp Vendor/Licenses/*.txt THIRD_PARTY.md "$res/Licenses/"
cp "$ice/LICENSE" "$res/Licenses/rime-ice.txt"
cp "$squirrel/Resources/LICENSE.txt" "$res/Licenses/Squirrel.txt"
cp "$squirrel/Resources/README.md" "$res/Licenses/Squirrel-credits.md"
cp 安装本地PG200模型.command "$res/"
mkdir -p "$res/Hallelujah"
cp Vendor/Hallelujah/* "$res/Hallelujah/"
python3 scripts/index-glosses.py "$res/Hallelujah/words_with_frequency_and_translation_and_ipa.sqlite3"
python3 scripts/index-continuations.py "$ice/cn_dicts/base.dict.yaml" "$res/continuations.sqlite3"
cp Resources/Info.plist "$bundle/"
cp Resources/RimeWhale.icns "$res/"
cp "$squirrel/Frameworks/librime.1.dylib" "$squirrel/Frameworks/rime-plugins/librime-octagram.dylib" "$fw/"
cp "$ice/build/rime_ice.table.bin" "$ice/build/rime_ice.prism.bin" Resources/{default.yaml,whale.schema.yaml} "$res/Rime/build/"
cp -R "$squirrel/SharedSupport/opencc" "$res/Rime/"
cp Resources/Models.json "$res/"
cp scripts/nova-lm-only.cpp scripts/build-nova.sh "$res/Licenses/"
sed 's/^  schema_id: whale$/  schema_id: whale_wanxiang/' Resources/whale.schema.yaml > "$res/Rime/build/whale_wanxiang.schema.yaml"
sed '/^grammar:/,$d' Resources/whale.schema.yaml > "$res/Rime/build/whale.schema.yaml"
awk -F '\t' '$1 !~ /^#/ && $2 ~ /^[a-z]+$/ {print $2}' "$ice/cn_dicts/8105.dict.yaml" | LC_ALL=C sort -u > "$res/syllables.txt"
# Only high-weight Rime Ice phrases can displace an English word on a partial reading.
awk -F '\t' '$2 ~ /^[a-z]+ [a-z]+$/ && $3+0 >= 500000 {split($2,s," "); print s[1] substr(s[2],1,1)}' "$ice/cn_dicts/base.dict.yaml" | LC_ALL=C sort -u > "$res/common-shortcodes.txt"
python3 scripts/bundle.py "$bundle"
./scripts/build-native.sh
native="$PWD/build/native-b11632"
obj="$native/obj"
mkdir -p build/module-cache
clang -fobjc-arc -fmodules -fmodules-cache-path="$PWD/build/module-cache" -O2 -mmacosx-version-min=13.0 \
  -I"$native/llama.cpp-b11632/include" -I"$native/llama.cpp-b11632/ggml/include" -ISources -IVendor -framework Cocoa -framework JavaScriptCore -framework InputMethodKit -framework Carbon -framework Security -framework LocalAuthentication -lsqlite3 \
  Sources/*.m Tests/*.m "$obj/src/libllama.a" "$obj/ggml/src/libggml.a" "$obj/ggml/src/libggml-cpu.a" "$obj/ggml/src/libggml-base.a" -lc++ -framework Accelerate "$fw/librime.1.dylib" -Wl,-rpath,@executable_path/../Frameworks -o "$bundle/MacOS/RimeWhale"
settings="$bundle/Helpers/鲸输入法设置.app"
mkdir -p "$settings/Contents/MacOS" "$settings/Contents/Resources"
cp "$res/RimeWhale.icns" "$settings/Contents/Resources/"
cp Resources/SettingsInfo.plist "$settings/Contents/Info.plist"
clang -fobjc-arc -O2 -mmacosx-version-min=13.0 -framework Cocoa Resources/SettingsLauncher.m -o "$settings/Contents/MacOS/RimeWhaleSettings"
codesign --force --sign - "$settings"
codesign --force --sign - "$fw/librime.1.dylib" "$fw/librime-octagram.dylib"
sdk=$(xcrun --sdk macosx --show-sdk-path)
apple_runtime="$fw/libRWAppleRuntime.dylib"
if [[ -d "$sdk/System/Library/Frameworks/FoundationModels.framework" ]]; then
    arch=$(uname -m)
    xcrun swiftc -O -swift-version 5 -parse-as-library -emit-library -module-name RWAppleRuntime \
        -module-cache-path "$PWD/build/module-cache/apple" -target "${arch}-apple-macosx26.0" \
        -Xlinker -install_name -Xlinker @rpath/libRWAppleRuntime.dylib Sources/AppleRuntime.swift -o "$apple_runtime"
    codesign --force --sign - "$apple_runtime"
elif [[ -f "$apple_runtime" ]]; then
    unlink "$apple_runtime"
fi
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
target="$PWD/build/RimeWhale.app"
if [[ -d "$target" ]]; then mv "$target" "$stage/previous.app"; fi
if ! mv "$app" "$target"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$target"; fi
    exit 1
fi
echo "$target"
if [[ "${1:-}" != "--build-only" ]]; then
    ./安装鲸输入法.command --from-build
fi

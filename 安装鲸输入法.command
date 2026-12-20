#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--from-build" && "$1" != "--from-archive" ) ]]; then
    echo "Usage: $0 [--from-build | --from-archive]" >&2
    exit 2
fi
app="$PWD/RimeWhale.app"
if [[ "${1:-}" == "--from-build" ]]; then
    app="$PWD/build/RimeWhale.app"
elif [[ "${1:-}" != "--from-archive" && ! -d "$app" ]]; then
    app="$PWD/build/RimeWhale.app"
    [[ -d "$app" ]] || ./scripts/build.sh --build-only
fi
expected="local.rimewhale.inputmethod.RimeWhale"
verify() {
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist")" == "$expected" ]] &&
        codesign --verify --deep --strict "$1"
}
parent="$HOME/Library/Input Methods"
target="$parent/RimeWhale.app"
mkdir -p "$parent"
lock="$parent/.rimewhale-install.lock"
/usr/bin/shlock -p "$$" -f "$lock" || { echo "已有安装程序正在运行。"; exit 1; }
trap 'unlink "$lock"' EXIT
stage=$(mktemp -d "$parent/.rimewhale-install.XXXXXX")
trap 'rm -rf "$stage"; unlink "$lock"' EXIT
if [[ "${1:-}" == "--from-archive" ]]; then
    ditto -x -k "$PWD/InputMethod.zip" "$stage"
    app="$stage/RimeWhale.app"
fi
verify "$app" || { echo "应用标识或签名校验失败。"; exit 1; }
if [[ -e "$target" ]]; then
    verify "$target" || { echo "同名位置已有其他文件或签名不完整，安装已停止。"; exit 1; }
fi
# Also import when the same binary is already installed from the small DMG.
if [[ "${1:-}" == "--from-archive" && -d "$PWD/OfflineModels" ]]; then
    "$app/Contents/MacOS/RimeWhale" --install-models "$PWD/OfflineModels" || {
        echo "离线模型安装失败，请检查磁盘空间或重新下载完整版。"; exit 1;
    }
fi
signature() { codesign -dvvv "$1" 2>&1 | awk -F= '/^CDHash=/ {print $2}'; }
executable="$target/Contents/MacOS/RimeWhale"
previous_pids=""
refresh_labels=false
if [[ -d "$target" ]] && ! plutil -extract CFBundleName raw "$target/Contents/Resources/en.lproj/InfoPlist.strings" >/dev/null 2>&1; then
    refresh_labels=true
fi
if [[ ! -d "$target" ]] || [[ "$(signature "$app")" != "$(signature "$target")" ]]; then
    previous_pids=$(/bin/ps -ax -o pid= -o comm= | awk -v path="$executable" '{
        pid=$1
        sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
        if ($0 == path) print pid
    }')
    if [[ "$app" != "$stage/RimeWhale.app" ]]; then ditto "$app" "$stage/RimeWhale.app"; fi
    verify "$stage/RimeWhale.app"
    if [[ -d "$target" && -f "$stage/RimeWhale.app/Contents/Resources/Models.json" ]]; then
        "$stage/RimeWhale.app/Contents/MacOS/RimeWhale" --migrate-models "$target/Contents/Resources"
    fi
    backup=""
    if [[ -d "$target" ]]; then
        backups="$HOME/Library/Application Support/RimeWhale/Backups"
        mkdir -p "$backups"
        backup=$(mktemp -d "$backups/previous.XXXXXX")/RimeWhale.app
        mv "$target" "$backup"
    fi
    if ! mv "$stage/RimeWhale.app" "$target"; then
        [[ -z "$backup" ]] || mv "$backup" "$target"
        exit 1
    fi
fi
if "$executable" --register; then
    if [[ -n "$previous_pids" ]]; then
        for pid in $previous_pids; do
            if [[ "$(/bin/ps -p "$pid" -o comm=)" == "$executable" ]]; then
                kill -TERM "$pid"
            fi
        done
        for attempt in {1..25}; do
            running=false
            for pid in $previous_pids; do
                if [[ "$(/bin/ps -p "$pid" -o comm=)" == "$executable" ]]; then running=true; fi
            done
            if ! "$running"; then break; fi
            sleep 0.1
        done
        if "$running"; then
            echo "新版已安装，旧输入法进程仍在退出。" >&2
            exit 3
        fi
        /usr/bin/open -g "$target"
        "$executable" --refresh-current || echo "如未出现候选窗，请重新选择鲸输入法。" >&2
    fi
    # TextInputMenuAgent retains old InfoPlist.strings after an in-place upgrade.
    if "$refresh_labels"; then /usr/bin/pkill -TERM -u "$UID" -x TextInputMenuAgent || true; fi
    settings="$target/Contents/Helpers/鲸输入法设置.app"
    if [[ -d "$settings" ]]; then
        shortcut="$HOME/Applications/鲸输入法设置.app"
        mkdir -p "$HOME/Applications"
        if [[ ! -e "$shortcut" && ! -L "$shortcut" ]]; then
            ln -s "$settings" "$shortcut"
        elif [[ -L "$shortcut" && ! -e "$shortcut" ]]; then
            ln -sfn "$settings" "$shortcut"
        fi
    fi
    echo "鲸输入法注册完成。请在菜单栏选择「鲸输入法」并打开「设置…」。当前模型类型会显示在输入菜单和候选窗。"
else
    echo "应用已就位。请在「系统设置 → 键盘 → 文字输入 → 编辑 → ＋」搜索 RimeWhale 并添加。"
    exit 2
fi

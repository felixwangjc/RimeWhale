#!/bin/bash
set -euo pipefail
base="https://huggingface.co/IzumiThe3rd/Suzu-UER6-PG200/resolve/92cf37828600d7254b4cf91124edd8a1a5e5c4d8"
target="$HOME/Library/Application Support/RimeWhale/Models/PG200-92cf378"
model="suzu-uer6-pg200.q8_0.gguf"
mkdir -p "$target"
stage=$(mktemp -d "$target/.download.XXXXXX")
trap 'rm -rf "$stage"' EXIT
verify() {
    [[ -f "$1/pg200.gguf" && -f "$1/pg200.vocab.txt" ]] && (cd "$1" && shasum -a 256 -c <<'SUMS'
28782d8df7edc0b8d2bb6133a941c153a63a5f22d463411fea2aef37c7f2b67a  pg200.gguf
16a9b481d23159418c6455d76f36569a9d97d6ce1d5303f5431ce0c621e4fc7c  pg200.vocab.txt
SUMS
)
}
if ! verify "$target"; then
    if [[ $# == 2 && "$1" == "--from-directory" ]]; then
        cp "$2/pg200.gguf" "$2/pg200.vocab.txt" "$stage/"
    elif [[ $# == 0 ]]; then
        curl -fLsS --retry 2 "$base/$model" -o "$stage/pg200.gguf"
        curl -fLsS --retry 2 "$base/$model.vocab.txt" -o "$stage/pg200.vocab.txt"
    else
        exit 2
    fi
    verify "$stage"
    mv -f "$stage/pg200.vocab.txt" "$target/"
    mv -f "$stage/pg200.gguf" "$target/"
fi
echo "PG200 已就绪，可在鲸输入法的「本地模型…」中选择。"

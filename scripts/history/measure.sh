#!/bin/bash
# 使用例: bash scripts/history/measure.sh 5
# 開閉を同じプロセスで反復比較する場合: bash scripts/history/measure.sh 5 motion [比較先のworktree]
# 履歴に記録しないページのタイトルを100ms間隔で変更: bash scripts/history/measure.sh 6 titles
# 同一の計測コードを比較先の Release オブジェクトにリンクする。
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "${3:-$root}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swift build -c release --product Arch
bin="$(swift build -c release --show-bin-path)"
grep -v '/Arch.build/' "$bin/Arch.product/Objects.LinkFileList" > "$tmp/objects"
swiftc -O -parse-as-library -target "$(uname -m)-apple-macosx15.0" \
  -I "$bin/Modules" -I "$bin/ArchObjCBridge.build" "$root/scripts/history/Measure.swift" \
  @"$tmp/objects" -o "$tmp/measure"
if [[ "${2:-}" == motion || "${2:-}" == titles ]]; then
  echo "条件 方向 準備済み 初動ms 終端ms 位置更新最大間隔ms 表示通知最大間隔ms 履歴変更ms 最大移動量pt 最終位置pt"
  "$tmp/measure" 2000 1600 "$2" "${1:-5}"
  exit
fi
for delay in 1600 100; do
  echo "表示まで ${delay}ms"
  for ((i=0;i<${1:-5};i++)); do
    "$tmp/measure" 2000 "$delay"
  done
done
"$tmp/measure" 2000 1600 scroll
"$tmp/measure" 2000 1600 pressure

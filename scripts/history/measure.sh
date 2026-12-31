#!/bin/bash
# 使用例: bash scripts/history/measure.sh 5
# 本番の履歴を使わず、毎回別プロセスで最初の一回のみ計測する。
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swift build -c release --product Arch
bin="$(swift build -c release --show-bin-path)"
grep -v '/Arch.build/' "$bin/Arch.product/Objects.LinkFileList" > "$tmp/objects"
swiftc -O -parse-as-library -target "$(uname -m)-apple-macosx15.0" \
  -I "$bin/Modules" -I "$bin/ArchObjCBridge.build" scripts/history/Measure.swift \
  @"$tmp/objects" -o "$tmp/measure"
for delay in 1600 100; do
  echo "表示まで ${delay}ms"
  for ((i=0;i<${1:-5};i++)); do
    "$tmp/measure" 2000 "$delay"
  done
done
"$tmp/measure" 2000 1600 scroll
"$tmp/measure" 2000 1600 pressure

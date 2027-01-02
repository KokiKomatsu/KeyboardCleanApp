#!/bin/bash
# アプリとE2Eランナーをビルドし、実物のアプリを外から操作して確かめる。
# 使い方: scripts/e2e.sh [--via-open] [--app アプリのパス] [シナリオ名...]
# 実行中は、このMacのキーボードとトラックパッドも止まる（1シナリオにつき最長45秒）。
set -euo pipefail
cd "$(dirname "$0")/.."

build=build.noindex
mkdir -p "$build"
for scheme in KeyboardCleanApp E2E; do
    log="$build/$scheme.log"
    xcodebuild -project KeyboardCleanApp.xcodeproj -scheme "$scheme" -configuration Release \
        -derivedDataPath "$build" build > "$log" 2>&1 || {
        grep -E "error:" "$log" >&2 || tail -n 20 "$log" >&2
        exit 1
    }
done

products="$PWD/$build/Build/Products/Release"
exec "$products/E2E" --app "$products/KeyboardCleanApp.app" \
    --sparkle "$PWD/$build/SourcePackages/artifacts/sparkle/Sparkle/bin" "$@"

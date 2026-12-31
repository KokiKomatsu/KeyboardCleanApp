#!/bin/bash
# kokikomatsu.com で配布するzipを作る。Appleの公証を受けて、build.noindex/release/ に出力する。
# 使い方: scripts/release.sh
#
# 公証の認証情報は、「⌘Aあ」のものを共用する。キーチェーンにないときは、次のコマンドで保存する（アプリ用パスワードを聞かれる）。
#   xcrun notarytool store-credentials cmdaa-notary --apple-id <メールアドレス> --team-id 9J957QQG9Z
set -euo pipefail
cd "$(dirname "$0")/.."

profile=cmdaa-notary
out=build.noindex/release
app="$out/KeyboardCleanApp.app"

fail() {
    echo "$1" >&2
    exit 1
}

xcrun notarytool history --keychain-profile "$profile" > /dev/null ||
    fail "公証の認証情報を使えない。このファイルの冒頭を確認してください"

rm -rf "$out"
mkdir -p "$out"

# buildで作ったものには、手元のフォルダのパスを含むデバッグ情報が残る。archiveなら取り除かれる。
# 公証には、署名のタイムスタンプが要る
log="$out/archive.log"
xcodebuild -project KeyboardCleanApp.xcodeproj -scheme KeyboardCleanApp -configuration Release \
    -derivedDataPath build.noindex -archivePath "$out/KeyboardCleanApp.xcarchive" \
    OTHER_CODE_SIGN_FLAGS=--timestamp archive > "$log" 2>&1 || {
    grep -E "error:" "$log" >&2 || tail -n 20 "$log" >&2
    exit 1
}
ditto "$out/KeyboardCleanApp.xcarchive/Products/Applications/KeyboardCleanApp.app" "$app"
if grep -rqaF "$HOME" "$app"; then fail "アプリに手元のフォルダのパスが残っている"; fi

version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
zip="$out/KeyboardCleanApp-$version.zip"
# 拡張属性を含めると「._」で始まるファイルが混ざり、展開方法によっては署名が壊れる
pack() { ditto -c -k --norsrc --noextattr --keepParent "$app" "$zip"; }

pack
echo "公証を申請している…"
result="$out/notary.json"
xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait --output-format json > "$result"
# 却下されても終了コードが0のことがあるため、結果の文字で判断する
if [[ "$(plutil -extract status raw "$result")" != Accepted ]]; then
    xcrun notarytool log "$(plutil -extract id raw "$result")" --keychain-profile "$profile" >&2 || true
    rm "$zip"
    fail "公証に通らなかった。上の記録を確認してください"
fi

# オフラインでも開けるよう、公証の結果をアプリに付けてから、zipを作り直す
xcrun stapler staple "$app"
rm "$zip"
pack

# 利用者が受け取る状態で確かめる
check=$(mktemp -d)
trap 'rm -rf "$check"' EXIT
received="$check/KeyboardCleanApp.app"
ditto -x -k "$zip" "$check" && codesign --verify --strict "$received" && xcrun stapler validate "$received" &&
    spctl --assess --type execute --verbose "$received" || {
    rm "$zip"
    fail "できあがったzipの確認に失敗した"
}
echo "完成: $zip"

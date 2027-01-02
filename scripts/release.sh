#!/bin/bash
# kokikomatsu.com で配布するzipと、配布済みのアプリが新しい版を見つけるための更新情報を作る。
# Appleの公証を受けて、build.noindex/release/ に出力する。
# 使い方: scripts/release.sh
#
# 先に、次の3つを用意する。
#   MARKETING_VERSION        版（例: 1.2）。「beta」を含めると（例: 1.2-beta.1）、ベータ版を受け取る設定の人にだけ届く
#   CURRENT_PROJECT_VERSION  公開中の版より大きい整数。新しいかどうかは、この番号で決まる
#   ReleaseNotes/<版>.md     更新の画面に出る説明
#
# 更新の署名には、キーチェーンの「Private key for signing Sparkle updates」を使う。初めて使うときは、許可を求める画面が出る。
# この鍵をなくすと、配布済みのアプリに更新を届けられなくなる。控えは、Sparkleの generate_keys -x で書き出せる。
#
# 公証の認証情報は、「⌘Aあ」のものを共用する。キーチェーンにないときは、次のコマンドで保存する（アプリ用パスワードを聞かれる）。
#   xcrun notarytool store-credentials cmdaa-notary --apple-id <メールアドレス> --team-id 9J957QQG9Z
set -euo pipefail
cd "$(dirname "$0")/.."

profile=cmdaa-notary
out=build.noindex/release
app="$out/KeyboardCleanApp.app"
sparkle=build.noindex/SourcePackages/artifacts/sparkle/Sparkle/bin

fail() {
    echo "$1" >&2
    exit 1
}

xcrun notarytool history --keychain-profile "$profile" > /dev/null ||
    fail "公証の認証情報を使えない。このファイルの冒頭を確認してください"

rm -rf "$out"
mkdir -p "$out"

# buildで作ったものには、手元のフォルダのパスを含むデバッグ情報が残る。archiveなら取り除かれる。
# 続けて書き出すと、Sparkleの補助プログラムまで、公証に要るタイムスタンプ付きで署名される
log="$out/archive.log"
archive="$out/KeyboardCleanApp.xcarchive"
{
    xcodebuild -project KeyboardCleanApp.xcodeproj -scheme KeyboardCleanApp -configuration Release \
        -derivedDataPath build.noindex -archivePath "$archive" archive &&
        xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist scripts/export.plist -exportPath "$out"
} > "$log" 2>&1 || {
    grep -E "error:" "$log" >&2 || tail -n 20 "$log" >&2
    exit 1
}
if grep -rqaF "$HOME" "$app"; then fail "アプリに手元のフォルダのパスが残っている"; fi

info() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }
version=$(info CFBundleShortVersionString)
build=$(info CFBundleVersion)
notes="ReleaseNotes/$version.md"
[[ -s "$notes" ]] || fail "更新の画面に出す説明がない: $notes"

# 公開中の更新情報に、今回の版を足す。正式版とベータ版を、1つずつ載せておくため
updates="$out/updates"
mkdir "$updates"
feed="$updates/$(basename "$(info SUFeedURL)")"
status=$(curl -sS -o "$feed" -w "%{http_code}" "$(info SUFeedURL)")
case "$status" in
200)
    # 書き換えられていたら、それに署名してしまわないよう止める
    swift scripts/check-feed.swift "$feed" "$(info SUPublicEDKey)"
    latest=$(grep -o "<sparkle:version>[0-9]*" "$feed" | grep -o "[0-9]*$" | sort -n | tail -n 1)
    ((build > latest)) || fail "CURRENT_PROJECT_VERSION（${build}）を、公開中の $latest より大きくしてください"
    ;;
404) rm "$feed" ;;  # まだ公開していない
*) fail "公開中の更新情報を確かめられない（応答: ${status}）" ;;
esac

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
ditto -x -k "$zip" "$check" && codesign --verify --deep --strict "$received" && xcrun stapler validate "$received" &&
    spctl --assess --type execute --verbose "$received" || {
    rm "$zip"
    fail "できあがったzipの確認に失敗した"
}

cp "$zip" "$updates"
cp "$notes" "$updates/KeyboardCleanApp-$version.md"
channel=
if [[ "$version" == *beta* ]]; then channel=beta; fi
"$sparkle/generate_appcast" --maximum-versions 1 --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix https://kokikomatsu.com/files/ ${channel:+--channel "$channel"} "$updates"
mv "$feed" "$out"
rm -r "$updates"
feed="$out/$(basename "$feed")"
swift scripts/check-feed.swift "$feed" "$(info SUPublicEDKey)" "$zip" "$build"

echo "完成。サイトの次の場所に置く"
echo "  public/files/    $zip"
echo "  public/updates/  $feed"
echo "更新情報が指すzipは、サイトから消さない:"
grep -o "https://[^\"]*\.zip" "$feed" | sort -u | sed "s/^/  /"

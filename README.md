# KeyboardCleanApp

Macの電源を切らずに、キーボードとトラックパッドを拭けるアプリです。開くと入力が止まり、スペースキーを5秒長押しすると元に戻ります。

**[ダウンロード](https://kokikomatsu.com/downloads/)**（macOS 27.3以降、Appleシリコン搭載のMac）

## 使い方

1. アプリを開きます。画面の下に円形の表示が出て、3秒後に入力が止まります。止まる前に表示をクリックすると、中止できます。
2. キーボードとトラックパッドを拭きます。画面は、開いたときのまま変わりません。
3. スペースキーを5秒長押しし、チェックが出たら離します。入力が元に戻り、アプリも終了します。

音量などの上段のキー、電源ボタンの短い押下、複数指のジェスチャーも止まります。

> [!WARNING]
> 電源ボタンは長押ししないでください。Macが強制終了します。アプリからは止められません。

### 初回の許可

入力を止めるには、システム設定の「システムとアプリの保護の上書き」で許可が必要です。初めて開いたときに、手順を案内します。

触れたキーは記録しません。更新の確認とダウンロードのときだけ、kokikomatsu.comに接続します。

### スペースキーが反応しないとき

次のどれかに当てはまると、長押しをしなくても入力が元に戻ります。

- 5分間、どこにも触れなかった
- 画面がロックされた、またはMacがスリープした
- ほかのアプリで、パスワードの入力が始まった

## アップデート

週に1回、清掃中に新しい版を確認します。見つかるとダウンロードし、アプリが終わったあとに入れ替わります。

確認の間隔を変えたり、ベータ版を受け取ったりするには、入力が止まる前に、円形の表示の下にある歯車を押します。

## ビルド

Xcode 27.3以降が必要です。次のコマンドなら、開発者証明書がなくてもビルドできます。

```bash
git clone https://github.com/KokiKomatsu/KeyboardCleanApp.git
cd KeyboardCleanApp
xcodebuild -project KeyboardCleanApp.xcodeproj -scheme KeyboardCleanApp -configuration Release \
    -derivedDataPath build.noindex CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= ENABLE_HARDENED_RUNTIME=NO build
open build.noindex/Build/Products/Release/KeyboardCleanApp.app
```

ビルドし直すと、許可のやり直しが必要になることがあります。自分でビルドしたアプリは、自動では更新されません。

## ライセンス

[MIT License](LICENSE)

アップデートには [Sparkle](https://sparkle-project.org) を使っています（[ライセンス](KeyboardCleanApp/Sparkle-LICENSE.txt)）。

import AppKit

private let day: TimeInterval = 86400
/// Sparkleが、最後に確認した日時を残すキー。
private let lastCheck = "SULastCheckTime"

/// スペースの長押しで、清掃を終える。その間、表示が増えず、前面のアプリも変わらないことを確かめる。
private func finishCleaning(_ s: Stage, _ app: AppUnderTest) throws {
    let front = NSWorkspace.shared.frontmostApplication
    Input.key(space, down: true)
    try waitUntil("長押しが完了しない（出ていた文言: \(app.texts)）", within: 7) {
        app.windowCount != 1 || NSWorkspace.shared.frontmostApplication != front || app.texts.contains(release)
    }
    try expect(app.windowCount == 1, "清掃中に、ほかの画面が出た（出ていた文言: \(app.texts)）")
    try expect(NSWorkspace.shared.frontmostApplication == front, "清掃中に、前面のアプリが変わった")
    Input.key(space, down: false)
}

private let checksAutomatically = "更新を自動的に確認する"
private let interval = "アップデートのチェック間隔"
private let receivesBeta = "ベータ版のアップデートを受け取る"
private let checkNow = "アップデートを確認"
private let found = "新しいバージョンのKeyboardCleanAppが入手できます!"
private let downloaded = "新しいバージョンのKeyboardCleanAppが今すぐインストールできます!"

/// 開いて、歯車から設定を出す。
private func openSettings(_ app: AppUnderTest) throws {
    try app.launch()
    try app.waitForText(starting, within: 2)
    // 押した時点で開く。離すのを待つと、その間に入力が止まって、開けないことがある
    try app.click("設定") { try app.waitForText(checksAutomatically, within: 1.5) }
    try waitUntil("設定が前面に出ない", within: 1.5) { app.isFront }
}

/// スイッチを切り替えるか、選択肢から選ぶ。
private func change(_ app: AppUnderTest, _ label: String, to value: String) throws {
    try app.clickControl(label)
    if !["0", "1"].contains(value) {
        try app.waitForText(value, within: 2)
        try app.click(value)
    }
    try waitUntil("「\(label)」が変わらない: \((try? app.value(of: label)) ?? "なし")", within: 2) { (try? app.value(of: label)) == value }
}

private func settings(_ app: AppUnderTest) throws -> [String] {
    try [checksAutomatically, interval, receivesBeta].map(app.value)
}

/// 更新のシナリオ。アプリの複製と手元のサーバーを使い、配布中の更新情報には接続しない。
let updateScenarios = [
    Scenario(name: "settings") { s in
        let lab = try s.updateLab(), app = try s.use(lab.install())
        try lab.publish()
        try s.catcher.setFullScreen(true)
        try openSettings(app)
        try waitUntil("全画面アプリの上に、設定だけが出ていない: \(app.windowFrames)", within: 1.5) { app.windowCount == 1 }
        try expect(settings(app) == ["1", "毎週", "0"], "初期値が違う: \(settings(app))")
        s.wait(3)  // 清掃を取りやめていなければ、入力が止まっているころ
        let cursor = Input.cursor
        Input.move(by: 40)
        s.wait(0.2)
        try expect(Input.cursor.x == cursor.x + 40, "設定を開いたのに、入力が止まった")

        try change(app, interval, to: "毎月")
        try change(app, checksAutomatically, to: "0")
        try change(app, receivesBeta, to: "1")
        try app.closeWindow()
        try app.waitForExit(within: 1.5)
        try openSettings(app)
        try expect(settings(app) == ["0", "毎月", "1"], "変えた設定が残っていない: \(settings(app))")
        try app.closeWindow()
        try app.waitForExit(within: 1.5)
        try expect(lab.server.requests.isEmpty, "設定を開いただけで通信した: \(lab.server.requests)")
    },
    Scenario(name: "update") { s in
        let lab = try s.updateLab(), app = try s.use(lab.install())
        try lab.publish()
        try app.launch()
        try app.waitForText(starting, within: 2)
        s.wait(1.5)
        try expect(lab.server.requests.isEmpty, "入力が止まる前に通信した: \(lab.server.requests)")
        try app.waitForText(cleaning, within: 4)
        try finishCleaning(s, app)
        try app.waitForExit(within: 1.5)
        try expect(lab.server.requests == [UpdateLab.feed, UpdateLab.archive], "更新をダウンロードしていない: \(lab.server.requests)")
        try waitUntil("新しい版に入れ替わらない", within: 15) { app.version == UpdateLab.newVersion }
        try app.launch()
        try app.waitForText(starting, within: 2)
    },
    Scenario(name: "schedule") { s in
        let lab = try s.updateLab()
        try lab.publish(beta: true)  // 入れ替えは起こさず、確認したかだけを見る
        let cases: [(name: String, settings: [String: Any], checks: Bool)] = [
            ("初めての清掃", [:], true),
            ("毎週の設定で6日後", [lastCheck: Date(timeIntervalSinceNow: -6 * day)], false),
            ("毎週の設定で8日後", [lastCheck: Date(timeIntervalSinceNow: -8 * day)], true),
            ("自動確認がオフ", ["SUEnableAutomaticChecks": false], false),
        ]
        for (name, settings, checks) in cases {
            let app = try s.use(lab.install(settings))
            try app.launch(["-IdleLimit", "2"])
            try app.waitForExit(within: 9)
            try expect(lab.server.requests == (checks ? [UpdateLab.feed] : []), "\(name)の通信が違う: \(lab.server.requests)")
        }
    },
    Scenario(name: "tampered") { s in
        let lab = try s.updateLab()
        // 署名のあとで、中身が1バイトだけ変わった
        var app = try s.use(lab.install())
        try lab.publish()
        lab.server.files[UpdateLab.archive]![1_000_000] ^= 1
        let version = app.version
        try app.launch(["-IdleLimit", "4"])
        try app.waitForExit(within: 11)
        try expect(lab.server.requests.contains(UpdateLab.archive), "ダウンロードされず、テストが成り立っていない: \(lab.server.requests)")
        s.wait(4)
        try expect(app.version == version, "改ざんされた版に入れ替わった")

        // 更新情報のほうが書き換えられた
        app = try s.use(lab.install())
        try lab.publish()
        let feed = String(decoding: lab.server.files[UpdateLab.feed]!, as: UTF8.self)
        lab.server.files[UpdateLab.feed] = Data(feed.replacing("新しい版です", with: "偽の更新です").utf8)
        try app.launch(["-IdleLimit", "4"])
        try app.waitForExit(within: 11)
        try expect(lab.server.requests == [UpdateLab.feed], "改ざんされた更新情報に従った: \(lab.server.requests)")
    },
    Scenario(name: "offline") { s in
        let lab = try s.updateLab(), app = try s.use(lab.install())
        try lab.publish()
        lab.server.isDown = true
        try app.launch(["-IdleLimit", "2"])
        try app.waitForText(cleaning, within: 6)
        try app.waitForExit(within: 5)
        try expect(!lab.server.requests.isEmpty, "確認を試みず、テストが成り立っていない")

        // ダウンロードが終わらないうちに清掃を終えても、待たされない
        lab.server.reset()
        lab.server.stalled = [UpdateLab.archive]
        try app.launch()
        try app.waitForText(cleaning, within: 6)
        try waitUntil("失敗のあと、確認し直さない: \(lab.server.requests)", within: 5) { lab.server.requests.contains(UpdateLab.archive) }
        try finishCleaning(s, app)
        try app.waitForExit(within: 1.5)

        lab.server.reset()
        try app.launch(["-IdleLimit", "4"])
        try app.waitForExit(within: 11)
        try waitUntil("やり直しても入れ替わらない（届いた要求: \(lab.server.requests)）", within: 15) { app.version == UpdateLab.newVersion }
    },
    Scenario(name: "beta") { s in
        let lab = try s.updateLab(), app = try s.use(lab.install())
        try lab.publish(beta: true)
        try app.launch(["-IdleLimit", "2"])
        try app.waitForExit(within: 9)
        try expect(lab.server.requests == [UpdateLab.feed], "オフなのにベータ版を受け取った: \(lab.server.requests)")

        // オンにしたら、間隔が過ぎるのを待たずに受け取る
        try openSettings(app)
        try change(app, receivesBeta, to: "1")
        try app.closeWindow()
        try app.waitForExit(within: 1.5)
        try app.launch(["-IdleLimit", "4"])
        try app.waitForExit(within: 11)
        try waitUntil("オンにしてもベータ版に入れ替わらない（届いた要求: \(lab.server.requests)）", within: 15) { app.version == UpdateLab.newVersion }
    },
    Scenario(name: "manual") { s in
        let lab = try s.updateLab(), app = try s.use(lab.install())
        try lab.publish(beta: true)  // 受け取れる新しい版はない
        try openSettings(app)
        try app.click(checkNow)
        try app.waitForText("最新版を使用しています!", within: 5)
        try app.click("OK")

        try lab.publish()
        try app.click(checkNow)
        try app.waitForText(found, within: 5)
        try app.click("アップデートをインストール")
        try app.waitForText("インストールして再起動", within: 10)
        try app.click("インストールして再起動")
        try app.waitForRelaunch(within: 20)
        try app.waitForText("バージョン \(UpdateLab.newVersion)", within: 5)
        try waitUntil("開き直された設定が前面に出ない", within: 2) { app.isFront }
        s.wait(3.5)  // 清掃が始まるなら、入力が止まっているころ
        try expect(app.windowCount == 1 && app.texts.contains(checkNow), "更新しただけなのに、設定のほかの画面が出た: \(app.texts)")
        try app.closeWindow()
        try app.waitForExit(within: 1.5)
    },
    Scenario(name: "ask") { s in
        let lab = try s.updateLab()
        // 更新の画面で「自動でインストール」を外した人には、毎回尋ねる
        var app = try s.use(lab.install(["SUAutomaticallyUpdate": false]))
        try lab.publish()
        try app.launch(["-IdleLimit", "3"])
        try app.waitForText(cleaning, within: 6)
        while app.isRunning {
            try expect(app.windowCount <= 1, "放置で終わるのに、更新の画面を出した: \(app.texts)")
            s.wait(0.1)
        }
        try expect(lab.server.requests == [UpdateLab.feed], "確認しておらず、テストが成り立っていない: \(lab.server.requests)")

        let version = app.version
        try app.launch()
        try app.waitForText(cleaning, within: 6)
        try finishCleaning(s, app)
        try app.waitForText(found, within: 3)
        try expect(app.isFront, "更新の知らせが前面に出ない")
        try app.click("あとで通知")
        try app.waitForExit(within: 2)
        try expect(app.version == version, "見送ったのに入れ替わった")

        // 置き場所に書き込めず、入れ替えに管理者の許可が要る
        app = try s.use(lab.install())
        try lab.setWritable(false)
        try app.launch()
        try app.waitForText(cleaning, within: 6)
        try finishCleaning(s, app)
        try app.waitForText(downloaded, within: 3)
        try app.click("あとで通知")
        try app.waitForExit(within: 2)
    },
]

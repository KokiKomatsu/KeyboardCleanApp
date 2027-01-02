import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem

struct Scenario {
    let name: String
    let run: @MainActor (Stage) throws -> Void
}

/// シナリオが使う道具一式。
final class Stage {
    /// いま確かめているアプリ。シナリオが終わると強制終了される。
    private(set) var app: AppUnderTest
    let catcher: Catcher
    let witness: Witness
    private let makeUpdateLab: () throws -> UpdateLab
    private(set) var lab: UpdateLab?

    init(app: AppUnderTest, catcher: Catcher, witness: Witness, makeUpdateLab: @escaping () throws -> UpdateLab) {
        self.app = app
        self.catcher = catcher
        self.witness = witness
        self.makeUpdateLab = makeUpdateLab
    }

    /// 確かめるアプリを切り替える。
    @discardableResult
    func use(_ app: AppUnderTest) -> AppUnderTest {
        self.app.kill()
        self.app = app
        return app
    }

    /// 更新を確かめる場。作るのに時間がかかるため、使うシナリオがあるときだけ作る。
    func updateLab() throws -> UpdateLab {
        if let lab { return lab }
        let lab = try makeUpdateLab()
        self.lab = lab
        return lab
    }

    /// ここまでに届いた入力の記録を消す。
    func reset() {
        catcher.reset()
        witness.reset()
    }

    func wait(_ seconds: Double) { pump(for: seconds) }
}

let starting = "まもなく入力が止まります（クリックで中止）"
let cleaning = "スペース長押しで終了"
let holding = "そのまま押し続けてください"
let release = "スペースを離してください"

let a: CGKeyCode = 0, b: CGKeyCode = 11, space: CGKeyCode = 49, shift: CGKeyCode = 56

/// ほかのアプリがパスワードの入力中である状態を作る。
private func whileEnteringPassword(_ body: () throws -> Void) rethrows {
    EnableSecureEventInput()
    defer { DisableSecureEventInput() }
    try body()
}

let cleaningScenarios = [
    Scenario(name: "signature") { s in
        // Mac全体を制御できる許可を持つため、乗っ取られると影響が大きい
        try expect(s.app.resistsHijacking, "デバッガなどを取り付けられる署名になっている")
    },
    Scenario(name: "cancel") { s in
        let front = NSWorkspace.shared.frontmostApplication
        try s.app.launch()
        try s.app.waitForText(starting, within: 2)
        try expect(NSWorkspace.shared.frontmostApplication == front, "前面のアプリが変わった")
        // 押した時点で中止する。離すのを待つと、その間に入力が止まって、中止できないことがある
        try Input.click(at: s.app.hudCenter) { try s.app.waitForExit(within: 1.5) }
    },
    Scenario(name: "fullscreen") { s in
        try s.catcher.setFullScreen(true)
        try s.app.launch()
        try s.app.waitForText(starting, within: 2)
        try expect(s.app.isHUDOnScreen, "全画面アプリの上に表示が出ていない")
    },
    Scenario(name: "twice") { s in
        let front = NSWorkspace.shared.frontmostApplication
        try s.app.launch(viaOpen: true)
        s.wait(0.6)
        try s.app.launch(viaOpen: true)
        s.wait(0.6)
        try expect(s.app.processCount == 1, "2つ起動した")
        try expect(NSWorkspace.shared.frontmostApplication == front, "2回目で前面を奪った")
    },
    Scenario(name: "blocks") { s in
        let front = NSWorkspace.shared.frontmostApplication
        try s.app.launch()
        try s.app.waitForText(starting, within: 2)
        // 対照として、止まる前ならどの種類の入力も届くことを確かめる。電源ボタンとメディアキーは本当に効くため、ここでは送らない
        let shown = Date(), origin = Input.cursor
        Input.press(a)
        Input.modifier(shift, .maskShift)
        Input.palm()
        s.wait(0.3)
        let cursor = Input.cursor
        let missing = ["種別1", "種別2", "種別10:0", "種別11:0", "種別12", "種別14", "種別22", "種別29"].filter { !s.witness.seen.contains($0) }
        try expect(s.catcher.keys == [a] && missing.isEmpty && cursor.x == origin.x + 40,
                   "対照の入力が届かず、テストが成り立っていない（キー\(s.catcher.keys)、監視役に届かない\(missing)、カーソル\(cursor.x - origin.x)pt）")
        try s.app.waitForText(cleaning, within: 4)
        try expect((2.5...3.6).contains(Date().timeIntervalSince(shown)), "3秒後に止まっていない")

        // 止まっていないうちは、この先の入力を送らない
        s.reset()
        Input.press(a)
        s.wait(0.2)
        try expect(s.witness.seen.isEmpty, "入力が止まっていない")

        Input.everything()
        Input.burst(3000)
        // 入力は届いた順に処理される。最後に押したスペースが表示に出れば、それまでの分はすべて処理が済んでいる
        Input.key(space, down: true)
        try s.app.waitForText(holding, within: 3)
        try expect(s.witness.seen.isEmpty && s.catcher.keys.isEmpty, "漏れた入力が\(s.witness.seen.count)件: \(s.witness.seen.prefix(10))")
        Input.key(space, down: false)
        try expect(Input.cursor == cursor, "カーソルが動いた")
        try expect(NSWorkspace.shared.frontmostApplication == front, "前面のアプリが変わった")
        try expect(s.app.preventsDisplaySleep, "画面のスリープを止めていない")
        try s.app.waitForText(cleaning, within: 1)
    },
    Scenario(name: "idle") { s in
        try s.app.launch(["-IdleLimit", "3"])
        try s.app.waitForText(cleaning, within: 6)
        for touch in [{ Input.press(a) }, { Input.move(by: 40) }, { Input.press(a) }] {
            s.wait(2)
            touch()
        }
        try expect(s.app.isRunning, "触れているのに解除された")
        // キーが押されたままでも、自動の繰り返しは触れているとは数えない
        Input.key(a, down: true)
        try s.app.waitForExit(within: 5)
        Input.key(a, down: false)
        s.reset()
        s.wait(0.3)
        let cursor = Input.cursor
        Input.press(a)
        Input.move(by: 10)
        s.wait(0.2)
        try expect(s.catcher.keys == [a], "自動解除のあと入力が戻らない")
        try expect(Input.cursor.x == cursor.x + 10, "自動解除のあとカーソルが飛んだ（10ptの操作で\(Input.cursor.x - cursor.x)pt動いた）")
    },
    Scenario(name: "hold") { s in
        let caps = Input.capsLock
        defer { Input.capsLock = caps }
        try s.app.launch()
        try s.app.waitForText(starting, within: 2)
        Input.key(a, down: true)  // 入力が止まる前から押しているキー
        try s.app.waitForText(cleaning, within: 4)
        s.reset()
        Input.key(a, down: false)
        Input.modifier(shift, .maskShift)
        Input.capsLock = !caps  // 入力を捨てていても、本体側では切り替わる

        // 他のキーに触れるたびに、最初から数え直す
        Input.key(space, down: true)
        s.wait(0.3)
        try expect(s.app.texts.contains(holding), "他のキーに触れた直後の長押しが始まらない")
        let touches: [(String, () -> Void)] = [
            ("文字キー", { Input.press(a) }),
            ("修飾キー", { Input.modifier(shift, .maskShift) }),
            ("メディアキー", { Input.mediaKey(NX_KEYTYPE_SOUND_UP) }),
            ("電源ボタン", { Input.powerButton() }),
        ]
        for (name, touch) in touches {
            s.wait(1.2)
            try expect(s.app.remaining == 4, "残り秒数が進んでいない（残り\(String(describing: s.app.remaining))）")
            touch()
            s.wait(0.2)
            try expect(s.app.remaining == 5, "\(name)に触れても数え直していない（残り\(String(describing: s.app.remaining))）")
        }
        s.wait(3.8)  // 最後に触れてから4秒
        try expect(s.app.texts.contains(holding), "5秒たつ前に完了した")
        Input.key(space, down: false)
        s.wait(0.2)
        try expect(s.app.texts.contains(cleaning), "離しても最初の表示に戻らない")

        // 離した信号が届かなかったキーは2秒で忘れる。トラックパッドに触れても数え直さない
        Input.key(b, down: true)
        Input.key(space, down: true)
        let pressed = Date()
        s.wait(5)
        Input.palm()
        try s.app.waitForText(release, within: 4)
        let seconds = Date().timeIntervalSince(pressed)
        try expect((6.8...7.8).contains(seconds), "2秒待って5秒で完了するはずが、\(seconds)秒かかった")
        s.wait(0.3)
        Input.press(a)
        s.wait(0.2)
        try expect(s.witness.seen.isEmpty, "スペースを離す前に入力が戻った")
        Input.key(space, down: false)
        try s.app.waitForExit(within: 1.5)
        try expect(s.catcher.keys.isEmpty, "余計な入力が入った: \(s.catcher.keys)")
        try expect(Input.capsLock == caps, "Caps Lockが元に戻っていない")
        Input.press(a)
        s.wait(0.2)
        try expect(s.catcher.keys == [a], "解除のあと入力が戻らない")
    },
    Scenario(name: "secure") { s in
        // パスワードの入力中は、macOSが文字キーをアプリに見せないため、止められない
        try whileEnteringPassword {
            try s.app.launch()
            try s.app.waitForText("まだ始められません", within: 2)
            try expect(!s.app.texts.contains(starting), "パスワードの入力中なのに始まった")
        }
        // 後ろのウインドウを見られるよう、案内は動かせる
        let origin = try s.app.center(of: "まだ始められません")
        Input.drag(from: origin, by: 80)
        s.wait(0.3)
        let moved = try s.app.center(of: "まだ始められません").x - origin.x
        try expect(abs(moved - 80) <= 2, "ドラッグしても案内が動かない（80ptのはずが\(moved)pt）")
        try s.app.click("もう一度試す")
        try s.app.waitForText(starting, within: 2)
        try whileEnteringPassword { try s.app.waitForText("清掃を中断しました", within: 1) }
        try s.app.click("もう一度始める")
        try s.app.waitForText(cleaning, within: 5)
        try whileEnteringPassword { try s.app.waitForText("清掃を中断しました", within: 1) }
        s.reset()
        Input.press(a)
        s.wait(0.2)
        try expect(s.catcher.keys == [a], "中断のあと入力が戻らない")
        try s.app.click("終了")
        try s.app.waitForExit(within: 1.5)
    },
    Scenario(name: "stall") { s in
        try s.app.launch()
        try s.app.waitForText(cleaning, within: 6)
        s.reset()
        // 応答しないタップは、macOSが無効にする。その間は入力が漏れる
        s.app.freeze()
        for _ in 0..<40 where s.witness.seen.isEmpty {
            Input.press(a)
            s.wait(0.1)
        }
        try expect(!s.witness.seen.isEmpty, "固まってもタップが無効にならず、テストが成り立っていない")
        s.app.unfreeze()
        s.wait(0.3)
        s.reset()
        Input.press(a)
        s.wait(0.2)
        try expect(s.witness.seen.isEmpty, "固まったあと、入力が止まらなくなった")
    },
    Scenario(name: "crash") { s in
        try s.app.launch()
        try s.app.waitForText(cleaning, within: 6)
        s.app.kill()
        s.reset()
        s.wait(0.3)
        let cursor = Input.cursor
        Input.press(a)
        Input.move(by: 10)
        s.wait(0.2)
        try expect(s.catcher.keys == [a], "強制終了のあと入力が戻らない")
        try expect(Input.cursor.x == cursor.x + 10, "強制終了のあとカーソルが動かない")
    },
]

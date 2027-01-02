import AppKit

struct Failure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message) }
}

/// 自分宛てのイベントを処理しながら待つ。
func pump(for seconds: Double) {
    let deadline = Date(timeIntervalSinceNow: seconds)
    while Date() < deadline {
        if let event = NSApp.nextEvent(matching: .any, until: min(deadline, Date(timeIntervalSinceNow: 0.02)), inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }
}

func waitUntil(_ message: @autoclosure () -> String, within seconds: Double, _ condition: () -> Bool) throws {
    let deadline = Date(timeIntervalSinceNow: seconds)
    while !condition() {
        guard Date() < deadline else { throw Failure(message()) }
        pump(for: 0.02)
    }
}

var arguments = Array(CommandLine.arguments.dropFirst())

// 見張り役として起動されたときは、時間がきたらアプリを強制終了するだけ
if arguments.first == "--watchdog", let pid = pid_t(arguments[1]), let seconds = UInt32(arguments[2]) {
    sleep(seconds)
    kill(pid, SIGKILL)
    exit(0)
}

let scenarios = cleaningScenarios + updateScenarios
var appURL: URL?
var tools: URL?
var viaOpen = false
var names: [String] = []
while !arguments.isEmpty {
    switch arguments.removeFirst() {
    case "--app": appURL = URL(fileURLWithPath: arguments.removeFirst())
    case "--sparkle": tools = URL(fileURLWithPath: arguments.removeFirst())
    case "--via-open": viaOpen = true
    case let name: names.append(name)
    }
}
let selected = names.isEmpty ? scenarios : names.compactMap { name in scenarios.first { $0.name == name } }
guard let appURL, let tools, selected.count == max(names.count, 1) || names.isEmpty else {
    print("使い方: E2E --app アプリのパス --sparkle Sparkleのコマンドがあるフォルダ [--via-open] [\(scenarios.map(\.name).joined(separator: "|"))]...")
    exit(2)
}

NSApplication.shared.setActivationPolicy(.regular)
NSApp.finishLaunching()

if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true {
    print("画面がロックされているため、実行できない")
    exit(2)
}
// 作業の邪魔をしないよう、操作されていない時を待って始める
let anyInput = CGEventType(rawValue: ~0)!
let patience = Date(timeIntervalSinceNow: 120)
while CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) < 5 {
    guard Date() < patience else {
        print("操作が続いているため、実行を見送った")
        exit(2)
    }
    pump(for: 0.2)
}

// 配布中の更新情報に接続しないよう、自動の確認を止める。更新のシナリオは、複製したアプリで確かめる
guard let app = AppUnderTest(url: appURL, opensViaLaunchServices: viaOpen, commonArguments: ["-SUEnableAutomaticChecks", "NO"]) else {
    print("アプリがない: \(appURL.path)")
    exit(2)
}
guard let witness = Witness() else {
    print("監視役を作れない。ターミナルの「入力監視」と「アクセシビリティ」の許可を確認してください")
    exit(2)
}
let catcher = Catcher()
let stage = Stage(app: app, catcher: catcher, witness: witness) { try UpdateLab(app: appURL, tools: tools) }
Input.canType = { catcher.isFront }

let home = Input.cursor
var passed = 0
for scenario in selected {
    let began = Date()
    var problem: String?
    do {
        stage.use(app)
        try catcher.bringToFront()
        Input.warp(to: catcher.center)
        stage.wait(0.3)  // カーソルを合わせてから0.25秒は、装置による移動が無視される
        stage.reset()
        try scenario.run(stage)
        if Input.refusedToType { problem = "ランナーが前面になく、キーを送れなかった" }
    } catch let failure as Failure {
        problem = failure.message
    } catch {
        problem = "\(error)"
    }
    stage.app.kill()
    Input.reset()
    try? catcher.setFullScreen(false)
    Input.warp(to: home)
    let time = String(format: "%.1f秒", Date().timeIntervalSince(began))
    if let problem {
        print("✗ \(scenario.name): \(problem) (\(time))")
    } else {
        print("✓ \(scenario.name) (\(time))")
        passed += 1
    }
}
stage.lab?.cleanUp()
print("\(selected.count)件中\(passed)件合格")
exit(passed == selected.count ? 0 : 1)

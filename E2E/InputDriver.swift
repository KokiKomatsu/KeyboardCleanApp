import AppKit
import IOKit.hidsystem

/// 合成入力。実際の入力と同じ入口（HID）から送り、アプリのイベントタップを通す。
enum Input {
    /// 実際の入力と見分けるため、送るイベントすべてに付ける目印。
    static let mark: Int64 = 0x4B43
    /// 文字キーを送ってよいか。ランナーのウインドウが前面にないと、他のアプリへ入力してしまう。
    static var canType: () -> Bool = { false }
    /// 前面になく、送るのをやめた文字キーがあったか。
    private(set) static var refusedToType = false

    private static let source = CGEventSource(stateID: .hidSystemState)
    private static let hidSystem: io_connect_t = {
        var connection: io_connect_t = 0
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection)
        return connection
    }()
    private static var pressed: Set<CGKeyCode> = []
    private static var repeating: (code: CGKeyCode, timer: Timer)?

    static var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// 押し続けている間は、本物のキーボードと同じく、最後に押したキーの入力が繰り返し届く。
    static func key(_ code: CGKeyCode, down: Bool) {
        if down {
            guard canType() else { refusedToType = true; return }
            pressed.insert(code)
            startRepeating(code)
        } else {
            pressed.remove(code)
            if repeating?.code == code { stopRepeating() }
        }
        post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down))
    }

    static func press(_ code: CGKeyCode) {
        key(code, down: true)
        key(code, down: false)
    }

    private static func startRepeating(_ code: CGKeyCode) {
        stopRepeating()
        let timer = Timer(fire: Date(timeIntervalSinceNow: 0.3), interval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard canType() else { return }
                let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
                event?.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
                post(event)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        repeating = (code, timer)
    }

    private static func stopRepeating() {
        repeating?.timer.invalidate()
        repeating = nil
    }

    /// 修飾キーを押して離す。
    static func modifier(_ code: CGKeyCode, _ flag: CGEventFlags) {
        for flags in [flag, []] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: !flags.isEmpty)
            event?.flags = flags
            post(event)
        }
    }

    static func mediaKey(_ key: Int32) {
        system(subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data: Int(key) << 16 | 0x0A00)
        system(subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data: Int(key) << 16 | 0x0B00)
    }

    /// 電源ボタンの短い押下。
    static func powerButton() {
        system(subtype: Int16(NX_SUBTYPE_MENU), data: 0)
    }

    /// 本体のCaps Lockの状態。
    static var capsLock: Bool {
        get {
            var isOn = false
            IOHIDGetModifierLockState(hidSystem, Int32(kIOHIDCapsLockState), &isOn)
            return isOn
        }
        set { IOHIDSetModifierLockState(hidSystem, Int32(kIOHIDCapsLockState), newValue) }
    }

    /// 手のひらがトラックパッドに触れたときの入力。
    static func palm() {
        let here = cursor
        mouse(.leftMouseDown, at: here)
        mouse(.leftMouseUp, at: here)
        move(by: 40)
        scroll()
        gesture(29)
        // 実機でクリックやスワイプに伴って届いたシステム定義イベント
        for subtype: Int16 in [7, 18, 19] { system(subtype: subtype, data: 0) }
    }

    /// クリックし、カーソルを元の位置へ戻す。`body` は、押してから離すまでの間に実行する。
    static func click(at point: CGPoint, whilePressed body: () throws -> Void = {}) rethrows {
        let origin = cursor
        mouse(.mouseMoved, at: point)
        mouse(.leftMouseDown, at: point)
        defer {
            mouse(.leftMouseUp, at: point)
            pump(for: 0.1)  // メニューの項目は、カーソルの位置で選ばれる
            warp(to: origin)
        }
        try body()
    }

    /// 実際の指と同じく、ゆっくり動き始めて1ptずつ右へドラッグし、カーソルを元の位置へ戻す。
    static func drag(from start: CGPoint, by dx: Int) {
        let origin = cursor
        mouse(.leftMouseDown, at: start)
        for step in 1...dx {
            mouse(.leftMouseDragged, at: CGPoint(x: start.x + CGFloat(step), y: start.y))
            pump(for: step <= 3 ? 0.04 : 0.004)
        }
        mouse(.leftMouseUp, at: CGPoint(x: start.x + CGFloat(dx), y: start.y))
        warp(to: origin)
    }

    /// 本物の装置と同じ経路で、カーソルを右へ動かす。
    /// `CGEvent` による移動は、送った時点でカーソルが動いてしまい、止まっているかを確かめられない。目印は付けられない。
    @diagnose(DeprecatedDeclaration, as: ignored, reason: "装置と同じ相対移動を送れるAPIは、ほかにない")
    static func move(by dx: Int32) {
        var data = NXEventData()
        data.mouseMove.dx = dx
        IOHIDPostEvent(hidSystem, UInt32(NX_MOUSEMOVED), IOGPoint(x: Int16(dx), y: 0), &data,
                       UInt32(kNXEventDataVersion), 0, IOOptionBits(kIOHIDSetRelativeCursorPosition))
    }

    /// カーソルを合わせる。いまと同じ位置への移動は無視され、捨てられた移動の分が残るため、1ptずらしてから合わせる。
    static func warp(to point: CGPoint) {
        CGWarpMouseCursorPosition(CGPoint(x: point.x + 1, y: point.y))
        CGWarpMouseCursorPosition(point)
    }

    /// 種類の違う入力を1回ずつ送る。
    /// 電源ボタンや音量の信号は、止まっていなければ本当に効く。無害なキーが止まったと確かめた後にだけ呼ぶ。
    static func everything() {
        for code: CGKeyCode in [0, 36, 123, 122, 102, 104] { press(code) }  // A、return、←、F1、英数、かな
        modifier(56, .maskShift)
        modifier(57, .maskAlphaShift)
        modifier(63, .maskSecondaryFn)
        for key in [NX_KEYTYPE_SOUND_UP, NX_KEYTYPE_MUTE, NX_KEYTYPE_PLAY] { mediaKey(key) }
        powerButton()
        palm()

        let here = cursor
        mouse(.rightMouseDown, at: here, button: .right)
        mouse(.rightMouseUp, at: here, button: .right)
        mouse(.leftMouseDown, at: here)
        mouse(.leftMouseDragged, at: here)
        mouse(.leftMouseUp, at: here)
        gesture(30)
    }

    /// 両手で一気に拭いたときのように、待たずに大量に送る。
    static func burst(_ count: Int) {
        for index in 0..<count {
            switch index % 5 {
            case 0: key(0, down: true)
            case 1: key(0, down: false)
            case 2: move(by: 40)
            case 3: scroll()
            default: gesture(29)
            }
        }
    }

    /// シナリオの後始末。押したままの合成キーを離す。
    static func reset() {
        for code in pressed { key(code, down: false) }
        refusedToType = false
    }

    private static func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left) {
        post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button))
    }

    private static func scroll() {
        post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: 10, wheel2: 0, wheel3: 0))
    }

    /// 複数指のジェスチャー。公開された種別がないため、番号で送る（30は、デスクトップの切り替えなど）。
    private static func gesture(_ type: UInt32) {
        let event = CGEvent(source: source)
        event?.type = CGEventType(rawValue: type)!
        post(event)
    }

    private static func system(subtype: Int16, data: Int) {
        post(NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                context: nil, subtype: subtype, data1: data, data2: -1)?.cgEvent)
    }

    private static func post(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: mark)
        event.post(tap: .cghidEventTap)
    }
}

/// 使用中のアプリの役をするウインドウ。前面で、届いた合成キーを記録する。
final class Catcher {
    private(set) var keys: [CGKeyCode] = []
    private let window: NSWindow

    init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 260),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "E2Eテスト中"
        window.collectionBehavior = .fullScreenPrimary
        let view = KeyView()
        // 日本語入力の変換を通さず、届いたキーそのものを数える
        view.onKeyDown = { [unowned self] event in
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Input.mark { keys.append(event.keyCode) }
        }
        let label = NSTextField(labelWithString: "テスト中は入力が止まります。最長45秒で元に戻ります。")
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                                     label.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        window.contentView = view
        window.initialFirstResponder = view
        window.center()
    }

    var isFront: Bool { NSApp.isActive && window.isKeyWindow }

    /// 画面左上を原点とする、ウインドウの中央。
    var center: CGPoint {
        CGPoint(x: window.frame.midX, y: NSScreen.screens[0].frame.maxY - window.frame.midY)
    }

    func reset() { keys = [] }

    func bringToFront() throws {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try waitUntil("ランナーのウインドウを前面にできない", within: 3) { isFront }
    }

    func setFullScreen(_ on: Bool) throws {
        guard window.styleMask.contains(.fullScreen) != on else { return }
        var finished = false
        let name = on ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification
        let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { finished = true }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        window.toggleFullScreen(nil)
        try waitUntil("全画面表示を切り替えられない", within: 6) { finished }
    }

    private final class KeyView: NSView {
        var onKeyDown: (NSEvent) -> Void = { _ in }
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { onKeyDown(event) }
    }
}

/// アプリのタップより後ろで、漏れてきた合成入力を数える監視役。
final class Witness {
    private(set) var seen: [String] = []

    init?() {
        let callback: CGEventTapCallBack = { _, type, event, info in
            if let info, event.getIntegerValueField(.eventSourceUserData) == Input.mark {
                let witness = Unmanaged<Witness>.fromOpaque(info).takeUnretainedValue()
                let detail = type == .keyDown || type == .keyUp ? ":\(event.getIntegerValueField(.keyboardEventKeycode))" : ""
                witness.seen.append("種別\(type.rawValue)\(detail)")
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: .max, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }

    func reset() { seen = [] }
}

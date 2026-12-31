import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem
import Synchronization

/// キーボードとトラックパッドの入力を、どのアプリにも届く前に捨てる。
///
/// 表示の描画が遅れても入力が漏れないよう、専用のスレッドで処理する。
/// どの文字キーが押されたかは、記録も保存もしない。
nonisolated final class InputBlocker: Sendable {
    enum Signal: Equatable, Sendable {
        /// スペースの長押しを数え始めた時刻が変わった。`nil` は、数えていないことを表す。
        case hold(since: Date?)
        case spaceReleased
        /// 入力を止め続けられなくなった。
        case lost
    }

    /// 入力を止めている間だけ持つもの。CFMachPortは、どのスレッドから使ってもよい。
    private struct Running: @unchecked Sendable {
        let tap: CFMachPort
        let capsLock: Bool?
    }

    /// `keepAlive()` がこの時間呼ばれなければ、画面側が固まったとみなす。
    private static let patience: Duration = .seconds(10)

    private let onSignal: @MainActor @Sendable (Signal) -> Void
    private let running = Mutex<Running?>(nil)
    private let touchedAt = Mutex(Date.now)
    private let aliveAt = Mutex(SuspendingClock.now)
    private let hold = Mutex(SpaceHold())

    init(onSignal: @escaping @MainActor @Sendable (Signal) -> Void) {
        self.onSignal = onSignal
    }

    /// 最後にキーを新しく押すか、トラックパッドを操作した時刻。
    var lastTouch: Date { touchedAt.withLock { $0 } }

    /// 画面側が動いていることを伝える。止めている間は、1秒ごとに呼ぶ。
    func keepAlive() { aliveAt.withLock { $0 = .now } }

    /// 入力を止める。`ControlPermission` がなければ、何もせず `false` を返す。
    func start() -> Bool {
        let capsLock = CapsLock.isOn
        let callback: CGEventTapCallBack = { _, type, event, info in
            let blocker = Unmanaged<InputBlocker>.fromOpaque(info!).takeUnretainedValue()
            return blocker.shouldPass(type, event) ? Unmanaged.passUnretained(event) : nil
        }
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: .max, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        touchedAt.withLock { $0 = .now }
        keepAlive()
        running.withLock { $0 = Running(tap: tap, capsLock: capsLock) }

        // 処理中のコールバックが解放済みのメモリに触れないよう、スレッドが終わるまで `self` を保持する
        let thread = Thread { [self] in processEvents() }
        thread.name = "InputBlocker"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    /// 入力を元に戻す。何度呼んでもよい。
    func stop() {
        guard let stopped = running.withLock({ running in
            defer { running = nil }
            return running
        }) else { return }
        CGEvent.tapEnable(tap: stopped.tap, enable: false)
        CFMachPortInvalidate(stopped.tap)
        settleCursor()
        // 入力を捨てていても、Caps Lockは本体側で切り替わる
        if let capsLock = stopped.capsLock, CapsLock.isOn != capsLock { CapsLock.isOn = capsLock }
    }

    /// 捨てた移動の分は本体側に溜まっていて、次に触れたときにカーソルが飛ぶ。位置を入れ直して消す。
    /// 同じ位置への移動は無視されるため、1ptずらしてから戻す。
    private func settleCursor() {
        guard let position = CGEvent(source: nil)?.location else { return }
        CGWarpMouseCursorPosition(CGPoint(x: position.x > 0 ? position.x - 1 : position.x + 1, y: position.y))
        CGWarpMouseCursorPosition(position)
    }

    // MARK: 専用スレッドでの処理

    /// `stop()` が呼ばれるまで、届いた入力を処理し続ける。
    private func processEvents() {
        guard let tap = running.withLock({ $0?.tap }) else { return }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .defaultMode)
        while running.withLock({ $0 != nil }) {
            releaseIfAbandoned()
            keepEnabled()
            updateHold { $0.update(at: .now) }
            CFRunLoopRunInMode(.defaultMode, 0.1, false)
        }
    }

    /// 画面側が固まると、長押しでも時間切れでも終えられない。操作できないまま取り残されないよう、ここで入力を元に戻す。
    private func releaseIfAbandoned() {
        guard SuspendingClock.now - aliveAt.withLock({ $0 }) > Self.patience else { return }
        stop()
        send(.lost)
    }

    /// 処理が一時的に滞ると、macOSがタップを無効にする。
    /// その通知は次の入力と一緒に届き、待っているとその入力が漏れるため、こちらから確かめて有効に戻す。
    private func keepEnabled() {
        guard let tap = running.withLock({ $0?.tap }), !CGEvent.tapIsEnabled(tap: tap) else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        if !CGEvent.tapIsEnabled(tap: tap) { send(.lost) }
        updateHold { $0 = SpaceHold() }  // 無効だった間に押されたり離されたりしたキーは分からない
    }

    /// 長押しの判定を更新し、数え始めた時刻が変わったら知らせる。
    private func updateHold(_ change: (inout SpaceHold) -> Void) {
        let (before, after) = hold.withLock { hold in
            let before = hold.startedAt
            change(&hold)
            return (before, hold.startedAt)
        }
        if before != after { send(.hold(since: after)) }
    }

    private func shouldPass(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let now = Date.now
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            keepEnabled()
            return true
        case .keyDown, .keyUp:
            let isSpace = event.getIntegerValueField(.keyboardEventKeycode) == kVK_Space, isDown = type == .keyDown
            if isDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                updateHold { $0.handle(isSpace ? .space(isDown: true) : .momentary, at: now) }
                return false  // 押しっぱなしのキーは、触れているとは数えない
            }
            updateHold { $0.handle(isSpace ? .space(isDown: isDown) : .other(isDown: isDown), at: now) }
            if isSpace, !isDown { send(.spaceReleased) }
        case .flagsChanged:
            updateHold { $0.handle(.modifiers(anyDown: !event.flags.isDisjoint(with: Self.modifiers)), at: now) }
        case .systemDefined:
            switch Int32(NSEvent(cgEvent: event)?.subtype.rawValue ?? 0) {
            case NX_SUBTYPE_HIDPARAMETER_MODIFIED: return true  // 操作ではなく、設定の変更を各アプリに伝えるもの
            case NX_SUBTYPE_AUX_CONTROL_BUTTONS, NX_SUBTYPE_MENU, Self.capsLock: updateHold { $0.handle(.momentary, at: now) }
            default: break  // クリックやスワイプに伴うもの
            }
        default:
            break  // トラックパッドの操作は、長押し中に手のひらが触れやすいため、長押しの判定に使わない
        }
        touchedAt.withLock { $0 = now }
        return false
    }

    /// Caps Lockは、押していなくてもオンの間は立ったままなので含めない。
    private static let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]
    /// Caps Lockを押したときに届く、システム定義イベントの種類。公開された名前はない。
    private static let capsLock: Int32 = 211

    private func send(_ signal: Signal) {
        DispatchQueue.main.async { self.onSignal(signal) }
    }
}

private extension CGEventType {
    /// メディアキーや電源ボタンなど。
    nonisolated static let systemDefined = CGEventType(rawValue: UInt32(NX_SYSDEFINED))!
}

private nonisolated enum CapsLock {
    static var isOn: Bool? {
        get {
            withHIDSystem { connection in
                var isOn = false
                return IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &isOn) == KERN_SUCCESS ? isOn : nil
            }
        }
        set {
            guard let newValue else { return }
            _ = withHIDSystem { IOHIDSetModifierLockState($0, Int32(kIOHIDCapsLockState), newValue) }
        }
    }

    private static func withHIDSystem<Result>(_ body: (io_connect_t) -> Result?) -> Result? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection) == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(connection) }
        return body(connection)
    }
}

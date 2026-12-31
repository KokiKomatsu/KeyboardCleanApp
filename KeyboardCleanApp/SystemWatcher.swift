import AppKit
import Carbon.HIToolbox

/// 清掃を続けられなくなる出来事を見張る。
final class SystemWatcher: NSObject {
    enum Event {
        /// 画面のロック、スリープ、ユーザーの切り替え。
        case interrupted
        /// ほかのアプリでパスワードの入力が始まった。
        case secureInputBegan
    }

    /// ほかのアプリがパスワードの入力中か。その間、文字キーの入力はイベントタップに届かず、止められない。
    static var isSecureInputActive: Bool { IsSecureEventInputEnabled() }

    private let onEvent: (Event) -> Void
    private var timer: Timer?

    init(onEvent: @escaping (Event) -> Void) {
        self.onEvent = onEvent
    }

    func start() {
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(interrupted), name: name, object: nil)
        }
        // 前面にないアプリへの分散通知は保留されるため、すぐに受け取る指定が要る
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(interrupted),
                                                            name: Notification.Name("com.apple.screenIsLocked"), object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        timer = .scheduledTimer(timeInterval: 0.25, target: self, selector: #selector(checkSecureInput), userInfo: nil, repeats: true)
    }

    /// 何度呼んでもよい。
    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        timer?.invalidate()
        timer = nil
    }

    @objc private func interrupted() {
        onEvent(.interrupted)
    }

    /// 始まりを知らせる通知はないため、定期的に確かめる。
    @objc private func checkSecureInput() {
        if Self.isSecureInputActive { onEvent(.secureInputBegan) }
    }
}

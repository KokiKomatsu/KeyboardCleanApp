import AppKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var session: CleaningSession?
    private var panel: OverlayPanel?
    private var lockWatcher: SystemWatcher?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // どこにも触れないまま、この秒数が過ぎたら自動で終える。起動時の引数 `-IdleLimit 秒数` で変えられる
        UserDefaults.standard.register(defaults: ["IdleLimit": 300])
        begin()
    }

    /// 始められるかを確かめて、清掃か案内を出す。
    private func begin() {
        lockWatcher?.stop()
        if !ControlPermission.isGranted {
            notify(.permission)
        } else if SystemWatcher.isSecureInputActive {
            notify(.secureInputAtStart)
        } else {
            clean()
        }
    }

    private func clean() {
        let session = CleaningSession(idleLimit: UserDefaults.standard.double(forKey: "IdleLimit")) { [unowned self] reason in
            switch reason {
            case .finished, .cancelled, .idle, .interrupted: NSApp.terminate(nil)
            case .secureInput:
                notify(.secureInputDuringCleaning)
                quitWhenLocked()
            case .blockerFailedAtStart: notify(.blockerFailedAtStart)
            case .blockerFailedDuringCleaning: notify(.blockerFailedDuringCleaning)
            }
        }
        self.session = session
        let hud = HUDPanel(session: session)
        replacePanel(with: hud)
        hud.show()
        session.start()
    }

    private func notify(_ kind: NoticePanel.Kind) {
        let notice = NoticePanel(kind: kind, onContinue: { [unowned self] in begin() }, onClose: { NSApp.terminate(nil) })
        replacePanel(with: notice)
        notice.show()
    }

    /// 画面がロックされるときも、ロックの知らせより先に、パスワードの入力が始まったと分かることがある。
    /// ロックだったと分かったら、案内を残さずに終える。
    private func quitWhenLocked() {
        lockWatcher = SystemWatcher { if $0 == .interrupted { NSApp.terminate(nil) } }
        lockWatcher?.start()
    }

    private func replacePanel(with newPanel: OverlayPanel) {
        panel?.orderOut(nil)
        panel = newPanel
    }

    func applicationWillTerminate(_ notification: Notification) {
        session?.stop()
    }

    /// 起動中にもう一度開かれると、このアプリが前面になる。画面を保つため、使っていたアプリへ返す。
    func applicationDidBecomeActive(_ notification: Notification) {
        guard let owner = NSWorkspace.shared.menuBarOwningApplication, owner != .current else { return }
        NSApp.yieldActivation(to: owner)
        owner.activate(from: .current)
    }
}

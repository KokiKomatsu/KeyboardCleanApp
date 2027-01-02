import AppKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var session: CleaningSession?
    private var panel: OverlayPanel?
    private var settings: SettingsWindow?
    private var lockWatcher: SystemWatcher?
    private let updater = AppUpdater.isAvailable ? AppUpdater() : nil

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // どこにも触れないまま、この秒数が過ぎたら自動で終える。起動時の引数 `-IdleLimit 秒数` で変えられる
        UserDefaults.standard.register(defaults: ["IdleLimit": 300])
        NSApp.mainMenu = Self.makeMenu()
        updater?.onClose = { [unowned self] in quitIfNothingIsOpen() }
        if let updater, updater.takeRelaunch() {
            openSettings(updater)  // 更新しただけなので、清掃は始めず、新しいバージョンを見せる
        } else {
            begin()
        }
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
        let session = CleaningSession(idleLimit: UserDefaults.standard.double(forKey: "IdleLimit"),
                                      onBegin: { [updater] in updater?.startSchedule() }) { [unowned self] reason in
            switch reason {
            case .finished: finish()
            case .cancelled, .idle, .interrupted: NSApp.terminate(nil)
            case .settings: if let updater { openSettings(updater) }
            case .secureInput:
                notify(.secureInputDuringCleaning)
                quitWhenLocked()
            case .blockerFailedAtStart: notify(.blockerFailedAtStart)
            case .blockerFailedDuringCleaning: notify(.blockerFailedDuringCleaning)
            }
        }
        self.session = session
        let hud = HUDPanel(session: session, hasSettings: updater != nil)
        replacePanel(with: hud)
        hud.show()
        session.start()
    }

    private func finish() {
        replacePanel(with: nil)
        // 清掃中に出せなかった更新の知らせは、本人がそばにいる、このときに出す
        if let updater, updater.hasHiddenUpdate { updater.check() }
        quitIfNothingIsOpen()
    }

    private func openSettings(_ updater: AppUpdater) {
        replacePanel(with: nil)
        let window = SettingsWindow(updater: updater)
        window.delegate = self
        settings = window
        window.show()
    }

    func windowWillClose(_ notification: Notification) {
        settings = nil
        quitIfNothingIsOpen()
    }

    private func quitIfNothingIsOpen() {
        if settings == nil, updater?.isPresenting != true { NSApp.terminate(nil) }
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

    private func replacePanel(with newPanel: OverlayPanel?) {
        panel?.orderOut(nil)
        panel = newPanel
    }

    func applicationWillTerminate(_ notification: Notification) {
        session?.stop()
        updater?.prepareToQuit()
    }

    /// メニューバーには出ないが、設定や更新の画面で⌘Wと⌘Qを使えるようにする。
    private static func makeMenu() -> NSMenu {
        let commands = NSMenu()
        commands.addItem(withTitle: "閉じる", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        commands.addItem(withTitle: "KeyboardCleanAppを終了", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        let menu = NSMenu()
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = commands
        return menu
    }

    /// 清掃の表示や案内が出ているときにもう一度開かれると、このアプリが前面になる。画面を保つため、使っていたアプリへ返す。
    func applicationDidBecomeActive(_ notification: Notification) {
        guard panel != nil, let owner = NSWorkspace.shared.menuBarOwningApplication, owner != .current else { return }
        NSApp.yieldActivation(to: owner)
        owner.activate(from: .current)
    }
}

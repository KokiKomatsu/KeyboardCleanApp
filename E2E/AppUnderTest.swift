import AppKit
import IOKit.pwr_mgt

/// 確かめる対象のアプリ。起動と終了、画面に出ている内容の読み取りを受け持つ。
final class AppUnderTest {
    /// 入力が止まったまま残らないよう、起動からこの秒数でアプリを強制終了する。
    static let timeLimit = 45

    private let url: URL
    private let executable: URL
    private let opensViaLaunchServices: Bool
    private let commonArguments: [String]
    private var pid: pid_t?
    private var watchdog: Process?

    /// - Parameter commonArguments: 起動するたびに渡す引数。
    init?(url: URL, opensViaLaunchServices: Bool, commonArguments: [String] = []) {
        guard let executable = Bundle(url: url)?.executableURL else { return nil }
        self.url = url
        self.executable = executable
        self.opensViaLaunchServices = opensViaLaunchServices
        self.commonArguments = commonArguments
    }

    /// 直接起動すると、ターミナルのアクセシビリティの許可を引き継ぐ。`open` で開くと、アプリ自身の許可が要る。
    func launch(_ arguments: [String] = [], viaOpen: Bool? = nil) throws {
        let arguments = commonArguments + arguments
        if viaOpen ?? opensViaLaunchServices {
            let open = try Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: [url.path, "--args"] + arguments)
            open.waitUntilExit()
            try expect(open.terminationStatus == 0, "openが失敗した（終了コード\(open.terminationStatus)）")
            try waitUntil("アプリが起動しない", within: 10) { !running.isEmpty }
            pid = running.first
        } else {
            pid = try Process.run(executable, arguments: arguments).processIdentifier
        }
        try startWatchdog()
    }

    /// アプリが自分で開き直すのを待ち、そのあとは新しいほうを確かめる。
    func waitForRelaunch(within seconds: Double) throws {
        let old = pid
        try waitUntil("\(seconds)秒以内に開き直されない（出ていた文言: \(texts)）", within: seconds) { running.contains { $0 != old } }
        pid = running.first { $0 != old }
        try startWatchdog()
    }

    private func startWatchdog() throws {
        watchdog?.terminate()
        // ランナーが落ちても働くよう、別プロセスに見張らせる
        if let pid { watchdog = try Process.run(Bundle.main.executableURL!, arguments: ["--watchdog", "\(pid)", "\(Self.timeLimit)"]) }
    }

    func kill() {
        for pid in running { Darwin.kill(pid, SIGKILL) }
        let deadline = Date(timeIntervalSinceNow: 2)
        while isRunning, Date() < deadline { pump(for: 0.02) }
        watchdog?.terminate()
        watchdog = nil
        pid = nil
    }

    /// アプリを固まらせる。
    func freeze() {
        if let pid { Darwin.kill(pid, SIGSTOP) }
    }

    func unfreeze() {
        if let pid { Darwin.kill(pid, SIGCONT) }
    }

    var isRunning: Bool {
        guard let pid else { return false }
        return Darwin.kill(pid, 0) == 0
    }

    var processCount: Int { running.count }

    var isFront: Bool { pid != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }

    /// 置かれているアプリのバージョン。起動中のものではなく、ファイルを読む。
    var version: String? {
        NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    /// 対象のアプリのプロセス。大文字と小文字だけが違うパスで起動することがあるため、パスの表記ではなくファイルで見分ける。
    private var running: [pid_t] {
        var all = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&all, Int32(all.count * MemoryLayout<pid_t>.size)))
        return all.prefix(max(count, 0)).filter { pid in
            var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            guard length > 0 else { return false }
            let candidate = URL(fileURLWithPath: String(decoding: path.prefix(Int(length)), as: UTF8.self))
            return candidate.lastPathComponent == executable.lastPathComponent && Self.fileID(candidate) == Self.fileID(executable)
        }
    }

    private static func fileID(_ url: URL) -> [UInt64]? {
        var info = stat()
        return stat(url.path, &info) == 0 ? [UInt64(info.st_dev), info.st_ino] : nil
    }

    /// macOSから見て、画面のスリープを止めているか。
    var preventsDisplaySleep: Bool {
        var result: Unmanaged<CFDictionary>?
        guard let pid, IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let assertions = result?.takeRetainedValue() as? [Int: [[String: Any]]] else { return false }
        return assertions[Int(pid)]?.contains { $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertionTypePreventUserIdleDisplaySleep } ?? false
    }

    /// 同じMacで動くほかのプログラムが、このアプリに取り付いて許可を悪用できる作りになっていないか。
    var resistsHijacking: Bool {
        var code: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [CFString: Any], let flags = info[kSecCodeInfoFlags] as? UInt32 else { return false }
        let entitlements = info[kSecCodeInfoEntitlementsDict] as? [String: Any] ?? [:]
        return SecCodeSignatureFlags(rawValue: flags).contains(.runtime) && entitlements["com.apple.security.get-task-allow"] == nil
    }

    // MARK: 画面の内容

    /// 表示中の文言。見た目ではなく、支援機能に伝わる内容を読む。
    var texts: [String] { elements.flatMap(\.texts) }

    /// 表示中の「残り7秒」の数字。
    var remaining: Int? {
        texts.lazy.compactMap { $0.wholeMatch(of: /残り(\d+)秒/) }.first.flatMap { Int($0.1) }
    }

    func waitForText(_ text: String, within seconds: Double) throws {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while true {
            let shown = texts
            if shown.contains(text) { return }
            guard Date() < deadline else { throw Failure("「\(text)」が\(seconds)秒以内に出ない（出ていた文言: \(shown)）") }
            pump(for: 0.05)
        }
    }

    func waitForExit(within seconds: Double) throws {
        try waitUntil("\(seconds)秒以内に終了しない（出ていた文言: \(texts)）", within: seconds) { !isRunning }
    }

    /// ボタンか、メニューの項目をクリックする。`body` は、押してから離すまでの間に実行する。
    func click(_ button: String, whilePressed body: () throws -> Void = {}) throws {
        let roles = [kAXButtonRole, kAXMenuItemRole]
        try click(elements.first { roles.contains($0.role ?? "") && $0.texts.contains(button) }, called: button, whilePressed: body)
    }

    private func click(_ element: Element?, called name: String, whilePressed body: () throws -> Void = {}) throws {
        guard let center = element?.center else { throw Failure("「\(name)」がない（出ていた文言: \(texts)）") }
        // 画面が開いたり閉じたりする動きの途中では、押しても効かない
        var frames = windowFrames, still = Date()
        try waitUntil("画面の動きが止まらない: \(frames)", within: 3) {
            let now = windowFrames
            if now != frames { (frames, still) = (now, Date()) }
            return Date().timeIntervalSince(still) > 0.3
        }
        try Input.click(at: center, whilePressed: body)
    }

    /// 同じ行に出ている、スイッチか選択肢の値。スイッチは「1」か「0」。
    func value(of label: String) throws -> String {
        try control(label).value(kAXValueAttribute).map { "\($0)" } ?? ""
    }

    func clickControl(_ label: String) throws {
        try click(control(label), called: label)
    }

    private func control(_ label: String) throws -> Element {
        let shown = elements
        guard let row = shown.first(where: { $0.texts.contains(label) })?.center?.y,
              let control = shown.first(where: {
                  [kAXCheckBoxRole, kAXPopUpButtonRole].contains($0.role ?? "") && abs(($0.center?.y ?? .infinity) - row) < 8
              }) else { throw Failure("「\(label)」の設定がない（出ていた文言: \(texts)）") }
        return control
    }

    /// ウインドウを、左上のボタンで閉じる。
    func closeWindow() throws {
        try click(elements.first { $0.subrole == kAXCloseButtonSubrole }, called: "閉じるボタン")
    }

    /// 文言が出ている場所の中央。
    func center(of text: String) throws -> CGPoint {
        guard let center = elements.first(where: { $0.texts.contains(text) })?.center else {
            throw Failure("「\(text)」がない（出ていた文言: \(texts)）")
        }
        return center
    }

    /// 円形の表示の中央。
    var hudCenter: CGPoint {
        get throws {
            guard let center = elements.first(where: { $0.identifier == "ring" })?.center else {
                throw Failure("円形の表示がない（出ていた文言: \(texts)）")
            }
            return center
        }
    }

    /// 表示が、いま見えているデスクトップに出ているか。
    var isHUDOnScreen: Bool { windowCount > 0 }

    var windowCount: Int { windowFrames.count }

    /// いま見えているデスクトップに出ている、ウインドウの位置と大きさ。
    var windowFrames: [CGRect] {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && pid != nil }
            .compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }
    }

    private var elements: [Element] {
        guard let pid else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        return Element(app).children(kAXWindowsAttribute).flatMap(\.tree)
    }

    private struct Element {
        let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }

        func value(_ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func children(_ name: String = kAXChildrenAttribute) -> [Element] { (value(name) as? [AXUIElement] ?? []).map(Element.init) }
        var tree: [Element] { [self] + children().flatMap(\.tree) }
        var role: String? { value(kAXRoleAttribute) as? String }
        var subrole: String? { value(kAXSubroleAttribute) as? String }
        var identifier: String? { value(kAXIdentifierAttribute) as? String }
        var texts: [String] {
            [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap { value($0) as? String }.filter { !$0.isEmpty }
        }
        var center: CGPoint? {
            guard let position = value(kAXPositionAttribute), let size = value(kAXSizeAttribute) else { return nil }
            var origin = CGPoint.zero, extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return CGPoint(x: origin.x + extent.width / 2, y: origin.y + extent.height / 2)
        }
    }
}

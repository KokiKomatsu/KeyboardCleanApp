import AppKit
import IOKit.pwr_mgt

/// 確かめる対象のアプリ。起動と終了、画面に出ている内容の読み取りを受け持つ。
final class AppUnderTest {
    /// 入力が止まったまま残らないよう、起動からこの秒数でアプリを強制終了する。
    static let timeLimit = 45

    private let url: URL
    private let executable: URL
    private let opensViaLaunchServices: Bool
    private var pid: pid_t?
    private var watchdog: Process?

    init?(url: URL, opensViaLaunchServices: Bool) {
        guard let executable = Bundle(url: url)?.executableURL else { return nil }
        self.url = url
        self.executable = executable
        self.opensViaLaunchServices = opensViaLaunchServices
    }

    /// 直接起動すると、ターミナルのアクセシビリティの許可を引き継ぐ。`open` で開くと、アプリ自身の許可が要る。
    func launch(_ arguments: [String] = [], viaOpen: Bool? = nil) throws {
        if viaOpen ?? opensViaLaunchServices {
            let open = try Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: [url.path, "--args"] + arguments)
            open.waitUntilExit()
            try expect(open.terminationStatus == 0, "openが失敗した（終了コード\(open.terminationStatus)）")
            try waitUntil("アプリが起動しない", within: 10) { !running.isEmpty }
            pid = running.first
        } else {
            pid = try Process.run(executable, arguments: arguments).processIdentifier
        }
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

    func click(_ button: String) throws {
        guard let element = elements.first(where: { $0.role == kAXButtonRole && $0.texts.contains(button) }), let center = element.center else {
            throw Failure("「\(button)」ボタンがない（出ていた文言: \(texts)）")
        }
        try Input.click(at: center)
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
    var isHUDOnScreen: Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { $0[kCGWindowOwnerPID as String] as? pid_t == pid && pid != nil }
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

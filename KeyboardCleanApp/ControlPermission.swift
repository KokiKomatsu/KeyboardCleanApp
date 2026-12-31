import AppKit
@preconcurrency import ApplicationServices

/// 入力を止めるために必要な、Mac全体を制御する許可。
/// システム設定では「システムとアプリの保護の上書き」と表示される。
enum ControlPermission {
    static var isGranted: Bool { check(asking: false) }

    /// システム設定の該当する項目を開く。
    static func openSettings() {
        // 許可を求めておくと、そこの「最近の要求」にこのアプリが出る
        _ = check(asking: true)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private static func check(asking: Bool) -> Bool {
        AXIsProcessTrustedWithOptions([
            kAXTrustedCheckOptionPrompt.takeUnretainedValue(): asking,
            // 省くと、制御するアプリを個別に選んだ許可でもtrueになる。その許可では入力を止められない
            kAXTrustedCheckOptionTargetBundleIdentifier: kAXTrustedCheckTargetAllApplications,
        ] as CFDictionary)
    }
}

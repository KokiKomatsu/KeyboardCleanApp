import AppKit
import SwiftUI

/// 更新の設定。
final class SettingsWindow: NSWindow {
    init(updater: AppUpdater) {
        let content = NSHostingView(rootView: SettingsView(updater: updater))
        super.init(contentRect: NSRect(origin: .zero, size: content.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        contentView = content
        title = "KeyboardCleanAppの設定"
        isReleasedWhenClosed = false
        // 全画面表示のアプリを使っているときも、その上に出す
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    func show() {
        center()
        // 更新のあとに開き直されたときは、ほかのアプリが前面にある。activate()では前面に出られず、その後ろに隠れてしまう
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @Bindable var updater: AppUpdater

    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    var body: some View {
        Form {
            Toggle("更新を自動的に確認する", isOn: $updater.checksAutomatically)
            Picker("アップデートのチェック間隔", selection: $updater.interval) {
                Text("毎日").tag(AppUpdater.Interval.daily)
                Text("毎週").tag(AppUpdater.Interval.weekly)
                Text("毎月").tag(AppUpdater.Interval.monthly)
            }
            .disabled(!updater.checksAutomatically)
            Toggle("ベータ版のアップデートを受け取る", isOn: $updater.receivesBeta)
            HStack {
                Button("アップデートを確認") { updater.check() }
                Spacer()
                Text("バージョン \(version)").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 440)
        .fixedSize()
    }
}

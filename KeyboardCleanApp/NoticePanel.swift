import AppKit
import SwiftUI

/// 清掃を始められない理由や、中断した理由を知らせるパネル。
final class NoticePanel: OverlayPanel {
    enum Kind {
        /// 入力を止める許可がない。許可されると、始められる表示に変わる。
        case permission
        case secureInputAtStart
        case secureInputDuringCleaning
        case blockerFailedAtStart
        case blockerFailedDuringCleaning
    }

    init(kind: Kind, onContinue: @escaping () -> Void, onClose: @escaping () -> Void) {
        weak var panel: NoticePanel?
        super.init(level: .floating, content: NoticeView(kind: kind, onContinue: onContinue, onClose: onClose, onOpenSettings: {
            ControlPermission.openSettings()
            panel?.stepAside()
        }))
        panel = self
    }

    func show() {
        let area = Self.area
        setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2))
        orderFrontRegardless()
    }

    /// 手順を見ながら設定画面を操作できるよう、画面の右端へよける。
    private func stepAside() {
        let origin = NSPoint(x: Self.area.maxX - frame.width, y: frame.minY)
        setFrame(NSRect(origin: origin, size: frame.size), display: true, animate: true)
    }
}

private struct NoticeView: View {
    let kind: NoticePanel.Kind
    let onContinue: () -> Void
    let onClose: () -> Void
    let onOpenSettings: () -> Void

    @State private var isAllowed = ControlPermission.isGranted

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(content.title).font(.headline)
            if let message = content.message { Text(message) }
            if needsPermission {
                VStack(alignment: .leading, spacing: 6) {
                    Label("「システム設定を開く」を押します。", systemImage: "1.circle")
                    Label("一覧の下の＋を押し、「最近の要求」からKeyboardCleanAppを選びます。", systemImage: "2.circle")
                    Label("「システム保護を上書き」を選び、画面に沿って許可します。「アプリを選択」では、入力を止められません。", systemImage: "3.circle")
                }
            }
            if kind == .permission {
                VStack(alignment: .leading, spacing: 6) {
                    Label("終わるときは、スペースキーを\(Int(CleaningSession.holdDuration))秒長押しします。", systemImage: "space")
                    Label("電源ボタンは長押ししないでください。Macが強制終了します。", systemImage: "power")
                }
            }
            HStack {
                Spacer()
                Button(content.close, action: onClose).buttonStyle(.glass)
                // glassProminentは、前面にないパネルでは灰色になり、押せないように見える
                Button(content.proceed, action: needsPermission ? onOpenSettings : onContinue).buttonStyle(.borderedProminent)
            }
        }
        .font(.callout)
        .labelReservedIconWidth(20)
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 420)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        // システム設定などに重なったら、どかせるようにする
        .gesture(WindowDragGesture())
        .allowsWindowActivationEvents()
        .padding(20)  // ガラスの影が切れないようにする余白
        .task {
            while needsPermission {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                isAllowed = ControlPermission.isGranted
            }
        }
    }

    private var needsPermission: Bool { kind == .permission && !isAllowed }

    private var content: (title: String, message: String?, proceed: String, close: String) {
        switch kind {
        case .permission where isAllowed:
            ("準備ができました", nil, "清掃を始める", "閉じる")
        case .permission:
            ("入力を止める許可が必要です",
             "清掃中にキーボードとトラックパッドを止めるために使います。入力した内容は記録しません。",
             "システム設定を開く", "閉じる")
        case .secureInputAtStart:
            ("まだ始められません",
             "ほかのアプリがパスワードの入力中です。この間はキー入力を止められません。入力を終えるか、入力欄を閉じてから、もう一度試してください。",
             "もう一度試す", "やめる")
        case .secureInputDuringCleaning:
            ("清掃を中断しました",
             "ほかのアプリでパスワードの入力が始まり、キー入力を止められなくなりました。キーボードとトラックパッドは元に戻っています。",
             "もう一度始める", "終了")
        case .blockerFailedAtStart:
            ("始められませんでした",
             "キーボードとトラックパッドを止められませんでした。システム設定の「システムとアプリの保護の上書き」で、KeyboardCleanAppの許可を確認してください。",
             "もう一度試す", "閉じる")
        case .blockerFailedDuringCleaning:
            ("清掃を中断しました",
             "入力を止め続けられなくなったため、キーボードとトラックパッドを元に戻しました。もう一度始められないときは、システム設定の「システムとアプリの保護の上書き」を確認してください。",
             "もう一度始める", "終了")
        }
    }
}

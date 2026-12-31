import AppKit
import SwiftUI

/// 使用中のアプリから前面を奪わずに、ほかのウインドウの上へ重ねる透明なパネル。
class OverlayPanel: NSPanel {
    init(level: NSWindow.Level, content: some View) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        // 前面にないアプリのボタンは、押せないように見える灰色になる。それを避ける
        let view = FirstClickHostingView(rootView: content.environment(\.appearsActive, true))
        setContentSize(view.fittingSize)
        view.sizingOptions = []
        contentView = view
    }

    /// パネルを出す画面のうち、Dockとメニューバーを除いた範囲。カーソルがある画面を選ぶ。
    static var area: NSRect {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? .main
        return screen?.visibleFrame ?? .zero
    }
}

/// 前面にないパネルでも、最初のクリックから反応させる。
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

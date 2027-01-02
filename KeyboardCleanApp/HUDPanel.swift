import AppKit
import SwiftUI

/// 清掃中の状態を、画面の下中央に円形で見せるパネル。
final class HUDPanel: OverlayPanel {
    private static let bottomMargin: CGFloat = 60

    init(session: CleaningSession, hasSettings: Bool) {
        super.init(level: .screenSaver, content: HUDView(session: session, hasSettings: hasSettings))
    }

    func show() {
        let area = Self.area
        setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.minY + Self.bottomMargin - HUDView.padding))
        orderFrontRegardless()
    }
}

struct HUDView: View {
    /// ガラスの影が切れないようにする余白。
    static let padding: CGFloat = 20
    /// 文言と歯車の高さ。
    private static let rowHeight: CGFloat = 32

    let session: CleaningSession
    let hasSettings: Bool

    var body: some View {
        VStack(spacing: 12) {
            TimelineView(.animation(paused: session.phase != .cleaning || session.holdStartedAt == nil)) { context in
                ring(for: face(at: context.date))
            }
            HStack(spacing: 8) {
                if showsGear { Color.clear.frame(width: Self.rowHeight) }  // 文言を輪の真下に保つ余白
                Text(message)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .frame(height: Self.rowHeight)
                    .glassEffect(.regular, in: .capsule)
                if showsGear { gear }
            }
            .frame(height: Self.rowHeight)
        }
        .contentShape(.rect)
        // 押した時点で中止する。離すのを待つと、その間に入力が止まって、中止できないことがある
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in session.cancel() })
        .frame(width: 420)  // いちばん長い文言と、その両側の歯車と余白が入る幅
        .padding(Self.padding)
    }

    /// 設定を開けるのは、入力が止まる前だけ。
    private var showsGear: Bool {
        if case .countdown = session.phase { hasSettings } else { false }
    }

    private var gear: some View {
        Button("設定", systemImage: "gearshape") { session.cancel(toOpenSettings: true) }
            .labelStyle(.iconOnly)
            .buttonStyle(PressButtonStyle())
            .frame(width: Self.rowHeight, height: Self.rowHeight)
            .glassEffect(.regular, in: .circle)
    }

    /// 輪と、その中央に出すもの。
    private enum Face {
        case countdown(Int)
        case waiting
        case holding(elapsed: TimeInterval)
        case completed
    }

    private func face(at now: Date) -> Face {
        switch session.phase {
        case .countdown(let remaining): .countdown(remaining)
        case .cleaning: session.holdStartedAt.map { .holding(elapsed: max(0, now.timeIntervalSince($0))) } ?? .waiting
        case .completed: .completed
        }
    }

    private func ring(for face: Face) -> some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.14), lineWidth: 8)
            switch face {
            case .countdown(let remaining):
                number(remaining)
            case .waiting:
                Image(systemName: "space").font(.system(size: 34, weight: .medium))
            case .holding(let elapsed):
                arc(elapsed / CleaningSession.holdDuration, .accentColor)
                number(Self.remaining(after: elapsed))
            case .completed:
                arc(1, .green)
                Image(systemName: "checkmark").font(.system(size: 38, weight: .bold)).foregroundStyle(.green)
            }
        }
        .padding(14)
        .frame(width: 120, height: 120)
        .glassEffect(.regular, in: .circle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(for: face))
        .accessibilityIdentifier("ring")
    }

    /// 12時の位置から時計回りに満ちる弧。
    private func arc(_ progress: Double, _ color: Color) -> some View {
        Circle()
            .trim(from: 0, to: progress)
            .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }

    private func number(_ value: Int) -> some View {
        Text("\(value)")
            .font(.system(size: 44, weight: .semibold, design: .rounded))
            .monospacedDigit()
    }

    private func label(for face: Face) -> String {
        switch face {
        case .countdown(let remaining): "\(remaining)"
        case .waiting: "スペースキー"
        case .holding(let elapsed): "残り\(Self.remaining(after: elapsed))秒"
        case .completed: "完了"
        }
    }

    private static func remaining(after elapsed: TimeInterval) -> Int {
        max(1, Int((CleaningSession.holdDuration - elapsed).rounded(.up)))
    }

    private var message: String {
        switch session.phase {
        case .countdown: "まもなく入力が止まります（クリックで中止）"
        case .cleaning: session.holdStartedAt == nil ? "スペース長押しで終了" : "そのまま押し続けてください"
        case .completed: "スペースを離してください"
        }
    }
}

/// 押した時点で反応するボタン。離すのを待つと、その間に入力が止まって、反応しないことがある。
private struct PressButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in configuration.trigger() })
    }
}

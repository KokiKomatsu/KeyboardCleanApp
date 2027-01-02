import Foundation
import Observation

/// 1回の清掃の流れ。いまの状態を持ち、いつ終えるかを決める。
@Observable
final class CleaningSession {
    enum Phase: Equatable {
        case countdown(Int)
        case cleaning
        /// 長押しが終わり、スペースが離されるのを待っている。
        case completed
    }

    enum EndReason {
        /// スペースの長押しで終えた。
        case finished
        /// 入力が止まる前に、表示がクリックされた。
        case cancelled
        /// 入力が止まる前に、歯車が押された。
        case settings
        /// しばらくどこにも触れていない。
        case idle
        /// 画面のロック、スリープ、ユーザーの切り替えがあった。
        case interrupted
        /// ほかのアプリでパスワードの入力が始まり、キー入力を止められなくなった。
        case secureInput
        /// 入力を止められず、始められなかった。
        case blockerFailedAtStart
        /// 入力を止め続けられなくなった。
        case blockerFailedDuringCleaning
    }

    /// 終えるために、スペースを押し続ける秒数。
    static let holdDuration: TimeInterval = 5

    private(set) var phase = Phase.countdown(3)
    /// スペースの長押しを数え始めた時刻。
    private(set) var holdStartedAt: Date?

    private let idleLimit: TimeInterval
    private let onBegin: () -> Void
    private let onEnd: (EndReason) -> Void
    @ObservationIgnored private lazy var blocker = InputBlocker { [weak self] in self?.receive($0) }
    @ObservationIgnored private lazy var watcher = SystemWatcher { [weak self] in self?.receive($0) }
    private var progress: Task<Void, Never>?
    private var completion: Task<Void, Never>?
    private var activity: (any NSObjectProtocol)?
    private var hasEnded = false

    /// - Parameters:
    ///   - idleLimit: どこにも触れないまま、この秒数が過ぎたら終える。
    ///   - onBegin: 入力が止まったときに呼ばれる。
    init(idleLimit: TimeInterval, onBegin: @escaping () -> Void, onEnd: @escaping (EndReason) -> Void) {
        self.idleLimit = idleLimit
        self.onBegin = onBegin
        self.onEnd = onEnd
    }

    func start() {
        watcher.start()
        progress = Task {
            for remaining in [3, 2, 1] {
                phase = .countdown(remaining)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            beginCleaning()
            while !Task.isCancelled {
                blocker.keepAlive()
                if Date.now.timeIntervalSince(blocker.lastTouch) > idleLimit { end(.idle) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// 入力が止まる前に取りやめる。
    func cancel(toOpenSettings: Bool = false) {
        guard case .countdown = phase else { return }
        end(toOpenSettings ? .settings : .cancelled)
    }

    /// 入力を元に戻す。何度呼んでもよい。
    func stop() {
        progress?.cancel()
        completion?.cancel()
        blocker.stop()
        watcher.stop()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func beginCleaning() {
        guard blocker.start() else { return end(.blockerFailedAtStart) }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "清掃中")
        phase = .cleaning
        onBegin()
    }

    private func receive(_ signal: InputBlocker.Signal) {
        switch (signal, phase) {
        case (.hold(let start), .cleaning): count(from: start)
        // 先に入力を戻すと、押したままのスペースが使用中のアプリに連続して入ってしまうため、離されるまで待つ
        case (.spaceReleased, .completed): end(.finished)
        case (.lost, _): end(.blockerFailedDuringCleaning)
        default: break
        }
    }

    private func receive(_ event: SystemWatcher.Event) {
        switch event {
        case .interrupted: end(.interrupted)
        case .secureInputBegan: end(.secureInput)
        }
    }

    private func count(from start: Date?) {
        holdStartedAt = start
        completion?.cancel()
        guard let start else { return }
        completion = Task {
            try? await Task.sleep(for: .seconds(Self.holdDuration - Date.now.timeIntervalSince(start)))
            if !Task.isCancelled { phase = .completed }
        }
    }

    private func end(_ reason: EndReason) {
        guard !hasEnded else { return }
        hasEnded = true
        stop()
        onEnd(reason)
    }
}

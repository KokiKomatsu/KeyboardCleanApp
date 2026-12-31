import Foundation

/// スペースだけが押され続けている時間を判定する。
nonisolated struct SpaceHold {
    enum Key {
        case space(isDown: Bool)
        case other(isDown: Bool)
        /// 修飾キーの、変化したあとの状態。
        case modifiers(anyDown: Bool)
        /// 触れたことだけが分かり、離したかどうかは分からないもの。
        case momentary
    }

    /// 数え始めた時刻。スペースだけが押されている間だけ値を持つ。
    private(set) var startedAt: Date?

    private var isSpaceDown = false
    private var otherKeysDown = 0
    private var isModifierDown = false
    private var lastOtherSignal = Date.distantPast

    mutating func handle(_ key: Key, at now: Date) {
        switch key {
        case .space(let isDown):
            isSpaceDown = isDown
        case .other(let isDown):
            // fnと組み合わせると、押したときと離したときで番号が変わることがあるため、番号ではなく数で判定する
            otherKeysDown = max(0, otherKeysDown + (isDown ? 1 : -1))
            lastOtherSignal = now
        case .modifiers(let anyDown):
            isModifierDown = anyDown
            lastOtherSignal = now
        case .momentary:
            startedAt = nil
            lastOtherSignal = now
        }
        update(at: now)
    }

    /// 時間の経過を反映する。
    mutating func update(at now: Date) {
        // 離した信号を取りこぼしても取り残されないよう、2秒間信号のないキーは離れたものとして扱う
        if now.timeIntervalSince(lastOtherSignal) >= 2 {
            otherKeysDown = 0
            isModifierDown = false
        }
        let isAlone = isSpaceDown && otherKeysDown == 0 && !isModifierDown
        startedAt = isAlone ? startedAt ?? now : nil
    }
}

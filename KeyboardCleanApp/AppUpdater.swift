import Foundation
import Observation
import Sparkle

/// 新しい版への更新。ダウンロード、検査、入れ替えはSparkleに任せ、いつ確認し、いつ画面を出すかを決める。
@Observable
final class AppUpdater: NSObject {
    /// 自動で確認する間隔。値は秒数。
    enum Interval: TimeInterval {
        case daily = 86400
        case weekly = 604_800
        case monthly = 2_592_000
    }

    /// 更新できるアプリか。自分でビルドしたアプリでは、更新情報の場所が空になっている。
    static var isAvailable: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)?.isEmpty == false
    }

    /// Sparkleが、最後に確認した日時を残すキー。
    private static let lastCheckKey = "SULastCheckTime"
    private static let receivesBetaKey = "ReceivesBetaUpdates"
    private static let relaunchDateKey = "RelaunchDate"

    /// 更新の画面が閉じたときに呼ばれる。
    @ObservationIgnored var onClose: () -> Void = {}
    /// 更新の画面を出しているか。
    @ObservationIgnored private(set) var isPresenting = false
    /// 清掃中に見つかったが、裏では入れ替えられず、まだ知らせていない更新があるか。
    @ObservationIgnored private(set) var hasHiddenUpdate = false
    /// 間隔が過ぎていなくても、次の清掃で確認し直すか。
    @ObservationIgnored private var needsRecheck = false
    @ObservationIgnored private lazy var sparkle = SPUUpdater(
        hostBundle: .main, applicationBundle: .main,
        userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: self), delegate: self)

    /// 前回の確認から決めた間隔が過ぎていれば、裏で確認を始める。新しい版には、アプリを終えたあとに入れ替わる。
    func startSchedule() {
        try? sparkle.start()
    }

    /// いま確認し、結果を画面に出す。まだ知らせていない更新があれば、それを出す。
    func check() {
        guard (try? sparkle.start()) != nil, sparkle.canCheckForUpdates else { return }
        isPresenting = true
        sparkle.checkForUpdates()
    }

    /// アプリを終えるときに呼ぶ。
    func prepareToQuit() {
        // 起動中に消すと、Sparkleがすぐに確認を繰り返すことがある
        if needsRecheck { UserDefaults.standard.removeObject(forKey: Self.lastCheckKey) }
    }

    /// 「インストールして再起動」で開き直されたところか。一度だけtrueを返す。
    func takeRelaunch() -> Bool {
        defer { UserDefaults.standard.removeObject(forKey: Self.relaunchDateKey) }
        guard let date = UserDefaults.standard.object(forKey: Self.relaunchDateKey) as? Date else { return false }
        return (0..<60).contains(Date.now.timeIntervalSince(date))
    }

    // MARK: 設定

    var checksAutomatically: Bool {
        get {
            access(keyPath: \.checksAutomatically)
            return sparkle.automaticallyChecksForUpdates
        }
        set { withMutation(keyPath: \.checksAutomatically) { sparkle.automaticallyChecksForUpdates = newValue } }
    }

    var interval: Interval {
        get {
            access(keyPath: \.interval)
            return Interval(rawValue: sparkle.updateCheckInterval) ?? .weekly
        }
        set { withMutation(keyPath: \.interval) { sparkle.updateCheckInterval = newValue.rawValue } }
    }

    var receivesBeta: Bool {
        get {
            access(keyPath: \.receivesBeta)
            return UserDefaults.standard.bool(forKey: Self.receivesBetaKey)
        }
        set {
            withMutation(keyPath: \.receivesBeta) { UserDefaults.standard.set(newValue, forKey: Self.receivesBetaKey) }
            needsRecheck = true
        }
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    /// 正式版のほかに受け取る版。
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        receivesBeta ? ["beta"] : []
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        needsRecheck = true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        // 更新がないことや、利用者が見送ったことも、エラーとして届く
        let settled: [SUError] = [.noUpdateError, .installationCanceledError, .installationAuthorizeLaterError]
        needsRecheck = error.map { error in !settled.contains { Int($0.rawValue) == (error as NSError).code } } ?? false
        hasHiddenUpdate = false
        guard isPresenting else { return }
        isPresenting = false
        onClose()
    }

    /// 起動時の引数は渡せないため、日時を残して、開き直されたアプリに伝える。
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        UserDefaults.standard.set(Date.now, forKey: Self.relaunchDateKey)
    }
}

extension AppUpdater: SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// 自動の確認は清掃中に行うため、見つかった更新をその場では出さない。
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate { hasHiddenUpdate = true }
    }
}

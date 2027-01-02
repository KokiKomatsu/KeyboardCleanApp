import CryptoKit
import Foundation
import Network

/// 更新を確かめる場。更新前と更新後のアプリと、その更新情報を一時フォルダに作り、手元のサーバーから配る。
/// 利用者の設定と本番の署名の鍵に触れないよう、アプリの識別子を変え、鍵はその場で作る。
final class UpdateLab {
    static let newVersion = "99.0"
    static let feed = "/updates.xml"
    static let archive = "/KeyboardCleanApp-\(newVersion).zip"

    private static let identifier = "local.komatsu.KeyboardCleanApp.update-test"
    private static let appName = "KeyboardCleanApp.app"

    let server: UpdateServer
    private let root: URL
    private let old: URL
    private let installed: URL

    /// - Parameter tools: Sparkleの `generate_appcast` があるフォルダ。
    init(app: URL, tools: URL) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "KeyboardCleanApp-E2E-\(getpid())")
        old = root.appending(path: "old/\(Self.appName)")
        installed = root.appending(path: "installed/\(Self.appName)")
        server = try UpdateServer()

        let key = Curve25519.Signing.PrivateKey(), keyFile = root.appending(path: "key")
        try execute("/usr/bin/ditto", app.path, old.path)
        try key.rawRepresentation.base64EncodedString().write(to: keyFile, atomically: true, encoding: .utf8)
        try Self.edit(old, [
            "CFBundleIdentifier": Self.identifier,
            "SUFeedURL": server.origin + Self.feed,
            "SUPublicEDKey": key.publicKey.rawRepresentation.base64EncodedString(),
        ])
        // 配布版と同じく、Sparkleの補助プログラムまで自分の証明書で署名する。違うと、macOSがアプリの入れ替えを止める
        let sparkle = old.appending(path: "Contents/Frameworks/Sparkle.framework")
        for item in ["XPCServices/Installer.xpc", "XPCServices/Downloader.xpc", "Autoupdate", "Updater.app"] {
            try Self.sign(sparkle.appending(path: "Versions/B/\(item)"))
        }
        try Self.sign(sparkle)
        try Self.sign(old)

        let new = root.appending(path: "new/\(Self.appName)")
        try execute("/usr/bin/ditto", old.path, new.path)
        try Self.edit(new, ["CFBundleShortVersionString": Self.newVersion, "CFBundleVersion": "99"])
        try Self.sign(new)
        for channel in ["stable", "beta"] {
            let folder = root.appending(path: channel)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try execute("/usr/bin/ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", new.path, folder.path + Self.archive)
            try "- 新しい版です。".write(to: folder.appending(path: "KeyboardCleanApp-\(Self.newVersion).md"), atomically: true, encoding: .utf8)
            try execute(tools.appending(path: "generate_appcast").path, ["--ed-key-file", keyFile.path, "--embed-release-notes",
                        "--download-url-prefix", server.origin + "/"] + (channel == "beta" ? ["--channel", "beta"] : []) + [folder.path],
                        environment: ["CFFIXED_USER_HOME": root.path])  // 作業用の複製を、利用者のキャッシュに残さない
        }
    }

    /// 更新前のアプリを、`settings` のほかは初めて使う状態で置く。
    func install(_ settings: [String: Any] = [:]) throws -> AppUnderTest {
        try? setWritable(true)
        try? FileManager.default.removeItem(at: installed)
        try execute("/usr/bin/ditto", old.path, installed.path)
        removeTraces()
        UserDefaults.standard.setPersistentDomain(settings, forName: Self.identifier)
        server.reset()
        return AppUnderTest(url: installed, opensViaLaunchServices: false)!
    }

    /// 新しい版を、正式版かベータ版として出す。
    func publish(beta: Bool = false) throws {
        let folder = root.appending(path: beta ? "beta" : "stable").path
        for path in [Self.feed, Self.archive] { server.files[path] = try Data(contentsOf: URL(fileURLWithPath: folder + path)) }
    }

    /// 置いたアプリのフォルダに、書き込めるか。書き込めないと、入れ替えに管理者の許可が要る。
    func setWritable(_ isWritable: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: isWritable ? 0o755 : 0o555],
                                              ofItemAtPath: installed.deletingLastPathComponent().path)
    }

    func cleanUp() {
        try? setWritable(true)
        try? FileManager.default.removeItem(at: root)
        removeTraces()
    }

    private func removeTraces() {
        UserDefaults.standard.removePersistentDomain(forName: Self.identifier)
        for folder in ["Caches", "HTTPStorages"] {
            try? FileManager.default.removeItem(at: .libraryDirectory.appending(path: "\(folder)/\(Self.identifier)"))
        }
    }

    private static func edit(_ app: URL, _ values: [String: String]) throws {
        let file = app.appending(path: "Contents/Info.plist")
        let info = try NSMutableDictionary(contentsOf: file, error: ())
        info.addEntries(from: values)
        try info.write(to: file)
    }

    private static func sign(_ item: URL) throws {
        try execute("/usr/bin/codesign", "--force", "--sign", "Developer ID Application", "--options", "runtime", "--timestamp=none",
                    "--preserve-metadata=entitlements", item.path)
    }
}

/// 手元のアプリにだけ配るサーバー。届いた要求を記録する。
final class UpdateServer {
    /// パスと中身。ないパスには404を返す。
    var files: [String: Data] = [:]
    /// 届いた要求に答えずに切る。
    var isDown = false
    /// 要求を受けたまま、答えないパス。
    var stalled: Set<String> = []
    private(set) var requests: [String] = []

    private let listener: NWListener
    private var connections: [NWConnection] = []

    var origin: String { "http://127.0.0.1:\(listener.port!.rawValue)" }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in MainActor.assumeIsolated { self.accept(connection) } }
        listener.start(queue: .main)
        try waitUntil("更新を配るサーバーを始められない", within: 3) { listener.state == .ready }
    }

    func reset() {
        isDown = false
        stalled = []
        requests = []
        connections.forEach { $0.cancel() }
        connections = []
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
            MainActor.assumeIsolated { self.answer(connection, String(decoding: data ?? Data(), as: UTF8.self)) }
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let path = String(request.split(separator: " ").dropFirst().first ?? "")
        requests.append(path)
        if isDown { return connection.cancel() }
        if stalled.contains(path) { return }
        let body = files[path]
        let head = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Length: \(body?.count ?? 0)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + (body ?? Data()), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in })
    }
}

/// コマンドを実行し、終わるまで待つ。
func execute(_ command: String, _ arguments: String...) throws {
    try execute(command, arguments)
}

func execute(_ command: String, _ arguments: [String], environment: [String: String] = [:]) throws {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: command)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    try expect(process.terminationStatus == 0, "\(process.executableURL!.lastPathComponent)が失敗した: \(text)")
}

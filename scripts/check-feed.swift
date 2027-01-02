// 更新情報の署名を、配布するアプリと同じ公開鍵で確かめる。zipを渡すと、そのzipが正しく載っているかも確かめる。
// 使い方: swift scripts/check-feed.swift 更新情報 公開鍵 [zip ビルド番号]
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard [3, 5].contains(arguments.count), let rawKey = Data(base64Encoded: arguments[2]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey) else { fail("引数か公開鍵が正しくない") }
let feed = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))

// 署名は、末尾のコメントに入っている。署名された範囲とコメントの間に、何も挟まれていないことも確かめる
let text = String(decoding: feed, as: UTF8.self)
guard let comment = text.firstMatch(of: #/<!-- sparkle-signatures:\nedSignature: (\S+)\nlength: (\d+)\n-->\s*$/#),
      let signature = Data(base64Encoded: String(comment.1)), let length = Int(comment.2),
      length == text.utf8.distance(from: text.startIndex, to: comment.range.lowerBound),
      key.isValidSignature(signature, for: feed.prefix(length)) else { fail("更新情報の署名が正しくない") }

if arguments.count == 5 {
    let zip = URL(fileURLWithPath: arguments[3]), build = arguments[4]
    let items = try XMLDocument(data: feed).nodes(forXPath: "//item[*[name()='sparkle:version']='\(build)']/enclosure")
    guard items.count == 1, let item = items[0] as? XMLElement,
          item.attribute(forName: "url")?.stringValue?.hasSuffix("/files/\(zip.lastPathComponent)") == true,
          let signature = item.attribute(forName: "sparkle:edSignature")?.stringValue.flatMap({ Data(base64Encoded: $0) }),
          key.isValidSignature(signature, for: try Data(contentsOf: zip)) else { fail("更新情報に、\(zip.lastPathComponent)が正しく載っていない") }
}

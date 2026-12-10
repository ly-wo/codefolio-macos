import CryptoKit
import Foundation

/// The versioned representation is shared by the publisher and client. Sign all install-relevant
/// fields in Sparkle's canonical feed representation so Sparkle can independently verify them.
package struct ReleaseManifest: Codable {
  package static let filename = "codefolio-update.json"
  package var format = 1
  package var version: String
  package var build: Int
  package var minimumSystemVersion: String
  package var appleSiliconOnly: Bool
  package var downloadURL: String
  package var size: Int
  package var archiveSignature: String
  package var signature = ""

  package init(version: String, build: Int, minimumSystemVersion: String, appleSiliconOnly: Bool,
               downloadURL: String, size: Int, archiveSignature: String) {
    self.version = version
    self.build = build
    self.minimumSystemVersion = minimumSystemVersion
    self.appleSiliconOnly = appleSiliconOnly
    self.downloadURL = downloadURL
    self.size = size
    self.archiveSignature = archiveSignature
  }

  package func signingBytes() throws -> Data {
    func dottedNumber(_ value: String) -> Bool {
      let parts = value.split(separator: ".", omittingEmptySubsequences: false)
      return (1...4).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
    }
    guard format == 1, dottedNumber(version), dottedNumber(minimumSystemVersion), build > 0, size > 0,
          let url = URLComponents(string: downloadURL), url.scheme == "https", url.host?.isEmpty == false,
          url.user == nil, url.password == nil, url.fragment == nil, url.url?.absoluteString == downloadURL,
          Data(base64Encoded: archiveSignature)?.count == 64 else { throw Failure.invalid }
    let escaped = downloadURL.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
      .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    let hardware = appleSiliconOnly ? "<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>" : ""
    return Data("""
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
      <title>Codefolio</title><item><title>Codefolio \(version)</title>
      <sparkle:version>\(build)</sparkle:version><sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>\(minimumSystemVersion)</sparkle:minimumSystemVersion>\(hardware)
      <enclosure url="\(escaped)" length="\(size)" type="application/octet-stream" sparkle:edSignature="\(archiveSignature)" />
      </item></channel></rss>
      """.utf8)
  }

  package func signedFeed(publicKey: Data) throws -> Data {
    let body = try signingBytes()
    guard let signed = Data(base64Encoded: signature),
          try Curve25519.Signing.PublicKey(rawRepresentation: publicKey).isValidSignature(signed, for: body)
    else { throw Failure.signature }
    return body + Data("<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(body.count)\n-->\n".utf8)
  }

  static func feed(from data: Data) throws -> Data {
    guard data.count <= 1_048_576,
          let encoded = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
          let key = Data(base64Encoded: encoded) else { throw Failure.invalid }
    return try JSONDecoder().decode(Self.self, from: data).signedFeed(publicKey: key)
  }

  enum Failure: LocalizedError {
    case invalid, signature
    var errorDescription: String? {
      switch self {
      case .invalid: "更新清单格式无效或版本不兼容。"
      case .signature: "更新清单签名校验失败。请检查发布文件和签名密钥。"
      }
    }
  }
}

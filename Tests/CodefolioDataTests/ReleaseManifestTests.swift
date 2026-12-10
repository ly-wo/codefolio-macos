import CryptoKit
import Foundation
import XCTest
@testable import CodefolioData

final class ReleaseManifestTests: XCTestCase {
  func testRoundTripChecksFeedSignatureIncludingPackageIdentity() throws {
    let key = Curve25519.Signing.PrivateKey()
    var info = ReleaseManifest(version: "2.8.0", build: 37, minimumSystemVersion: "14.0", appleSiliconOnly: true,
                               downloadURL: "https://updates.example/Codefolio.zip?one=1&two=2", size: 10,
                               archiveSignature: Data(repeating: 0x11, count: 64).base64EncodedString())
    let bytes = try info.signingBytes()
    info.signature = try key.signature(for: bytes).base64EncodedString()
    var loaded = try JSONDecoder().decode(ReleaseManifest.self, from: JSONEncoder().encode(info))
    let feed = try loaded.signedFeed(publicKey: key.publicKey.rawRepresentation)
    XCTAssertTrue(feed.starts(with: bytes))
    XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("one=1&amp;two=2"))
    loaded.build += 1
    XCTAssertThrowsError(try loaded.signedFeed(publicKey: key.publicKey.rawRepresentation))
    loaded = info
    loaded.downloadURL = "https://updates.example/another.zip"
    XCTAssertThrowsError(try loaded.signedFeed(publicKey: key.publicKey.rawRepresentation))
    XCTAssertThrowsError(try info.signedFeed(publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
  }

  func testReleaseAssetsPreferJSONAndRecognizeCustomLinks() throws {
    let assets = Data("""
      {"assets":[{"name":"appcast.xml","browser_download_url":"https://forge.example/17"},
                 {"name":"codefolio-update.json","browser_download_url":"https://forge.example/18"}]}
      """.utf8)
    XCTAssertEqual(try UpdateSource.releaseAsset(in: assets).url.lastPathComponent, "18")
    XCTAssertEqual(UpdateSource(provider: .custom, text: "https://cdn.example/current.json?channel=stable")?.requiresDiscovery, true)
    XCTAssertEqual(UpdateSource(provider: .custom, text: "https://cdn.example/feed")?.requiresDiscovery, false)
    let github = Data("""
      {"draft":false,"prerelease":false,"assets":[
        {"id":1,"name":"appcast.xml","size":10,"browser_download_url":"https://github.com/foo/appcast.xml"},
        {"id":2,"name":"codefolio-update.json","size":10,"browser_download_url":"https://github.com/foo/codefolio-update.json"}]}
      """.utf8)
    let manifest = try JSONDecoder().decode(GitHubUpdateRelease.Manifest.self, from: github)
    XCTAssertEqual(try manifest.appcast().name, ReleaseManifest.filename)
    XCTAssertNil(manifest.package(for: try manifest.appcast().downloadURL))
  }
}

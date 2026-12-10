@testable import CodefolioData
import Foundation
import XCTest

final class GitHubUpdateReleaseTests: XCTestCase {
  func testCredentialsAreRestrictedToTheOriginalGitHubAPIRequest() throws {
    let api = try XCTUnwrap(URL(string: "https://api.github.com/repos/owner/project/releases/assets/16"))
    let request = GitHubUpdateRelease.request(to: api, token: "fixture", accept: "application/octet-stream")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")

    let redirected = try XCTUnwrap(GitHubUpdateRelease.safeRedirect(request))
    XCTAssertNil(redirected.value(forHTTPHeaderField: "Authorization"))
    var external = request
    external.url = URL(string: "https://storage.example.com/package.zip?download=1")
    XCTAssertNil(try XCTUnwrap(GitHubUpdateRelease.safeRedirect(external)).value(forHTTPHeaderField: "Authorization"))
    external.url = URL(string: "http://storage.example.com/package.zip")
    XCTAssertNil(GitHubUpdateRelease.safeRedirect(external))
    let otherHost = GitHubUpdateRelease.request(to: URL(string: "https://api.github.com.example.com/")!,
                                                token: "fixture", accept: "application/octet-stream")
    XCTAssertNil(otherHost.value(forHTTPHeaderField: "Authorization"))
  }

  func testPrivateRepositoryRequiresGitHubDotCom() {
    XCTAssertEqual(UpdateSource(provider: .github, text: "owner/project")?.githubRepository, "owner/project")
    XCTAssertNil(UpdateSource(provider: .github, text: "https://github.example.com/owner/project")?.githubRepository)
    XCTAssertNil(UpdateSource(provider: .github, text: "https://github.com:8443/owner/project")?.githubRepository)
  }

  func testRelayServesExactFeedAndOnlyAuthorizesMatchingAssets() async throws {
    let json = Data("""
      {"draft":false,"prerelease":false,"assets":[
        {"id":16,"name":"appcast.xml","size":4,"browser_download_url":"https://github.com/owner/project/releases/download/2.7/appcast.xml"},
        {"id":17,"name":"Codefolio.zip","size":24,"browser_download_url":"https://github.com/owner/project/releases/download/2.7/Codefolio.zip"}
      ]}
      """.utf8)
    let manifest = try JSONDecoder().decode(GitHubUpdateRelease.Manifest.self, from: json)
    XCTAssertEqual(try manifest.appcast().id, 16)
    let original = Data("feed".utf8)
    let release = GitHubUpdateRelease(manifest: manifest, appcast: original,
      endpoint: URL(string: "https://api.github.com/repos/owner/project/releases")!, token: "fixture")
    let relay = try await GitHubUpdateRelay.open(release: release)
    XCTAssertEqual(relay.feedURL.host, "127.0.0.1")
    let (data, response) = try await URLSession.shared.data(from: relay.feedURL)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    XCTAssertEqual(data, original)
    XCTAssertNil(relay.authorizePackage(at: URL(string: "https://another.example/releases/Codefolio.zip")))
    let matched = try XCTUnwrap(relay.authorizePackage(at: manifest.assets.last?.downloadURL))
    XCTAssertEqual(matched.lastPathComponent, "Codefolio.zip")
    XCTAssertEqual(matched.host, "127.0.0.1")
    let unknown = relay.feedURL.deletingLastPathComponent().appending(path: "asset/18/Unknown.zip")
    let (_, missingResponse) = try await URLSession.shared.data(from: unknown)
    XCTAssertEqual((missingResponse as? HTTPURLResponse)?.statusCode, 404)
  }
}

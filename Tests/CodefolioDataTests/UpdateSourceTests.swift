@testable import CodefolioData
import Foundation
import XCTest

final class UpdateSourceTests: XCTestCase {
  func testGitHubRepositoryAndReleasePageUseLatestAppcast() throws {
    for input in ["owner/repo", "https://github.com/owner/repo.git", "https://github.com/owner/repo/releases/tag/v2.5.2"] {
      let source = try XCTUnwrap(UpdateSource(provider: .github, text: input))
      XCTAssertEqual(source.feedURL?.absoluteString, "https://github.com/owner/repo/releases/latest/download/appcast.xml")
    }
  }

  func testGitLabPreservesSubgroupsAndSelfHostedPrefixes() throws {
    let source = try XCTUnwrap(UpdateSource(provider: .gitlab,
      text: "https://git.example.com/gitlab/group/subgroup/project/-/releases/v2.5.2"))
    XCTAssertEqual(source.feedURL?.absoluteString,
      "https://git.example.com/gitlab/group/subgroup/project/-/releases/permalink/latest/downloads/appcast.xml")
  }

  func testGiteaFindsLatestReleaseThroughAPIUnderInstallationPrefix() throws {
    let source = try XCTUnwrap(UpdateSource(provider: .gitea,
      text: "https://forge.example.com/git/owner/project/releases/tag/v2.5.2"))
    XCTAssertNil(source.feedURL)
    XCTAssertEqual(source.giteaReleaseAPI?.absoluteString,
      "https://forge.example.com/git/api/v1/repos/owner/project/releases/latest")
    let metadata = Data("""
      {"assets":[{"name":"codefolio.zip","browser_download_url":"https://forge.example.com/codefolio.zip"},
                 {"name":"appcast.xml","browser_download_url":"https://forge.example.com/appcast.xml"}]}
      """.utf8)
    XCTAssertEqual(try UpdateSource.releaseAsset(in: metadata).url.absoluteString, "https://forge.example.com/appcast.xml")
  }

  func testCustomFeedKeepsItsQueryAndMigratesAsAStoredSource() throws {
    let text = "https://updates.example.com/releases/appcast.xml?channel=stable"
    let source = try XCTUnwrap(UpdateSource(provider: .custom, text: text))
    let restored = try JSONDecoder().decode(UpdateSource.self, from: JSONEncoder().encode(source))
    XCTAssertEqual(restored, source)
    XCTAssertEqual(restored.feedURL?.absoluteString, text)
  }

  func testReleaseAndFeedURLsRejectUnsafeOrInvalidAddresses() throws {
    XCTAssertNil(UpdateSource(provider: .custom, text: "http://updates.example.com/appcast.xml"))
    XCTAssertNil(UpdateSource(provider: .github, text: "https://user@github.com/owner/repo"))
    XCTAssertNil(UpdateSource(provider: .gitlab, text: "https://gitlab.com/group"))
    XCTAssertNil(UpdateSource(provider: .github, text: "https://github.com/owner/repo?token=secret"))
    XCTAssertNil(UpdateSource(provider: .gitea, text: "https://forge.example.com/owner/%2Frepo"))
    for metadata in [
      #"{"assets":[]}"#,
      #"{"assets":[{"name":"appcast.xml","browser_download_url":"http://forge.example.com/appcast.xml"}]}"#,
    ] {
      XCTAssertThrowsError(try UpdateSource.releaseAsset(in: Data(metadata.utf8)))
    }
  }
}

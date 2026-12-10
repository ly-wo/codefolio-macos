import CodefolioData
import XCTest

final class LibrarySearchTests: XCTestCase {
  func testContentSearchMatchesOnlyFragmentBodiesAndRespectsExplicitFilters() {
    var fragment = Fragment(title: "tabMatch", language: "Swift", content: "bodyMatch")
    fragment.note = "noteMatch"
    fragment.attachments = [Attachment(name: "attachmentMatch.txt", data: Data())]
    var entry = Entry(title: "titleMatch", fragments: [Fragment(content: "first"), fragment])
    entry.tags = ["tagMatch"]

    for metadata in ["tabMatch", "Swift", "noteMatch", "attachmentMatch", "titleMatch", "tagMatch"] {
      XCTAssertNil(LibrarySearch(metadata, field: .content).score(entry), metadata)
    }
    XCTAssertNotNil(LibrarySearch("BODYMATCH", field: .content).score(entry))
    let tag = LibrarySearch.filterToken(.tag, value: "tagMatch")
    XCTAssertNotNil(LibrarySearch("bodyMatch \(tag)", field: .content).score(entry))
    XCTAssertNil(LibrarySearch("noteMatch \(tag)", field: .content).score(entry))
  }

  func testLongCodeSearchPreservesCaseWordBoundariesAndUnicode() {
    let prefix = String(repeating: "let value = 0; ", count: 40)
    let entry = Entry(title: "code", fragments: [Fragment(content: prefix + "getHTTPtoken")])
    XCTAssertEqual(LibrarySearch("http", field: .content).score(entry), 4)
    XCTAssertNil(LibrarySearch("http", field: .content, ignoreCase: false).score(entry))
    XCTAssertNil(LibrarySearch("HTTP", field: .content, fuzzy: false).score(entry))
    XCTAssertEqual(LibrarySearch("*HTTP*", field: .content, fuzzy: false).score(entry), 4)
    let unicode = Entry(title: "unicode", fragments: [Fragment(content: prefix + "Cafe\u{301} 中文")])
    XCTAssertEqual(LibrarySearch("CAFÉ 中文", field: .content).score(unicode), 8)
  }

  func testFullTextCaseAndWholeWordOptionsAffectResults() {
    let entry = Entry(title: "Health check", fragments: [Fragment(language: "Shell", content: "curl --fail /ready")])
    XCTAssertNotNil(LibrarySearch("HEALTH").score(entry))
    XCTAssertNil(LibrarySearch("HEALTH", ignoreCase: false).score(entry))
    XCTAssertNotNil(LibrarySearch("curl").score(entry))
    XCTAssertNil(LibrarySearch("curl", fullText: false).score(entry))
    XCTAssertNotNil(LibrarySearch("heal").score(entry))
    XCTAssertNil(LibrarySearch("heal", fuzzy: false).score(entry))
    XCTAssertNotNil(LibrarySearch("heal*", fuzzy: false).score(entry))
    XCTAssertNotNil(LibrarySearch("\"Health check\"", fuzzy: false).score(entry))
  }

  func testCombinedFiltersFollowFolderTagAndLanguage() {
    var entry = Entry(title: "verify", fragments: [Fragment(language: "Plain text", content: "verified")])
    entry.tags = ["HTTP", "Build \"v2\""]
    let tag = LibrarySearch.filterToken(.tag, value: "Build \"v2\"")
    let folder = LibrarySearch.filterToken(.folder, value: "Projects / Release")
    let language = LibrarySearch.filterToken(.language, value: "Plain text")
    let query = LibrarySearch("ver \(tag) \(folder) \(language)")
    XCTAssertTrue(query.usesFolderFilters)
    XCTAssertNotNil(query.score(entry, folderNames: ["Projects", "Release", "Projects / Release"]))
    XCTAssertNil(query.score(entry, folderNames: ["Release"]))
    XCTAssertNotNil(LibrarySearch("in:HTTP").score(entry))
    XCTAssertNotNil(LibrarySearch("\"in:HTTP\"").score(Entry(title: "Example in:HTTP")))
    XCTAssertFalse(LibrarySearch("in:").isActive)
  }

  func testBooleanGroupingAndRelevance() throws {
    let codeHit = Entry(title: "Deploy", fragments: [Fragment(content: "health ready")])
    let titleHit = Entry(title: "Health ready", fragments: [Fragment(content: "deploy")])
    let excluded = Entry(title: "Offline health", fragments: [Fragment(content: "offline")])
    let query = LibrarySearch("(Health OR ready) NOT offline", fuzzy: false)
    XCTAssertNil(query.score(excluded))
    let titleScore = try XCTUnwrap(query.score(titleHit))
    let codeScore = try XCTUnwrap(query.score(codeHit))
    XCTAssertGreaterThan(titleScore, codeScore)
  }
}

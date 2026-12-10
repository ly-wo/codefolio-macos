import XCTest
@testable import CodefolioData

final class LibraryListingTests: XCTestCase {
  func testMatchingKeepsCanonicalUnicodeAndIndependentFields() {
    var entry = Entry(title: "ΟΔΥΣΣΕΎΣ")
    entry.tags = ["中文", "Cafe\u{301}"]
    entry.fragments = [Fragment(title: "one", language: "Swift", content: String(repeating: "ASCII_", count: 400) + "NEEDLE"),
                       Fragment(title: "two", language: "Markdown", content: "👩🏽‍💻\nKelvin — 大小写")]
    entry.fragments[1].note = "最后一项"
    let original = ([entry.title] + entry.tags + entry.fragments.flatMap { [$0.title, $0.language, $0.content, $0.note] })
      .joined(separator: "\n").lowercased()
    for query in ["", "NEedLe 中文", "needle 最后一项", "Café", "ΟΣ", "Kelvin", "👩🏽‍💻", "两个不存在",
                  "CafE 中文", "ASCII_ CYRILLIC", "e\u{301}", "👩🏽", "oneswift", "  two \n NEEDLE  "] {
      let tokens = query.lowercased().split(whereSeparator: \.isWhitespace)
      XCTAssertEqual(entry.matches(query), tokens.allSatisfy { original.contains($0) }, query)
    }
  }

  @MainActor
  func testQuickResultsMatchExistingOrderingAndMatchingRules() {
    let folder = Entry(title: "资料", kind: "folder")
    var rows = [folder]
    for index in 0..<35 {
      var entry = Entry(title: "Éditeur \(index)", folder: folder.id)
      entry.tags = ["Swift"]
      entry.fragments[0].note = "中文 hello"
      entry.modified = "2026-04-01T00:00:00.000Z"
      entry.pinned = index == 30
      entry.deleted = index == 10
      rows.append(entry)
    }
    let docs = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
    let listing = LibraryListing(docs)
    let ordered = rows.sorted { lhs, rhs in
      if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
      return lhs.id < rhs.id
    }
    for (query, restriction) in [("", ""), (" \t\n", ""), ("SWIFT 中文 E\u{301}diteur", "in:folder:\"资料\""),
                                 ("不存在", ""), ("", "in:tag:\"其他\""), ("", "in:tag:\"Swift\"")] {
      let filter = LibrarySearch(restriction)
      let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
      let expected = ordered.filter { row in
        let text = ([row.title] + row.tags + row.fragments.flatMap { [$0.title, $0.language, $0.content, $0.note] })
          .joined(separator: "\n").lowercased()
        return row.kind == "snippet" && !row.deleted && terms.allSatisfy { text.contains($0) } &&
          filter.score(row, folderNames: row.folder.flatMap { docs[$0]?.title }.map { [$0] } ?? []) != nil
      }.prefix(20).map(\.id)
      for _ in 0..<2 {
        XCTAssertEqual(listing.quickResults(for: query, filter: restriction).map(\.id), expected)
      }
    }
    XCTAssertEqual(listing.collections.map(\.id), [folder.id])
    XCTAssertEqual(listing.quickResults(for: "", filter: "").first?.id, rows[31].id)
  }

  @MainActor
  func testListingRefreshesOnTagOnlyEditTrashAndLibrarySwitch() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: identifier())
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = LibraryModel(service: identifier(), path: dir.appending(path: "first.codefoliodb"))
    var item = Entry(title: "Snippet")
    item.tags = ["原标签"]
    XCTAssertTrue(model.save(item))
    let first = model.listing
    XCTAssertEqual(first.quickResults(for: "原标签", filter: "").map(\.id), [item.id])
    XCTAssertTrue(model.updateTags(in: [item.id]) { _ in ["新标签"] })
    XCTAssertEqual(first.entries.first?.modified, model.entries.first?.modified)
    XCTAssertTrue(model.listing.quickResults(for: "原标签", filter: "").isEmpty)
    XCTAssertEqual(model.listing.quickResults(for: "新标签", filter: "").map(\.id), [item.id])
    item.deleted = true
    XCTAssertTrue(model.save(item))
    XCTAssertTrue(model.listing.quickResults(for: "", filter: "").isEmpty)

    let other = LibraryModel(service: identifier(), path: dir.appending(path: "second.codefoliodb"))
    let replacement = Entry(title: "另一资料库")
    XCTAssertTrue(other.save(replacement))
    try model.openLibrary(at: other.libraryURL)
    XCTAssertEqual(model.listing.quickResults(for: "", filter: "").map(\.id), [replacement.id])
  }
}

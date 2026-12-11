import Foundation
import XCTest
@testable import CodefolioData

final class SmartGroupRuleTests: XCTestCase {
  private func snippet() -> Entry {
    var entry = Entry(title: "Release notes", fragments: [
      Fragment(title: "Sources", language: "Swift", content: "print(\"示例\")"),
      Fragment(language: "Markdown", content: "Changelog"),
    ])
    entry.tags = ["work", "ios"]
    entry.fragments[0].note = "Keep this"
    entry.fragments[1].attachments = [Attachment(name: "Summary.PDF", data: Data())]
    entry.starred = true
    return entry
  }

  func testLegacyRuleIncludesEmptyWhitespaceAndTermsAcrossFields() throws {
    let entry = snippet()
    for legacy in ["", " \n ", "notes IOS", "keep MARKDOWN", "示例 source", "not present", "{\"mode\":42}"] {
      let rule = try XCTUnwrap(SmartGroupRule(stored: legacy))
      XCTAssertEqual(rule, .group(.all, [.condition(.keywords, .words, legacy)]))
      XCTAssertEqual(rule.matches(entry, folderNames: []), entry.matches(legacy))
      XCTAssertEqual(SmartGroupRule(stored: try rule.stored()), rule)
    }
  }

  func testTaggedWireAndNestedNegationMatchAcrossFragments() throws {
    let json = """
    {"mode":"all","children":[{"field":"language","op":"equals","value":"SWIFT"},{"mode":"any","children":[{"field":"attachment","op":"endsWith","value":".pdf"},{"field":"tag","op":"equals","value":"other"}]},{"mode":"none","children":[{"field":"pinned","op":"yes","value":""}]}]}
    """
    let rule = try XCTUnwrap(SmartGroupRule(stored: SmartGroupRule.prefix + json))
    var entry = snippet()
    XCTAssertTrue(rule.matches(entry, folderNames: []))
    XCTAssertEqual(SmartGroupRule(stored: try rule.stored()), rule)
    entry.pinned = true
    XCTAssertFalse(rule.matches(entry, folderNames: []))
    let never: SmartGroupRule = .condition(.language, .notEquals, "markdown")
    XCTAssertFalse(never.matches(entry, folderNames: []))
    XCTAssertFalse(SmartGroupRule.condition(.content, .notContains, "示例").matches(entry, folderNames: []))
  }

  func testTextCollectionsCountsFlagsAndRollingDates() throws {
    var entry = snippet()
    func match(_ f: SmartGroupRule.Field, _ o: SmartGroupRule.Op, _ s: String = "") -> Bool {
      SmartGroupRule.condition(f, o, s).matches(entry, folderNames: ["Child", "Parent"])
    }
    XCTAssertTrue(match(.folder, .equals, "PARENT"))
    XCTAssertTrue(match(.attachment, .beginsWith, "summary"))
    XCTAssertTrue(match(.fragmentTitle, .notEmpty))
    XCTAssertFalse(match(.note, .isEmpty))
    XCTAssertTrue(match(.tag, .notEquals, "other"))
    XCTAssertTrue(match(.title, .contains, "NOTES"))
    XCTAssertTrue(match(.fragmentCount, .greater, "1"))
    XCTAssertTrue(match(.fragmentCount, .less, "3"))
    XCTAssertTrue(match(.fragmentCount, .equals, "2"))
    XCTAssertTrue(match(.pinned, .no) && match(.starred, .yes))
    entry.fragments = []
    XCTAssertTrue(match(.note, .isEmpty) && match(.tag, .notEmpty))
    XCTAssertTrue(match(.attachment, .isEmpty))
    let date = try Date.ISO8601FormatStyle().parse("2026-01-10T12:00:00Z")
    let recent = SmartGroupRule.condition(.modified, .withinDays, "2")
    let old = SmartGroupRule.condition(.modified, .olderThanDays, "2")
    entry.modified = "2026-01-08T12:00:00Z"
    XCTAssertTrue(recent.evaluate(entry, folderNames: [], now: date))
    XCTAssertFalse(old.evaluate(entry, folderNames: [], now: date))
    entry.modified = "2026-01-08T11:59:59.999Z"
    XCTAssertFalse(recent.evaluate(entry, folderNames: [], now: date))
    XCTAssertTrue(old.evaluate(entry, folderNames: [], now: date))
    entry.modified = "n/a"
    XCTAssertFalse(old.evaluate(entry, folderNames: [], now: date))
  }

  func testInvalidTreesFailAsAWholeIncludingNegations() {
    for json in ["{", "[]", #"{"mode":"all","children":[]}"#,
                 #"{"field":"unknown","op":"yes","value":""}"#,
                 #"{"field":"tag","op":"isEmpty","value":"","futureProperty":true}"#,
                 #"{"field":"modified","op":"olderThanDays","value":"-1"}"#,
                 #"{"field":"fragmentCount","op":"equals","value":"1.5"}"#,
                 #"{"mode":"none","children":[{"field":"tag","op":"greater","value":"2"}]}"#,
                 #"{"mode":"all","children":[],"field":"tag","op":"equals","value":"x"}"#] {
      XCTAssertNil(SmartGroupRule(stored: SmartGroupRule.prefix + json))
    }
    XCTAssertNil(SmartGroupRule(stored: "@codefolio/rules-v2:{}"))
    XCTAssertNotNil(SmartGroupRule(stored: "@codefolio/rules-version convention"))
    XCTAssertFalse(SmartGroupRule.condition(.modified, .withinDays, "0").isValid)
    XCTAssertTrue(SmartGroupRule.condition(.fragmentCount, .equals, "0").isValid)
    let invalid = SmartGroupRule.group(.none, [.condition(.pinned, .contains, "x")])
    XCTAssertThrowsError(try invalid.stored())
    XCTAssertFalse(invalid.matches(snippet(), folderNames: []))
  }

  @MainActor func testListingChecksAncestorsAndInvalidatesRulesAcrossRevisions() throws {
    let parent = Entry(title: "Engineering", kind: "folder")
    var child = Entry(title: "Tools", kind: "folder", folder: parent.id)
    var group = Entry(title: "My group", kind: "group")
    group.rule = try SmartGroupRule.condition(.folder, .equals, "Engineering").stored()
    var entry = snippet()
    entry.folder = child.id
    var docs = Dictionary(uniqueKeysWithValues: [parent, child, group, entry].map { ($0.id, $0) })
    let listing = LibraryListing(docs)
    XCTAssertTrue(listing.matchesGroup(entry, groupID: group.id))
    XCTAssertFalse(listing.matchesGroup(child, groupID: group.id))
    entry.deleted = true
    XCTAssertFalse(listing.matchesGroup(entry, groupID: group.id))
    entry.deleted = false
    group.rule = "not present"
    docs[group.id] = group
    XCTAssertTrue(listing.matchesGroup(entry, groupID: group.id))
    XCTAssertFalse(LibraryListing(docs).matchesGroup(entry, groupID: group.id))
    child.folder = child.id
    docs[child.id] = child
    group.rule = try SmartGroupRule.condition(.folder, .notEquals, "Engineering").stored()
    docs[group.id] = group
    XCTAssertTrue(LibraryListing(docs).matchesGroup(entry, groupID: group.id))
    group.deleted = true
    docs[group.id] = group
    XCTAssertFalse(LibraryListing(docs).matchesGroup(entry, groupID: group.id))
  }
}

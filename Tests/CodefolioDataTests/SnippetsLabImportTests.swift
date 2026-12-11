import CryptoKit
import Foundation
import XCTest
import ZIPFoundation
@testable import CodefolioData

final class SnippetsLabImportTests: XCTestCase {
  private let parent = "11111111-1111-4111-8111-111111111111", child = "22222222-2222-4222-8222-222222222222"
  private let snippet = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA", part = "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"
  private let tag = "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC"
  private let raw = Data([0, 255, 10, 128, 42])
  private let stamp = "2026-06-01T02:03:04Z"
  private let package = "Team.snippetslablibrary"

  private func directory(_ job: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    try job(url)
  }

  private func fixture(_ root: URL, attachment: Bool = true) throws -> URL {
    let url = root.appending(path: "example.snippetslab-backup", directoryHint: .isDirectory)
    let blobs = url.appending(path: package + "/Database/Attachments", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
    let bytes: [String: Data] = attachment ? ["linked.png": raw, "loose.dat": Data()] : [:]
    let descriptors: [[String: Any]] = try bytes.map { name, binary in
      try binary.write(to: blobs.appending(path: name))
      return ["filename": name, "checksum": SHA256.hash(data: binary).map { String(format: "%02x", $0) }.joined(), "bytes": binary.count]
    }
    let linked = descriptors.filter { ($0["filename"] as? String) == "linked.png" }.map {
      ["file": $0, "customName": "Example", "uuid": UUID().uuidString] as [String: Any]
    }
    let fragment: [String: Any] = ["uuid": part, "content": "# Unicode 中文", "note": "note", "title": "tab",
                                   "language": "MarkdownLexer", "attachments": linked, "noteAttributes": [[:]]]
    let item: [String: Any] = ["uuid": snippet, "dateModified": stamp, "dateCreated": stamp, "dateDeleted": stamp,
      "pinned": true, "folder": child, "tags": [tag], "title": "Test", "fragments": [fragment]]
    let contents: [String: Any] = [
      "snippets": [item], "folders": [["uuid": parent, "title": "Parent", "children": [["uuid": child, "title": "Child"]]]],
      "tags": [["uuid": tag, "title": "Example"], ["uuid": UUID().uuidString, "title": "unused"]],
      "attachments": descriptors, "shortcuts": [[:]], "smartGroups": [[:]]
    ]
    let json: [String: Any] = ["schema": "2.6", "date": stamp, "contents": contents]
    try JSONSerialization.data(withJSONObject: json).write(to: url.appending(path: "library.json"))
    try JSONSerialization.data(withJSONObject: ["filename": package]).write(to: url.appending(path: "meta.json"))
    return url
  }

  private func zipped(_ package: URL, at url: URL, extra: String? = nil) throws {
    let archive = try Archive(url: url, accessMode: .create)
    let prefix = "Finder Backup.snippetslab-backup/"
    try archive.addEntry(with: "__MACOSX/._library.json", type: .file, uncompressedSize: Int64(0)) { _, _ in Data() }
    let base = package.resolvingSymlinksInPath().pathComponents
    let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: package, includingPropertiesForKeys: [.isRegularFileKey]))
    while let file = enumerator.nextObject() as? URL {
      if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
        let relative = file.resolvingSymlinksInPath().pathComponents.dropFirst(base.count).joined(separator: "/")
        try archive.addEntry(with: prefix + relative, fileURL: file, compressionMethod: .deflate)
      }
    }
    if let extra { try archive.addEntry(with: extra, type: .file, uncompressedSize: Int64(0)) { _, _ in Data() } }
  }

  func testDirectoryIndexAndFinderZIPPreserveIdentityBytesAndHistory() throws {
    try directory { root in
      let folder = try fixture(root)
      let zip = root.appending(path: "Finder.zip")
      try zipped(folder, at: zip)
      let expected = try LibraryBackup.read(from: folder)
      for source in [folder, folder.appending(path: "library.json"), zip] {
        let backup = try LibraryBackup.read(from: source)
        XCTAssertTrue(backup.snippetsLab)
        XCTAssertEqual(expected.entries, backup.entries)
        XCTAssertEqual(backup.entries.count, 4)
        XCTAssertEqual(backup.attachmentCount, 2)
        let entry = try XCTUnwrap(backup.entries.first { $0.id == snippet.lowercased() })
        XCTAssertEqual(entry.folder, child)
        XCTAssertEqual(backup.entries.first { $0.id == child }?.folder, parent)
        XCTAssertEqual(entry.tags, ["Example"])
        XCTAssertEqual(entry.modified, "2026-06-01T02:03:04.000Z")
        XCTAssertTrue(entry.deleted && entry.isPinned)
        XCTAssertEqual(entry.fragments.first?.id, part.lowercased())
        XCTAssertEqual(entry.fragments.first?.language, "Markdown")
        XCTAssertEqual(entry.fragments.first?.content, "# Unicode 中文")
        XCTAssertEqual(entry.fragments.first?.note, "note")
        XCTAssertEqual(entry.fragments.first?.attachments, [Attachment(name: "Example.png", data: raw)])
        let orphan = try XCTUnwrap(backup.entries.first { $0.title == "SnippetsLab 未关联附件 · loose.dat" })
        XCTAssertEqual(orphan.id, "b97369c0-b3ae-8036-b734-25de91f0255b")
        XCTAssertEqual(orphan.fragments[0].id, "ad82b285-df27-8c5b-b19f-11448fbefbe4")
        XCTAssertEqual(orphan.fragments[0].attachments, [Attachment(name: "loose.dat", data: Data())])
        for note in ["未关联附件", "未关联标签", "智能群组", "快捷方式", "富文本"] {
          XCTAssertTrue(backup.importNotes.contains { $0.contains(note) })
        }
        var ledger = Ledger()
        XCTAssertEqual(try ledger.importBackup(backup), 4)
        XCTAssertEqual(try ledger.importBackup(backup), 0)
        var edited = entry
        edited.title = "Local change"
        try ledger.save(edited)
        XCTAssertEqual(try ledger.importBackup(backup), 0)
        XCTAssertEqual(ledger.entries[entry.id]?.title, "Local change")
        XCTAssertEqual(try ledger.restoreBackup(backup), 1)
        XCTAssertEqual(ledger.entries[entry.id], entry)
        XCTAssertEqual(try ledger.restoreBackup(backup), 0)
      }
    }
  }

  func testMissingCorruptUnlistedAndSymlinkedOriginalsRejectWholeImport() throws {
    try directory { root in
      let folder = try fixture(root)
      let blobs = folder.appending(path: package + "/Database/Attachments")
      let source = blobs.appending(path: "linked.png")
      let unexpected = blobs.appending(path: "extra")
      try raw.write(to: unexpected)
      XCTAssertThrowsError(try LibraryBackup.read(from: folder))
      try FileManager.default.removeItem(at: unexpected)
      try Data(repeating: 1, count: raw.count).write(to: source)
      XCTAssertThrowsError(try LibraryBackup.read(from: folder))
      try FileManager.default.removeItem(at: source)
      XCTAssertThrowsError(try LibraryBackup.read(from: folder))
      let outside = root.appending(path: "outside")
      try raw.write(to: outside)
      try FileManager.default.createSymbolicLink(at: source, withDestinationURL: outside)
      XCTAssertThrowsError(try LibraryBackup.read(from: folder))
    }
  }

  func testAmbiguousAndUnconfinedZIPPathsAndPackageNameReject() throws {
    try directory { root in
      let folder = try fixture(root)
      for extra in ["../outside", "other/library.json"] {
        let url = root.appending(path: UUID().uuidString + ".zip")
        try zipped(folder, at: url, extra: extra)
        XCTAssertThrowsError(try LibraryBackup.read(from: url))
      }
      try JSONSerialization.data(withJSONObject: ["filename": "../elsewhere.snippetslablibrary"]).write(to: folder.appending(path: "meta.json"))
      XCTAssertThrowsError(try LibraryBackup.read(from: folder))
    }
  }

  func testDeclaredCountAndDuplicateIdentitiesRejectBeforeMerge() throws {
    try directory { root in
      let source = try fixture(root, attachment: false).appending(path: "library.json")
      var original = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
      original["snippets"] = 2
      try JSONSerialization.data(withJSONObject: original).write(to: source)
      XCTAssertThrowsError(try LibraryBackup.read(from: source))
      var contents = try XCTUnwrap(original["contents"] as? [String: Any])
      let snippets = try XCTUnwrap(contents["snippets"] as? [[String: Any]])
      contents["snippets"] = snippets + snippets
      original["contents"] = contents
      try JSONSerialization.data(withJSONObject: original).write(to: source)
      XCTAssertThrowsError(try LibraryBackup.read(from: source))
    }
  }

  func testDetachedIndexOnlySucceedsIfNoOriginalsAreNeeded() throws {
    for enabled in [true, false] {
      try directory { root in
        let fixture = try fixture(root, attachment: enabled)
        let json = root.appending(path: "standalone.json")
        try FileManager.default.copyItem(at: fixture.appending(path: "library.json"), to: json)
        if enabled { XCTAssertThrowsError(try LibraryBackup.read(from: json)) }
        else { XCTAssertEqual(try LibraryBackup.read(from: json).entries.count, 3) }
      }
    }
  }
}

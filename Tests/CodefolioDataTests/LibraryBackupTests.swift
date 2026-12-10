import CodefolioData
import CryptoKit
import XCTest
import ZIPFoundation

final class LibraryBackupTests: XCTestCase {
  func testRoundTripPreservesAttachmentsMetadataAndFolderLinks() throws {
    try withDirectory { directory in
      let (ledger, snippet, png) = try fixture()
      let url = directory.appending(path: "roundtrip.codefoliolibrary")
      try LibraryBackup(ledger: ledger).write(to: url)

      let package = try Archive(url: url, accessMode: .read)
      let blob = try XCTUnwrap(package["attachments/" + sha256(png)])
      var raw = Data()
      _ = try package.extract(blob) { raw.append($0) }
      XCTAssertEqual(raw, png)
      XCTAssertEqual(package.filter { $0.path.hasPrefix("attachments/") }.count, 2)
      var metadata = Data()
      _ = try package.extract(XCTUnwrap(package["library.json"])) { metadata.append($0) }
      let text = String(decoding: metadata, as: UTF8.self)
      XCTAssertFalse(text.contains(png.base64EncodedString()))
      XCTAssertFalse(text.contains("example.invalid"))

      let backup = try LibraryBackup.read(from: url)
      XCTAssertEqual(backup.attachmentCount, 3)
      XCTAssertNotNil(backup.createdAt)
      var destination = Ledger()
      XCTAssertEqual(try destination.importBackup(backup), 2)
      XCTAssertEqual(try destination.importBackup(backup), 0)
      let restored = try XCTUnwrap(destination.entries[snippet.id])
      XCTAssertEqual(restored.fragments, snippet.fragments)
      XCTAssertEqual(restored.folder, snippet.folder)
      XCTAssertEqual(restored.tags, ["文档"])
      XCTAssertTrue(restored.isPinned)
      XCTAssertNil(destination.endpoint)
      XCTAssertEqual(restored.fragments[1].attachments.last?.data, Data())

      var changed = restored
      changed.fragments[0].attachments.removeAll()
      try destination.save(changed)
      XCTAssertEqual(try destination.restoreBackup(backup), 1)
      XCTAssertEqual(destination.entries[snippet.id]?.fragments, snippet.fragments)
    }
  }

  func testFreshnessComparesPortableEntriesAndRawAttachmentBytes() throws {
    try withDirectory { directory in
      var (ledger, entry, _) = try fixture()
      let url = directory.appending(path: "current.codefoliolibrary")
      try LibraryBackup(ledger: ledger).write(to: url)
      let backup = try LibraryBackup.read(from: url)
      XCTAssertTrue(backup.matchesContents(of: ledger))
      var another = Ledger()
      try another.save(Entry(title: "Other library"))
      XCTAssertFalse(backup.matchesContents(of: another))
      entry.fragments[0].attachments[0] = Attachment(name: entry.fragments[0].attachments[0].name, data: Data([8]))
      try ledger.save(entry)
      XCTAssertFalse(backup.matchesContents(of: ledger))
      try ledger.save(Entry(title: "Added after backup"))
      XCTAssertFalse(backup.matchesContents(of: ledger))
    }
  }

  func testRejectsMissingAttachmentAndModifiedBytesEvenWithValidZIPChecksum() throws {
    try withDirectory { directory in
      let (ledger, _, png) = try fixture()
      let url = directory.appending(path: "fixture.codefoliolibrary")
      let backup = LibraryBackup(ledger: ledger)
      try backup.write(to: url)
      let path = "attachments/" + sha256(png)
      do {
        let archive = try Archive(url: url, accessMode: .update)
        try archive.remove(XCTUnwrap(archive[path]))
      }
      XCTAssertThrowsError(try LibraryBackup.read(from: url)) { error in
        guard case LibraryBackup.Failure.incomplete = error else { return XCTFail("\(error)") }
      }

      try backup.write(to: url, replacingExisting: true)
      do {
        let archive = try Archive(url: url, accessMode: .update)
        try archive.remove(XCTUnwrap(archive[path]))
        let changed = Data(repeating: 0xaa, count: png.count)
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(changed.count)) { _, _ in changed }
      }
      XCTAssertThrowsError(try LibraryBackup.read(from: url)) { error in
        guard case LibraryBackup.Failure.checksum = error else { return XCTFail("\(error)") }
      }
    }
  }

  func testLegacyJSONWithInlineAttachmentsStillImports() throws {
    try withDirectory { directory in
      let (ledger, original, _) = try fixture()
      let url = directory.appending(path: "legacy.json")
      try ledger.backupData().write(to: url)
      let backup = try LibraryBackup.read(from: url)
      XCTAssertNil(backup.createdAt)
      var restored = Ledger()
      XCTAssertEqual(try restored.importBackup(backup), 2)
      XCTAssertEqual(restored.entries[original.id]?.fragments, original.fragments)
    }
  }

  func testNeverUsesArchivePathsAsFileSystemDestinations() throws {
    try withDirectory { directory in
      let (ledger, _, _) = try fixture()
      let path = directory.appending(path: "outside.txt")
      let url = directory.appending(path: "foreign-paths.codefoliolibrary")
      try LibraryBackup(ledger: ledger).write(to: url)
      do {
        let archive = try Archive(url: url, accessMode: .update)
        try archive.addEntry(with: "../outside.txt", type: .file, uncompressedSize: Int64(4)) { _, _ in Data("text".utf8) }
      }
      XCTAssertThrowsError(try LibraryBackup.read(from: url))
      XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }
  }

  private func fixture() throws -> (Ledger, CodefolioData.Entry, Data) {
    let png = Data([137, 80, 78, 71, 13, 10, 26, 10, 128, 0, 255])
    let folder = CodefolioData.Entry(title: "Archive", kind: "folder", fragments: [])
    let hash = sha256(png)
    var first = Fragment(title: "正文", language: "Markdown", content: "![样图](codefolio-attachment://sha256/\(hash))")
    first.note = "保留备注"
    first.attachments = [Attachment(name: "示例 图.png", data: png)]
    var second = Fragment(title: "附件", language: "Plain text", content: "Hello")
    second.attachments = [Attachment(name: "副本.png", data: png), Attachment(name: "empty.txt", data: Data())]
    var entry = CodefolioData.Entry(title: "带附件的记录", folder: folder.id, fragments: [first, second])
    entry.tags = ["文档"]
    entry.pinned = true

    var ledger = Ledger()
    ledger.endpoint = "https://example.invalid"
    try ledger.save(folder)
    try ledger.save(entry)
    return (ledger, entry, png)
  }

  private func withDirectory(_ work: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try work(directory)
  }

  private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

import Foundation
import SQLite3
import XCTest
@testable import CodefolioData

final class LibraryDatabaseTests: XCTestCase {
  @MainActor
  func testLegacyConversionPreservesFrozenQueueAndStoresRawDeduplicatedAttachments() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: identifier())
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let legacy = dir.appending(path: "personal.json")
    var old = Ledger()
    old.webDAV = WebDAVSettings(address: "http://example.test/library", username: "reader")
    old.library = identifier()
    old.syncPaused = true
    old.lastSync = Date(timeIntervalSinceReferenceDate: 500.123)
    var doc = Entry(title: "附件")
    let photo = Data((0..<256).map(UInt8.init))
    doc.fragments[0].attachments = [Attachment(name: "图片.png", data: photo), Attachment(name: "空", data: Data())]
    try old.save(doc)
    let frozen = try Ledger.encode(try XCTUnwrap(old.next()))
    doc.fragments[0].attachments = [Attachment(name: "改名.png", data: photo)]
    try old.save(doc)
    var remote = Entry(title: "另一台设备")
    remote.version = 14
    try old.merge([remote])
    let original: Data = try Ledger.encode(old)
    try original.write(to: legacy)
    let model = LibraryModel(service: identifier(), path: legacy)
    XCTAssertNil(model.error)
    let db = model.libraryURL
    XCTAssertEqual(db.lastPathComponent, "personal.codefoliodb")
    XCTAssertEqual(try Data(contentsOf: legacy), original)
    var restored = try LibraryDatabase.read(db)
    restored.diskRevision = nil
    XCTAssertEqual(restored, old)
    XCTAssertEqual(try Ledger.encode(try XCTUnwrap(restored.next())), frozen)
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(db.path, &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
    defer { sqlite3_close(handle) }
    var query: OpaquePointer?
    XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT bytes, typeof(bytes) FROM blobs ORDER BY length(bytes)", -1, &query, nil), SQLITE_OK)
    defer { sqlite3_finalize(query) }
    XCTAssertEqual(sqlite3_step(query), SQLITE_ROW)
    XCTAssertEqual(sqlite3_column_bytes(query, 0), 0)
    XCTAssertEqual(sqlite3_step(query), SQLITE_ROW)
    XCTAssertEqual(String(cString: sqlite3_column_text(query, 1)), "blob")
    XCTAssertEqual(Data(bytes: try XCTUnwrap(sqlite3_column_blob(query, 0)), count: Int(sqlite3_column_bytes(query, 0))), photo)
    XCTAssertEqual(sqlite3_step(query), SQLITE_DONE)
    XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), ["personal.json", "personal.codefoliodb"])
  }

  @MainActor
  func testInvalidOrOccupiedMigrationNeverOverwritesAndAStaleWriterCannotCommit() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: identifier())
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "main.codefoliodb")
    let a = LibraryModel(service: identifier(), path: file)
    let b = LibraryModel(service: identifier(), path: file)
    XCTAssertTrue(a.save(Entry(title: "新的修改")))
    XCTAssertFalse(b.save(Entry(title: "过期的修改")))
    XCTAssertEqual(try Ledger.load(at: file).entries.count, 1)
    let legacy = dir.appending(path: "library.json")
    try Ledger.encode(Ledger()).write(to: legacy)
    let failed = LibraryModel(service: identifier(), path: legacy)
    XCTAssertNotNil(failed.error)
    XCTAssertFalse(failed.save(Entry(title: "覆盖")))
    let invalid = dir.appending(path: "broken.codefoliodb")
    try Data("damaged".utf8).write(to: invalid)
    XCTAssertThrowsError(try a.openLibrary(at: invalid))
    XCTAssertEqual(a.libraryURL, file)
    XCTAssertEqual(a.entries.first?.title, "新的修改")
    try b.openLibrary(at: file)
    XCTAssertTrue(b.save(Entry(title: "重新打开后编辑")))
  }

  @MainActor
  func testOpenAnotherLibraryPreservesQueueAndRequiresExplicitSyncReconnect() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: identifier())
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = LibraryModel(service: identifier(), path: dir.appending(path: "a.codefoliodb"))
    let original = model.libraryURL
    let url = dir.appending(path: "b.codefoliodb")
    var other = Ledger()
    other.endpoint = "https://example.test"
    try other.save(Entry(title: "另一个库"))
    _ = try LibraryDatabase.create(other, at: url)
    try model.openLibrary(at: url)
    XCTAssertFalse(model.hasSyncConnection)
    XCTAssertEqual(model.ledger.queue, other.queue)
    XCTAssertEqual(try Ledger.load(at: url).syncDisabled, true)
    XCTAssertTrue(try Ledger.load(at: original).entries.isEmpty)
  }
}

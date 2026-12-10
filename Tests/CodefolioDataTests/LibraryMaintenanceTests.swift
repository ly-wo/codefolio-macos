import CodefolioData
import XCTest

final class LibraryMaintenanceTests: XCTestCase {
  func testRestoringBackupRestoresEditsAndTrashesNewEntries() throws {
    var ledger = Ledger()
    let saved = Entry(title: "Original", fragments: [Fragment(content: "first version")])
    try ledger.save(saved)
    let snapshot = try ledger.backupData()

    var edited = saved
    edited.title = "Changed"
    edited.fragments[0].content = "modified version"
    try ledger.save(edited)
    let added = Entry(title: "Added later")
    try ledger.save(added)
    let recovery = try ledger.backupData()

    XCTAssertEqual(try ledger.restoreBackup(snapshot), 2)
    XCTAssertEqual(ledger.entries[saved.id]?.fragments.first?.content, "first version")
    XCTAssertEqual(ledger.entries[added.id]?.deleted, true)
    XCTAssertEqual(ledger.queue.first { $0.document.id == saved.id }?.document.title, "Original")
    XCTAssertEqual(try ledger.restoreBackup(snapshot), 0)
    XCTAssertEqual(try ledger.restoreBackup(recovery), 2)
    XCTAssertEqual(ledger.entries[saved.id]?.title, "Changed")
    XCTAssertEqual(ledger.entries[added.id]?.deleted, false)
  }

  @MainActor
  func testMovingLibraryPreservesOutboxAndKeepsFilesOnDestinationCollision() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: identifier())
    defer { try? FileManager.default.removeItem(at: folder) }
    let initial = folder.appending(path: "main.codefoliodb")
    let model = LibraryModel(service: "app.codefolio.tests.move", path: initial)
    let entry = Entry(title: "Move this entry")
    XCTAssertTrue(model.save(entry))
    let original = try Data(contentsOf: initial)

    let occupied = folder.appending(path: "occupied")
    try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: true)
    let existing = occupied.appending(path: initial.lastPathComponent)
    try Data("leave this file intact".utf8).write(to: existing)
    XCTAssertThrowsError(try model.relocateLibrary(to: occupied))
    XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "leave this file intact")

    try model.relocateLibrary(to: folder.appending(path: "moved"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: initial.path))
    XCTAssertEqual(try Data(contentsOf: model.libraryURL), original)
    XCTAssertTrue(model.save(Entry(title: "Saved in the new location")))
    XCTAssertEqual(try Ledger.load(at: model.libraryURL).entries.count, 2)

    try model.relocateLibrary(to: folder)
    XCTAssertEqual(model.libraryURL, initial)
    XCTAssertEqual(try Ledger.load(at: initial).queue.count, 2)
  }
}

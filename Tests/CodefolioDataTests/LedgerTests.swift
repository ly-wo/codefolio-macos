import XCTest
import CodefolioData

final class LedgerTests: XCTestCase {
  @MainActor
  func testInlineContentConflictPreservesBothVersions() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("main.codefoliodb")
    let model = LibraryModel(service: "app.codefolio.tests.\(UUID().uuidString)", path: path)
    let entry = Entry(title: "编辑测试", fragments: [Fragment(content: "先保存的正文")])
    XCTAssertTrue(model.save(entry))

    var edit = entry
    edit.fragments[0].content = "同时编辑的正文"
    XCTAssertTrue(model.save(edit, keepAsConflict: true))

    let persisted = try Ledger.load(at: path)
    XCTAssertEqual(persisted.entries[entry.id]?.fragments.first?.content, "先保存的正文")
    let conflict = try XCTUnwrap(persisted.entries.values.first { $0.conflictOf == entry.id })
    XCTAssertEqual(conflict.fragments.first?.content, "同时编辑的正文")
  }

  func testLegacyBackupKeepsTimestampsAndSkipsDuplicateIdentities() throws {
    let data = Data(#"""
      {"format":"codefolio-1","entries":[{"id":"e99214f8-565d-4a85-88ed-aeb282add9f2",
      "title":"Archived note","kind":"snippet","folder":null,"starred":false,"deleted":false,"rule":"",
      "conflictOf":null,"tags":["archive"],"fragments":[],"modified":"2024-01-03T10:45:23.000Z"}]}
      """#.utf8)
    var ledger = Ledger()
    XCTAssertEqual(try ledger.previewBackup(data), 1)
    XCTAssertTrue(ledger.entries.isEmpty)
    XCTAssertEqual(try ledger.importBackup(data), 1)
    XCTAssertEqual(try ledger.previewBackup(data), 0)
    XCTAssertNil(ledger.entries.values.first?.pinned)
    XCTAssertEqual(try ledger.importBackup(data), 0)
    XCTAssertEqual(ledger.entries.values.first?.modified, "2024-01-03T10:45:23.000Z")
    XCTAssertEqual(ledger.next()?.document.modified, "2024-01-03T10:45:23.000Z")
  }

  func testRetryKeepsWireBodyWhileNewEditsStayQueued() throws {
    var ledger = Ledger()
    let entry = Entry(title: "original", fragments: [Fragment(content: "v1")])
    try ledger.save(entry)
    let first = try XCTUnwrap(ledger.next())
    let bytes = try Ledger.encode(first)
    XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("\"pinned\""))
    var updated = entry
    updated.title = "updated"
    updated.pinned = true
    try ledger.save(updated)
    let persisted = try JSONDecoder().decode(Ledger.self, from: Ledger.encode(ledger))
    ledger = persisted
    XCTAssertEqual(try Ledger.encode(ledger.next()), bytes)
    XCTAssertEqual(ledger.queue.count, 2)
    XCTAssertEqual(ledger.entries[entry.id]?.title, "updated")
  }

  @MainActor
  func testTagBatchRetainsTimestampsCaseAndConcurrentDraftChanges() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: identifier(), directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "main.codefoliodb")
    let model = LibraryModel(service: "codefolio.tests.tags", path: path)
    var first = Entry(title: "First")
    first.tags = ["LaTeX", "Draft"]
    let second = Entry(title: "Second")
    XCTAssertTrue(model.save(first))
    XCTAssertTrue(model.save(second))
    let before = try XCTUnwrap(model.ledger.entries[first.id])

    XCTAssertTrue(model.updateTags(in: [first.id, second.id]) { SnippetTags.unique($0 + ["LATEX", "Reference"]) })
    let result = try Ledger.load(at: path)
    XCTAssertEqual(result.entries[first.id]?.modified, before.modified)
    XCTAssertEqual(result.entries[first.id]?.tags, ["LaTeX", "Draft", "Reference"])
    XCTAssertEqual(result.entries[second.id]?.tags, ["LATEX", "Reference"])
    XCTAssertEqual(result.queue.last?.document.tags, ["LATEX", "Reference"])
    XCTAssertEqual(
      SnippetTags.mergeDraft(["LaTeX", "Published"], original: before.tags,
                             current: try XCTUnwrap(result.entries[first.id]?.tags)),
      ["LaTeX", "Reference", "Published"])
  }

  func testRealServiceExchangesDocumentsAndKeepsConflict() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let address = env["CODEFOLIO_TEST_URL"], let token = env["CODEFOLIO_TEST_KEY"] else {
      throw XCTSkip("Start the contract test service to exercise HTTP.")
    }
    let api = try SyncAPI(address: address, token: token)
    defer { api.close() }
    let id = try await api.identify(bound: nil)
    var native = Ledger()
    try await sync(&native, api, id)
    XCTAssertTrue(native.entries.values.contains { $0.title == "Linux → Apple" && $0.isPinned })

    var draft = Entry(title: "Apple → Windows", fragments: [Fragment(language: "Swift", content: "let ready = true")])
    draft.pinned = true
    draft.tags = ["Interop"]
    draft.fragments[0].title = "Source"
    draft.fragments[0].note = "互通测试"
    draft.fragments[0].attachments = [Attachment(name: "fixture.txt", data: Data("fixture".utf8))]
    try native.save(draft)
    try await sync(&native, api, id)
    var peer = Ledger()
    try await sync(&peer, api, id)
    let accepted = try XCTUnwrap(peer.entries[draft.id])
    XCTAssertEqual(accepted.tags, ["Interop"])
    XCTAssertEqual(accepted.fragments[0].title, "Source")
    XCTAssertEqual(accepted.fragments[0].attachments[0].data, Data("fixture".utf8))
    var original = accepted
    original.fragments[0].content = "let ready = true // server revision"
    try native.save(original)
    try await sync(&native, api, id)
    var concurrent = accepted
    concurrent.fragments[0].content = "let ready = false // offline revision"
    try peer.save(concurrent)
    try await sync(&peer, api, id)
    XCTAssertTrue(peer.entries.values.contains { $0.conflictOf == draft.id && $0.fragments.first?.content == concurrent.fragments[0].content })
    XCTAssertEqual(peer.entries[draft.id]?.fragments.first?.content, original.fragments[0].content)
  }

  private func sync(_ ledger: inout Ledger, _ api: SyncAPI, _ id: String) async throws {
    while let request = ledger.next() {
      let reply = try await api.push(request, library: id)
      try ledger.acknowledge(request, reply)
    }
    while true {
      let records = try await api.changes(after: ledger.cursor, library: id)
      if records.isEmpty { break }
      try ledger.merge(records)
    }
  }
}

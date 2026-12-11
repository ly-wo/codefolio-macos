@testable import CodefolioData
import XCTest

final class WebDAVTests: XCTestCase {
  func testWebDAVAcceptsHTTPAndHTTPSDirectoryURLs() throws {
    for address in ["http://192.168.1.10:5005/Codefolio/", "HTTP://nas.example/dav/", "https://nas.example/dav/"] {
      let settings = WebDAVSettings(address: address, username: "test")
      let client = try WebDAVClient(settings: settings, password: "test")
      client.close()
    }

    for address in ["nas.example/dav/", "ftp://nas.example/dav/", "http://user@nas.example/dav/"] {
      let settings = WebDAVSettings(address: address, username: "test")
      XCTAssertThrowsError(try WebDAVClient(settings: settings, password: "test")) {
        XCTAssertEqual($0 as? WebDAVError, .invalidEndpoint)
      }
    }
  }

  func testFrozenBatchKeepsAnEditMadeDuringUpload() throws {
    var ledger = Ledger()
    var entry = Entry(title: "片段")
    try ledger.save(entry)
    let batch = ledger.prepareWebDAVBatch()
    let first = try XCTUnwrap(batch.first)
    entry.title = "上传期间的编辑"
    try ledger.save(entry)
    XCTAssertEqual(ledger.queue.count, 2)
    XCTAssertEqual(ledger.queue.first, first)
    var snapshot = WebDAVSnapshot()
    try ledger.acknowledge(first, snapshot.accept(first))
    XCTAssertEqual(ledger.entries[entry.id]?.title, entry.title)
    XCTAssertEqual(ledger.queue.count, 1)
    XCTAssertEqual(ledger.prepareWebDAVBatch().first?.base, 1)
  }

  func testOnlyServerRootResolvesToDefaultDirectory() throws {
    for address in ["http://nas.example:5005", "http://nas.example:5005/"] {
      let entered = WebDAVSettings(address: address, username: "test")
      let resolved = try entered.resolvingRoot()
      XCTAssertEqual(resolved.settings.address, "http://nas.example:5005/Codefolio/")
      XCTAssertTrue(resolved.createDirectory)
    }
    for address in ["https://nas.example/dav", "https://nas.example/dav/Codefolio/", "https://nas.example/my%20folder/"] {
      let entered = WebDAVSettings(address: address, username: "test")
      let resolved = try entered.resolvingRoot()
      XCTAssertEqual(resolved.settings, entered)
      XCTAssertFalse(resolved.createDirectory)
    }
  }

  func testReconnectingToPreviouslySavedServerRootUsesExistingLibrary() throws {
    let saved = WebDAVSettings(address: "http://nas.example:5005", username: "old-user")
    let entered = WebDAVSettings(address: "http://nas.example:5005/", username: "new-user")
    let resolved = try entered.resolvingRoot(preserving: saved)
    XCTAssertEqual(resolved.settings.address, saved.address)
    XCTAssertEqual(resolved.settings.username, entered.username)
    XCTAssertFalse(resolved.createDirectory)

    let automatic = try entered.resolvingRoot().settings
    let explicit = WebDAVSettings(address: "http://nas.example:5005/Codefolio", username: "new-user")
    XCTAssertTrue(automatic.pointsToSameDirectory(as: explicit))
    XCTAssertFalse(automatic.pointsToSameDirectory(as: saved))
  }

  func testWebDAVTwoClientsPullRetryAndPreserveOfflineConflict() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let address = env["CODEFOLIO_WEBDAV_TEST_URL"],
          let password = env["CODEFOLIO_WEBDAV_TEST_PASSWORD"] else {
      throw XCTSkip("Start the WebDAV contract service to exercise HTTP.")
    }
    let entered = WebDAVSettings(address: address, username: "codefolio-test")
    let (settings, createDirectory) = try entered.resolvingRoot()
    let firstClient = try WebDAVClient(settings: settings, password: password)
    let secondClient = try WebDAVClient(settings: settings, password: password)
    defer { firstClient.close(); secondClient.close() }

    let library = try await firstClient.connect(bound: nil, createDirectory: createDirectory)
    let peerLibrary = try await secondClient.connect(bound: nil, createDirectory: createDirectory)
    XCTAssertEqual(library, peerLibrary)

    var first = Ledger()
    var second = Ledger()
    var fragment = Fragment(language: "Markdown", content: "共享正文")
    fragment.note = "测试备注"
    fragment.attachments = [Attachment(name: "fixture.txt", data: Data("fixture".utf8))]
    let entry = Entry(title: "WebDAV → 另一台设备", fragments: [fragment])
    try first.save(entry)
    let batch = first.prepareWebDAVBatch()
    let (written, reply) = try await firstClient.exchange(batch, library: library)
    let (retry, retryReply) = try await firstClient.exchange(batch, library: library)
    XCTAssertEqual(written.revision, retry.revision)
    XCTAssertEqual(retryReply.first?.status, "ok")
    XCTAssertEqual(written.entries[entry.id]?.fragments.first?.attachments, fragment.attachments)
    try first.acknowledge(batch[0], reply[0])

    let (received, _) = try await secondClient.exchange([], library: library)
    try second.merge(Array(received.entries.values))
    XCTAssertEqual(second.entries[entry.id]?.fragments.first, fragment)
    var editA = try XCTUnwrap(first.entries[entry.id])
    var editB = try XCTUnwrap(second.entries[entry.id])
    editA.fragments[0].content = "先同步的编辑"
    editB.fragments[0].content = "离线编辑"
    try first.save(editA)
    try second.save(editB)
    _ = try await firstClient.exchange(first.prepareWebDAVBatch(), library: library)
    let concurrent = second.prepareWebDAVBatch()
    let (merged, conflicts) = try await secondClient.exchange(concurrent, library: library)
    XCTAssertEqual(conflicts.first?.status, "conflict")
    try second.acknowledge(concurrent[0], conflicts[0])
    try second.merge(Array(merged.entries.values))
    XCTAssertEqual(second.entries[entry.id]?.fragments.first?.content, "先同步的编辑")
    XCTAssertTrue(second.entries.values.contains {
      $0.conflictOf == entry.id && $0.fragments.first?.content == "离线编辑"
    })
    let (final, _) = try await secondClient.exchange(second.prepareWebDAVBatch(), library: library)
    XCTAssertTrue(final.entries.values.contains { $0.conflictOf == entry.id })
  }
}

extension WebDAVTests {
  func testSyncArchiveRestoresThroughBackupReaderAndPreservesRetryState() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".codefoliolibrary")
    defer { try? FileManager.default.removeItem(at: file) }
    let original = Attachment(name: "原件.bin", data: Data([0, 255, 10, 128, 42]))
    var fragment = Fragment(title: "源码", language: "Swift", content: "let n = 42")
    fragment.attachments = [original, original]
    var entry = Entry(title: "片段", fragments: [fragment])
    entry.deleted = true
    var source = WebDAVSnapshot()
    let operation = Outbox(operation: UUID().uuidString.lowercased(), base: 0, document: entry)
    _ = try source.accept(operation)
    source.legacyETag = "\"legacy-tag\""
    try LibraryBackup.writeWebDAV(source, to: file)

    let backup = try LibraryBackup.read(from: file)
    XCTAssertEqual(backup.entries, [entry])
    let (snapshot, needsInitialization) = try LibraryBackup.readForWebDAV(from: file)
    XCTAssertFalse(needsInitialization)
    XCTAssertEqual(snapshot.legacyETag, source.legacyETag)
    XCTAssertEqual(snapshot.library, source.library)
    XCTAssertEqual(snapshot.entries, source.entries)
    XCTAssertEqual(snapshot.lastOperations, source.lastOperations)
    var retry = snapshot
    XCTAssertEqual(try retry.accept(operation).status, "ok")
    XCTAssertEqual(retry.revision, source.revision)
  }

  func testPortableBackupCanSeedWebDAVInStableIDOrder() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".codefoliolibrary")
    defer { try? FileManager.default.removeItem(at: file) }
    var ledger = Ledger()
    try ledger.save(Entry(title: "第一条"))
    try ledger.save(Entry(title: "第二条"))
    try LibraryBackup(ledger: ledger).write(to: file)
    let (snapshot, needsInitialization) = try LibraryBackup.readForWebDAV(from: file)
    XCTAssertTrue(needsInitialization)
    XCTAssertEqual(snapshot.revision, 2)
    XCTAssertEqual(snapshot.entries.keys.sorted().map { snapshot.entries[$0]?.version }, [1, 2])
    XCTAssertTrue(snapshot.lastOperations.isEmpty)
  }

  func testBoundSyncMigratesLegacyFileOnceAndDetectsOlderWriter() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let address = env["CODEFOLIO_WEBDAV_TEST_URL"], let base = URL(string: address),
          let password = env["CODEFOLIO_WEBDAV_TEST_PASSWORD"] else { throw XCTSkip("Provide a writable WebDAV test directory.") }
    let dir = base.appendingPathComponent("migration-" + UUID().uuidString, isDirectory: true)
    let legacy = dir.appendingPathComponent("codefolio-library-v1.json")
    let package = dir.appendingPathComponent("codefolio-library.codefoliolibrary")
    func http(_ method: String, _ url: URL, _ body: Data? = nil) async throws -> (Data, Int) {
      var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
      req.httpMethod = method
      req.httpBody = body
      let credentials = Data("codefolio-test:\(password)".utf8).base64EncodedString()
      req.setValue("Basic " + credentials, forHTTPHeaderField: "Authorization")
      let (data, response) = try await URLSession.shared.data(for: req)
      return (data, try XCTUnwrap(response as? HTTPURLResponse).statusCode)
    }
    let (_, created) = try await http("MKCOL", dir)
    XCTAssertEqual(created, 201)
    let client = try WebDAVClient(settings: .init(address: dir.absoluteString, username: "codefolio-test"), password: password)
    defer { client.close() }
    var source = WebDAVSnapshot()
    var fragment = Fragment(content: "迁移前的片段")
    fragment.attachments = [Attachment(name: "archive.bin", data: Data([0, 255, 64, 127]))]
    let operation = Outbox(operation: UUID().uuidString.lowercased(), base: 0, document: Entry(title: "迁移", fragments: [fragment]))
    _ = try source.accept(operation)
    let bytes = try Ledger.encode(source)
    let (_, put) = try await http("PUT", legacy, bytes)
    XCTAssertEqual(put, 201)
    let (migrated, replies) = try await client.exchange([operation], library: source.library, minimumRevision: source.revision)
    XCTAssertEqual(migrated.entries, source.entries)
    XCTAssertEqual(migrated.revision, source.revision)
    XCTAssertEqual(replies.first?.status, "ok")
    let (original, _) = try await http("GET", legacy)
    XCTAssertEqual(original, bytes)
    let (download, status) = try await http("GET", package)
    XCTAssertEqual(status, 200)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".codefoliolibrary")
    defer { try? FileManager.default.removeItem(at: file) }
    try download.write(to: file)
    XCTAssertEqual(try LibraryBackup.read(from: file).entries, [operation.document])
    _ = try source.accept(Outbox(operation: UUID().uuidString.lowercased(), base: 0, document: Entry(title: "旧版新写入")))
    _ = try await http("PUT", legacy, Ledger.encode(source))
    do {
      _ = try await client.exchange([], library: source.library)
      XCTFail("A diverged legacy file must stop sync")
    } catch WebDAVError.legacyChanged {}
    let (unchanged, _) = try await http("GET", package)
    XCTAssertEqual(unchanged, download)
    _ = try await http("DELETE", dir)
  }
}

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

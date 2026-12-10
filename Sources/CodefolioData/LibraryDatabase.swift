import CryptoKit
import Foundation
import SQLite3

/// A live library has one committed file. Transactions use SQLite's temporary rollback journal.
enum LibraryDatabase {
  private static let applicationID = 0x43464C42 // CFLB
  private struct Operation: Codable {
    let operation: String
    let base: Int?
  }
  private struct State: Codable {
    let header: Ledger
    let queue: [Operation]
    let revision: String
  }

  static func create(_ original: Ledger, at url: URL) throws -> Ledger {
    let files = FileManager.default
    let parent = url.deletingLastPathComponent()
    try files.createDirectory(at: parent, withIntermediateDirectories: true)
    let temporary = parent.appending(path: ".codefolio-" + identifier())
    guard files.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
      throw CocoaError(.fileWriteUnknown)
    }
    defer { try? files.removeItem(at: temporary) }
    let db = try Connection(temporary, writable: true)
    try db.exec("""
      PRAGMA application_id = \(applicationID);
      PRAGMA user_version = 1;
      CREATE TABLE state (id INTEGER PRIMARY KEY CHECK (id=1), value BLOB NOT NULL);
      CREATE TABLE documents (id TEXT PRIMARY KEY, value BLOB NOT NULL);
      CREATE TABLE blobs (digest BLOB PRIMARY KEY, bytes BLOB NOT NULL);
      CREATE TABLE attachments (document TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
        fragment INTEGER NOT NULL, position INTEGER NOT NULL, name TEXT NOT NULL,
        digest BLOB NOT NULL REFERENCES blobs(digest), PRIMARY KEY(document, fragment, position));
      CREATE INDEX attachment_digest ON attachments(digest);
      """)
    var expected = original
    expected.diskRevision = try store(original, previous: Ledger(), db: db)
    let persisted = try read(temporary)
    guard persisted == expected else { throw Failure.invalid }
    try files.moveItem(at: temporary, to: url)
    return persisted
  }

  static func update(_ ledger: Ledger, previous: Ledger, at url: URL) throws -> String {
    let db = try Connection(url, writable: true)
    return try store(ledger, previous: previous, db: db)
  }

  private static func documents(_ value: Ledger) throws -> [String: Entry] {
    var result: [String: Entry] = [:]
    for (key, document) in value.entries {
      guard key == document.id else { throw Failure.invalid }
      result["e:" + key] = document
    }
    for pending in value.queue {
      guard result.updateValue(pending.document, forKey: "q:" + pending.operation) == nil else { throw Failure.invalid }
    }
    return result
  }

  private static func store(_ value: Ledger, previous: Ledger, db: Connection) throws -> String {
    try db.exec("BEGIN IMMEDIATE")
    defer { db.rollbackIfNeeded() }
    try checkFormat(db)
    let old = try readState(db)
    guard old?.revision == previous.diskRevision else { throw Failure.changed }
    let before = try documents(previous), after = try documents(value)
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    for key in before.keys where after[key] == nil {
      try db.execute("DELETE FROM documents WHERE id=?", [.text(key)])
    }
    for (key, original) in after where before[key] != original {
      var document = original
      for i in document.fragments.indices { document.fragments[i].attachments = [] }
      try db.execute("INSERT OR REPLACE INTO documents VALUES (?,?)", [.text(key), .blob(try encoder.encode(document))])
      for (part, fragment) in original.fragments.enumerated() {
        for (index, item) in fragment.attachments.enumerated() {
          let digest = Data(SHA256.hash(data: item.data))
          try db.execute("INSERT OR IGNORE INTO blobs VALUES (?,?)", [.blob(digest), .blob(item.data)])
          try db.execute("INSERT INTO attachments VALUES (?,?,?,?,?)",
                         [.text(key), .int(part), .int(index), .text(item.name), .blob(digest)])
        }
      }
    }
    try db.exec("DELETE FROM blobs WHERE NOT EXISTS (SELECT 1 FROM attachments WHERE attachments.digest=blobs.digest)")
    var header = value
    header.entries = [:]
    header.queue = []
    let state = State(header: header, queue: value.queue.map { Operation(operation: $0.operation, base: $0.base) },
                      revision: identifier())
    try db.execute("INSERT OR REPLACE INTO state VALUES (1,?)", [.blob(try encoder.encode(state))])
    try db.exec("COMMIT")
    return state.revision
  }

  private static func checkFormat(_ db: Connection) throws {
    var ok = false
    try db.rows("SELECT application_id, user_version FROM pragma_application_id, pragma_user_version") { row in
      ok = row.int(0) == applicationID && row.int(1) == 1
    }
    guard ok else { throw Failure.invalid }
  }

  private static func readState(_ db: Connection) throws -> State? {
    var state: State?
    try db.rows("SELECT value FROM state WHERE id=1") {
      state = try PropertyListDecoder().decode(State.self, from: $0.blob(0))
    }
    return state
  }

  static func read(_ url: URL) throws -> Ledger {
    let db = try Connection(url, writable: false)
    try db.exec("BEGIN")
    defer { db.rollbackIfNeeded() }
    try checkFormat(db)
    guard let state = try readState(db), state.header.entries.isEmpty, state.header.queue.isEmpty else {
      throw Failure.invalid
    }
    var result = state.header
    var documents: [String: Entry] = [:]
    try db.rows("SELECT id,value FROM documents") { row in
      documents[row.text(0)] = try PropertyListDecoder().decode(Entry.self, from: row.blob(1))
    }
    var blobs: [Data: Data] = [:]
    try db.rows("SELECT digest,bytes FROM blobs") { row in
      let digest = row.blob(0), bytes = row.blob(1)
      guard Data(SHA256.hash(data: bytes)) == digest else { throw Failure.invalid }
      blobs[digest] = bytes
    }
    try db.rows("SELECT document,fragment,position,name,digest FROM attachments ORDER BY document,fragment,position") { row in
      let key = row.text(0), part = row.int(1)
      guard let bytes = blobs[row.blob(4)], documents[key]?.fragments.indices.contains(part) == true,
            documents[key]?.fragments[part].attachments.count == row.int(2) else { throw Failure.invalid }
      documents[key]?.fragments[part].attachments.append(Attachment(name: row.text(3), data: bytes))
    }
    for pending in state.queue {
      guard let doc = documents.removeValue(forKey: "q:" + pending.operation) else { throw Failure.invalid }
      result.queue.append(Outbox(operation: pending.operation, base: pending.base, document: doc))
    }
    for (key, doc) in documents {
      guard key == "e:" + doc.id else { throw Failure.invalid }
      result.entries[doc.id] = doc
    }
    result.diskRevision = state.revision
    return result
  }

  /// Reads only current document metadata and code. Attachments and outbox history live in separate rows.
  static func visitSnippets(at url: URL, _ visit: (Entry) throws -> Void) throws {
    let db = try Connection(url, writable: false)
    try db.exec("BEGIN")
    defer { db.rollbackIfNeeded() }
    try checkFormat(db)
    let decoder = PropertyListDecoder()
    try db.rows("SELECT value FROM documents WHERE id GLOB 'e:*'") { row in
      let entry = try decoder.decode(Entry.self, from: row.blob(0))
      if entry.kind == "snippet", !entry.deleted { try visit(entry) }
    }
  }

  enum Failure: LocalizedError {
    case invalid, changed
    var errorDescription: String? {
      switch self {
      case .invalid: "资料库格式不兼容或文件已损坏。"
      case .changed: "资料库已被其他窗口或进程更改。请重新打开资料库后再保存。"
      }
    }
  }
}

private enum Value {
  case text(String), int(Int), blob(Data)
}

private struct Row {
  let statement: OpaquePointer
  func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(statement, i)) }
  func text(_ i: Int32) -> String { String(decoding: blob(i), as: UTF8.self) }
  func blob(_ i: Int32) -> Data {
    guard let bytes = sqlite3_column_blob(statement, i) else { return Data() }
    return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, i)))
  }
}

private final class Connection {
  let handle: OpaquePointer
  init(_ url: URL, writable: Bool) throws {
    var pointer: OpaquePointer?
    let status = sqlite3_open_v2(url.path, &pointer, writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY, nil)
    guard status == SQLITE_OK, let pointer else {
      sqlite3_close(pointer)
      throw NSError(domain: "SQLite", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法打开资料库文件。"])
    }
    handle = pointer
    sqlite3_busy_timeout(handle, 3000)
    try exec("PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON")
  }
  deinit { sqlite3_close(handle) }
  func rollbackIfNeeded() {
    if sqlite3_get_autocommit(handle) == 0 { try? exec("ROLLBACK") }
  }
  private func check(_ status: Int32) throws {
    guard status == SQLITE_OK else {
      throw NSError(domain: "SQLite", code: Int(status),
                    userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(handle))])
    }
  }
  func exec(_ sql: String) throws {
    try check(sqlite3_exec(handle, sql, nil, nil, nil))
  }
  func execute(_ sql: String, _ arguments: [Value]) throws { try rows(sql, arguments) { _ in } }
  func rows(_ sql: String, _ arguments: [Value] = [], body: (Row) throws -> Void) throws {
    var stmt: OpaquePointer?
    try check(sqlite3_prepare_v2(handle, sql, -1, &stmt, nil))
    guard let stmt else { throw LibraryDatabase.Failure.invalid }
    defer { sqlite3_finalize(stmt) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (i, value) in arguments.enumerated() {
      let index = Int32(i + 1)
      switch value {
      case let .text(string):
        try check(sqlite3_bind_text(stmt, index, string, Int32(string.utf8.count), transient))
      case let .int(number):
        try check(sqlite3_bind_int64(stmt, index, Int64(number)))
      case let .blob(data):
        if data.isEmpty { try check(sqlite3_bind_zeroblob(stmt, index, 0)) }
        else { try data.withUnsafeBytes { try check(sqlite3_bind_blob64(stmt, index, $0.baseAddress, UInt64(data.count), transient)) } }
      }
    }
    var status = sqlite3_step(stmt)
    while status == SQLITE_ROW {
      try body(Row(statement: stmt))
      status = sqlite3_step(stmt)
    }
    if status != SQLITE_DONE { try check(status) }
  }
}

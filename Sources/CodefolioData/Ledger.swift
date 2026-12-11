import Foundation

public struct Outbox: Codable, Equatable {
  public var operation: String
  public var base: Int?
  public var document: Entry
}

public struct Acknowledgement: Codable {
  public var status: String
  public var document: Entry?
}

private struct Backup: Codable {
  var format = "codefolio-1"
  var entries: [Entry]
}

public struct Ledger: Codable, Equatable {
  public static let fileExtension = "codefoliodb"
  var diskRevision: String?
  enum CodingKeys: String, CodingKey {
    case entries, queue, cursor, library, endpoint, webDAV, syncPaused, syncDisabled, lastSync
  }

  public static let maximumAttachmentBytes = 1_048_576
  public static let maximumEntryBytes = 6_291_456

  public internal(set) var entries: [String: Entry] = [:]
  public internal(set) var queue: [Outbox] = []
  public private(set) var cursor = 0
  public var library: String?
  public var endpoint: String?
  public var webDAV: WebDAVSettings?
  public var syncPaused: Bool?
  public var syncDisabled: Bool?
  public var lastSync: Date?


  public static func encode<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
  }

  public init() {}

  public static func load(at path: URL) throws -> Ledger {
    guard FileManager.default.fileExists(atPath: path.path) else { return Ledger() }
    if path.pathExtension.lowercased() == "json" {
      return try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: path))
    }
    return try LibraryDatabase.read(path)
  }

  mutating func write(at path: URL, previous: Ledger) throws {
    diskRevision = try LibraryDatabase.update(self, previous: previous, at: path)
  }

  public mutating func save(_ draft: Entry) throws {
    try save(draft, preservingTimestamp: false)
  }

  mutating func saveTagChanges(_ draft: Entry) throws {
    try save(draft, preservingTimestamp: true)
  }

  private mutating func save(_ draft: Entry, preservingTimestamp: Bool) throws {
    var draft = draft
    draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !preservingTimestamp { draft.modified = timestamp() }
    draft.version = entries[draft.id]?.version
    try Self.validateForStorage(draft)
    entries[draft.id] = draft
    var wireDocument = draft
    wireDocument.version = nil
    if let index = queue.lastIndex(where: { $0.document.id == draft.id }), queue[index].base == nil {
      queue[index].document = wireDocument
    } else {
      queue.append(Outbox(operation: identifier(), document: wireDocument))
    }
  }

  static func validateForStorage(_ entry: Entry) throws {
    let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...256).contains(title.utf16.count) else { throw LibraryError.invalidTitle }
    guard entry.fragments.allSatisfy({ $0.attachments.allSatisfy { $0.data.count <= Self.maximumAttachmentBytes } }),
          try Self.encode(entry).count <= Self.maximumEntryBytes else { throw LibraryError.oversized }
  }

  public mutating func next() -> Outbox? {
    guard !queue.isEmpty else { return nil }
    if queue[0].base == nil {
      queue[0].base = entries[queue[0].document.id]?.version ?? 0
    }
    return queue[0]
  }

  mutating func resetRemoteVersions() throws {
    cursor = 0
    lastSync = nil
    queue = []
    let snapshot = entries.values.sorted { $0.id < $1.id }
    entries = [:]
    for entry in snapshot { try save(entry, preservingTimestamp: true) }
  }

  mutating func prepareWebDAVBatch() -> [Outbox] {
    var seen = Set<String>()
    var batch: [Outbox] = []
    for index in queue.indices {
      let id = queue[index].document.id
      guard seen.insert(id).inserted else { continue }
      if queue[index].base == nil { queue[index].base = entries[id]?.version ?? 0 }
      batch.append(queue[index])
      if batch.count == 128 { break }
    }
    return batch
  }

  public mutating func acknowledge(_ request: Outbox, _ reply: Acknowledgement) throws {
    guard let index = queue.firstIndex(where: { $0.operation == request.operation }) else { return }
    let id = request.document.id
    switch reply.status {
    case "ok":
      guard let remote = reply.document, remote.id == id, let version = remote.version
      else { throw LibraryError.invalidReply }
      queue.remove(at: index)
      if queue.contains(where: { $0.document.id == id }) { entries[id]?.version = version }
      else { apply(remote) }
    case "conflict":
      guard reply.document == nil || (reply.document?.id == id && reply.document?.version != nil)
      else { throw LibraryError.invalidReply }
      if let current = entries[id], !current.deleted {
        var copy = current.withNewIdentity()
        copy.conflictOf = id
        while copy.title.utf16.count > 248 { copy.title.removeLast() }
        copy.title += "（冲突副本）"
        try save(copy)
      }
      queue.removeAll { $0.document.id == id }
      if let remote = reply.document { apply(remote) }
      else { entries.removeValue(forKey: id) }
    default:
      throw LibraryError.invalidReply
    }
  }

  public mutating func merge(_ records: [Entry]) throws {
    let dirty = Set(queue.map { $0.document.id })
    for record in records {
      guard let version = record.version else { throw LibraryError.invalidReply }
      if !dirty.contains(record.id) { apply(record) }
      cursor = max(cursor, version)
    }
  }

  private mutating func apply(_ record: Entry) {
    if (entries[record.id]?.version ?? 0) <= (record.version ?? 0) {
      entries[record.id] = record
    }
  }

  public func backupData() throws -> Data {
    try Self.encode(Backup(entries: entries.values.sorted { $0.id < $1.id }))
  }

  public func previewBackup(_ data: Data) throws -> Int {
    previewBackup(try LibraryBackup.readLegacy(data))
  }

  public func previewBackup(_ backup: LibraryBackup) -> Int {
    Set(backup.entries.map(\.id)).subtracting(entries.keys).count
  }

  public mutating func restoreBackup(_ data: Data) throws -> Int {
    try restoreBackup(LibraryBackup.readLegacy(data))
  }

  public mutating func restoreBackup(_ backup: LibraryBackup) throws -> Int {
    let snapshot = Dictionary(backup.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    guard snapshot.count == backup.entries.count else { throw LibraryError.unsupported }
    var updated = self
    var changes = 0
    for (id, record) in snapshot {
      var restored = record
      restored.version = entries[id]?.version
      if backup.snippetsLab && entries[id] == restored { continue }
      if !backup.snippetsLab, let current = entries[id] {
        let savedTimestamp = restored.modified
        restored.modified = current.modified
        if current == restored { continue }
        restored.modified = savedTimestamp
      }
      try updated.save(restored, preservingTimestamp: backup.snippetsLab)
      changes += 1
    }
    for var current in entries.values where snapshot[current.id] == nil && !current.deleted {
      current.deleted = true
      try updated.save(current)
      changes += 1
    }
    self = updated
    return changes
  }

  public mutating func importBackup(_ data: Data) throws -> Int {
    try importBackup(LibraryBackup.readLegacy(data))
  }

  public mutating func importBackup(_ backup: LibraryBackup) throws -> Int {
    var updated = self
    var count = 0
    for entry in backup.entries where updated.entries[entry.id] == nil {
      guard UUID(uuidString: entry.id)?.uuidString.lowercased() == entry.id else {
        throw LibraryError.unsupported
      }
      try updated.save(entry, preservingTimestamp: true)
      count += 1
    }
    self = updated
    return count
  }
}

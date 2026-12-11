import CryptoKit
import Foundation
import ZIPFoundation

/// Portable library contents. Connection settings, outbox records and credentials are device-local.
public struct LibraryBackup: Sendable {
  public static let fileExtension = "codefoliolibrary"
  public let entries: [Entry]
  public let createdAt: Date?
  public let snippetsLab: Bool
  public let importNotes: [String]
  fileprivate struct SyncHeader: Codable, Sendable {
    let version: Int
    let library: String
    let revision: Int
    let legacyETag: String?
  }

  private var webDAV: SyncHeader?
  private var lastOperations: [String: String] = [:]

  public var attachmentCount: Int {
    entries.reduce(0) { count, entry in
      count + entry.fragments.reduce(0) { $0 + $1.attachments.count }
    }
  }

  public init(ledger: Ledger) {
    entries = ledger.entries.values.sorted { $0.id < $1.id }
    createdAt = .now
    snippetsLab = false
    importNotes = []
  }

  /// Sync acknowledgements can change the server version without changing the portable contents.
  package func matchesContents(of ledger: Ledger) -> Bool {
    guard entries.count == ledger.entries.count else { return false }
    var seen = Set<String>()
    return entries.allSatisfy { archived in
      guard seen.insert(archived.id).inserted, var current = ledger.entries[archived.id] else { return false }
      current.version = archived.version
      return current == archived
    }
  }

  init(entries: [Entry], createdAt: Date?, snippetsLab: Bool = false, importNotes: [String] = []) {
    self.snippetsLab = snippetsLab
    self.importNotes = importNotes
    self.entries = entries
    self.createdAt = createdAt
  }

  public enum Failure: LocalizedError {
    case invalid, version(Int), incomplete, checksum, capacity

    public var errorDescription: String? {
      switch self {
      case .invalid: "文件不是有效的 Codefolio 资料库备份。"
      case .version(let version): "这份备份使用第 \(version) 版格式。请使用支持该版本的 Codefolio。"
      case .incomplete: "备份中缺少资料库索引或附件，无法恢复。"
      case .checksum: "备份中的资料库索引或附件校验失败。请使用未损坏的备份。"
      case .capacity: "备份超出支持的大小或文件数量上限。"
      }
    }
  }

  private struct Legacy: Decodable {
    let format: String
    let entries: [Entry]
  }

  fileprivate struct Manifest: Codable {
    var format = LibraryBackup.identifier
    var version = 1
    let createdAt: String
    let librarySHA256: String
    let recordCount: Int
    let attachmentCount: Int
    let storedAttachmentCount: Int
    var webDAV: SyncHeader?
  }

  fileprivate struct Record: Codable {
    let entry: Entry
    let attachments: [String: [Reference]]
    var syncVersion: Int?
    var lastOperation: String?
  }

  fileprivate struct Reference: Codable {
    let name: String
    let sha256: String
    let byteCount: Int
  }

  fileprivate static let syncDecodingKey = CodingUserInfoKey(rawValue: "app.codefolio.webDAV")!
  private static let identifier = "app.codefolio.library-backup"
  private static let manifestPath = "manifest.json"
  private static let libraryPath = "library.json"
  private static let attachmentPrefix = "attachments/"
  private static let metadataLimit = 100 * 1024 * 1024
  private static let payloadLimit = 512 * 1024 * 1024
  private static let fileLimit = 100_000

  static let maximumArchiveBytes = payloadLimit + metadataLimit

  static func readForWebDAV(from url: URL) throws -> (snapshot: WebDAVSnapshot, needsInitialization: Bool) {
    let archive = try Archive(url: url, accessMode: .read)
    let backup = try readArchive(archive, forSync: true)
    var snapshot = WebDAVSnapshot()
    if let header = backup.webDAV {
      guard header.version == 1 else { throw Failure.version(header.version) }
      snapshot.library = header.library
      snapshot.revision = header.revision
      snapshot.legacyETag = header.legacyETag
      snapshot.lastOperations = backup.lastOperations
      snapshot.entries = Dictionary(uniqueKeysWithValues: backup.entries.map { ($0.id, $0) })
      try snapshot.validate(bound: nil)
    } else {
      for var entry in backup.entries.sorted(by: { $0.id < $1.id }) {
        snapshot.revision += 1
        entry.version = snapshot.revision
        snapshot.entries[entry.id] = entry
      }
    }
    return (snapshot, backup.webDAV == nil)
  }

  static func writeWebDAV(_ snapshot: WebDAVSnapshot, to url: URL) throws {
    try snapshot.validate(bound: nil)
    var backup = Self(entries: snapshot.entries.values.sorted { $0.id < $1.id }, createdAt: .now)
    backup.webDAV = SyncHeader(version: 1, library: snapshot.library, revision: snapshot.revision,
                               legacyETag: snapshot.legacyETag)
    backup.lastOperations = snapshot.lastOperations
    try backup.write(to: url)
  }

  public static func read(from url: URL) throws -> LibraryBackup {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
    guard values.isSymbolicLink != true else { throw Failure.invalid }
    if values.isDirectory == true { return try SnippetsLabSource.directory(url) }
    guard values.isRegularFile == true else { throw Failure.invalid }
    if url.pathExtension.lowercased() == "json" {
      guard values.fileSize ?? 0 <= metadataLimit else { throw Failure.capacity }
      let data = try Data(contentsOf: url)
      struct Header: Decodable { let schema: String? }
      if (try? JSONDecoder().decode(Header.self, from: data))?.schema != nil {
        return try SnippetsLabSource.standalone(data, at: url)
      }
      return try readLegacy(data)
    }
    guard values.fileSize ?? 0 <= payloadLimit + metadataLimit else { throw Failure.capacity }
    do {
      let archive = try Archive(url: url, accessMode: .read)
      if archive[manifestPath] != nil || url.pathExtension.lowercased() == fileExtension { return try readArchive(archive) }
      return try SnippetsLabSource.zip(archive)
    } catch let error as SnippetsLabSource.Failure { throw error }
    catch let error as Failure { throw error }
    catch Archive.ArchiveError.invalidCRC32 { throw Failure.checksum }
    catch let error as LibraryError { throw error }
    catch { throw Failure.invalid }
  }

  static func readLegacy(_ data: Data) throws -> Self {
    guard data.count <= metadataLimit else { throw Failure.capacity }
    let legacy = try JSONDecoder().decode(Legacy.self, from: data)
    guard legacy.format == "codefolio-1" else { throw Failure.invalid }
    // Legacy import accepted repeated entry IDs. Preserve that behavior when merging.
    try validateIdentities(legacy.entries, unique: false)
    return Self(entries: legacy.entries, createdAt: nil)
  }

  public func write(to destination: URL, replacingExisting: Bool = false) throws {
    try Self.validateIdentities(entries, unique: true)
    let data = try archiveContents()
    let manager = FileManager.default
    let directory = destination.deletingLastPathComponent()
    let stage = directory.appending(path: ".codefolio-backup-\(UUID().uuidString)", directoryHint: .isDirectory)
    try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: stage) }
    let temporary = stage.appending(path: "library")
    try Self.writeArchive(data, at: temporary)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
    if replacingExisting, manager.fileExists(atPath: destination.path) {
      let existing = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard existing.isRegularFile == true, existing.isSymbolicLink != true else { throw CocoaError(.fileWriteFileExists) }
      _ = try manager.replaceItemAt(destination, withItemAt: temporary, options: .usingNewMetadataOnly)
    } else {
      try manager.moveItem(at: temporary, to: destination)
    }
  }

  private func archiveContents() throws -> (manifest: Data, library: Data, blobs: [String: Data]) {
    var blobs: [String: Data] = [:]
    var attachmentBytes = 0
    var records: [Record] = []
    var count = 0
    var logicalBytes = 0
    for original in entries {
      try Ledger.validateForStorage(original)
      var entry = original
      entry.version = nil
      var references: [String: [Reference]] = [:]
      for index in entry.fragments.indices {
        let fragment = entry.fragments[index]
        if !fragment.attachments.isEmpty {
          references[fragment.id] = try fragment.attachments.map { attachment in
            let hash = Self.digest(attachment.data)
            if blobs[hash] == nil {
              attachmentBytes += attachment.data.count
              guard attachmentBytes <= Self.payloadLimit, blobs.count < Self.fileLimit else { throw Failure.capacity }
              blobs[hash] = attachment.data
            }
            count += 1
            logicalBytes += attachment.data.count
            guard count <= Self.fileLimit, logicalBytes <= Self.payloadLimit else { throw Failure.capacity }
            return Reference(name: attachment.name, sha256: hash, byteCount: attachment.data.count)
          }
          entry.fragments[index].attachments = []
        }
      }
      records.append(Record(entry: entry, attachments: references,
                            syncVersion: webDAV == nil ? nil : original.version, lastOperation: lastOperations[entry.id]))
    }
    let library = try Ledger.encode(records)
    guard library.count <= Self.metadataLimit else { throw Failure.capacity }
    let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(createdAt ?? .now)
    let manifest = Manifest(createdAt: stamp, librarySHA256: Self.digest(library),
                            recordCount: records.count, attachmentCount: count, storedAttachmentCount: blobs.count, webDAV: webDAV)
    return (try Ledger.encode(manifest), library, blobs)
  }

  private static func writeArchive(_ contents: (manifest: Data, library: Data, blobs: [String: Data]), at url: URL) throws {
    let archive = try Archive(url: url, accessMode: .create)
    func add(_ data: Data, path: String, compression: CompressionMethod) throws {
      try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count),
                           permissions: 0o600, compressionMethod: data.isEmpty ? .none : compression) { position, size in
        let start = Int(position)
        return data.subdata(in: start..<min(data.count, start + size))
      }
    }
    try add(contents.manifest, path: manifestPath, compression: .deflate)
    try add(contents.library, path: libraryPath, compression: .deflate)
    for (hash, data) in contents.blobs {
      try add(data, path: attachmentPrefix + hash, compression: .deflate)
    }
  }

  private static func readArchive(_ archive: Archive, forSync: Bool = false) throws -> Self {
    var paths: [String: ZIPFoundation.Entry] = [:]
    var expanded: UInt64 = 0
    var directorySeen = false
    for entry in archive {
      if entry.path == attachmentPrefix, entry.type == .directory, !directorySeen {
        directorySeen = true
        continue
      }
      let path = entry.path
      guard entry.type == .file, paths[path] == nil else { throw Failure.invalid }
      let limit: Int
      switch path {
      case manifestPath: limit = 64 * 1024
      case libraryPath: limit = metadataLimit
      default:
        guard path.hasPrefix(attachmentPrefix), validDigest(String(path.dropFirst(attachmentPrefix.count)))
        else { throw Failure.invalid }
        limit = Ledger.maximumAttachmentBytes
      }
      guard entry.uncompressedSize <= UInt64(limit), paths.count < fileLimit + 2 else { throw Failure.capacity }
      expanded += entry.uncompressedSize
      guard expanded <= UInt64(payloadLimit + metadataLimit) else { throw Failure.capacity }
      paths[path] = entry
    }
    guard let manifestFile = paths.removeValue(forKey: manifestPath),
          let libraryFile = paths.removeValue(forKey: libraryPath) else { throw Failure.incomplete }
    let decoder = JSONDecoder()
    decoder.userInfo[syncDecodingKey] = forSync
    let manifest = try decoder.decode(Manifest.self, from: extract(manifestFile, from: archive))
    guard manifest.format == identifier else { throw Failure.invalid }
    guard manifest.version == 1 else { throw Failure.version(manifest.version) }
    let library = try extract(libraryFile, from: archive)
    guard digest(library) == manifest.librarySHA256 else { throw Failure.checksum }
    let records = try decoder.decode([Record].self, from: library)
    guard records.count == manifest.recordCount, paths.count == manifest.storedAttachmentCount else {
      throw Failure.incomplete
    }
    try validateIdentities(records.map(\.entry), unique: true)
    var cache: [String: Data] = [:]
    var logicalBytes = 0
    var count = 0
    let entries = try records.map { record in
      if forSync, manifest.webDAV == nil, record.syncVersion != nil || record.lastOperation != nil { throw Failure.invalid }
      var entry = record.entry
      entry.version = forSync ? record.syncVersion : nil
      guard record.attachments.keys.allSatisfy(Set(entry.fragments.map(\.id)).contains),
            entry.fragments.allSatisfy({ $0.attachments.isEmpty }) else { throw Failure.invalid }
      for index in entry.fragments.indices {
        let references = record.attachments[entry.fragments[index].id] ?? []
        entry.fragments[index].attachments = try references.map { reference in
          guard validDigest(reference.sha256), reference.byteCount >= 0,
                reference.byteCount <= Ledger.maximumAttachmentBytes else { throw Failure.invalid }
          logicalBytes += reference.byteCount
          count += 1
          guard logicalBytes <= payloadLimit, count <= fileLimit else { throw Failure.capacity }
          let bytes: Data
          if let found = cache[reference.sha256] { bytes = found }
          else {
            guard let file = paths[attachmentPrefix + reference.sha256] else { throw Failure.incomplete }
            guard file.uncompressedSize == UInt64(reference.byteCount) else { throw Failure.checksum }
            bytes = try extract(file, from: archive)
            guard digest(bytes) == reference.sha256 else { throw Failure.checksum }
            cache[reference.sha256] = bytes
          }
          guard bytes.count == reference.byteCount else { throw Failure.checksum }
          return Attachment(name: reference.name, data: bytes)
        }
      }
      try Ledger.validateForStorage(entry)
      return entry
    }
    guard count == manifest.attachmentCount, cache.count == paths.count else { throw Failure.incomplete }
    let date = try Date(manifest.createdAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    var result = Self(entries: entries, createdAt: date)
    if forSync {
      result.webDAV = manifest.webDAV
      for record in records { result.lastOperations[record.entry.id] = record.lastOperation }
    }
    return result
  }

  private static func extract(_ file: ZIPFoundation.Entry, from archive: Archive) throws -> Data {
    let limit = Int(file.uncompressedSize)
    var bytes = Data()
    let checksum = try archive.extract(file) { block in
      guard block.count <= limit - bytes.count else { throw Failure.capacity }
      bytes.append(block)
    }
    guard bytes.count == limit, checksum == file.checksum else { throw Failure.checksum }
    return bytes
  }

  private static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func validDigest(_ value: String) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private static func validateIdentities(_ entries: [Entry], unique: Bool) throws {
    var seen = Set<String>()
    for entry in entries {
      guard UUID(uuidString: entry.id)?.uuidString.lowercased() == entry.id else { throw Failure.invalid }
      if unique {
        guard seen.insert(entry.id).inserted, Set(entry.fragments.map(\.id)).count == entry.fragments.count
        else { throw Failure.invalid }
      }
    }
  }
}

// Backup restore only consumes portable contents. Sync readers also decode and validate the
// optional protocol fields. A future WebDAV header need not prevent recovery of intact data.
extension LibraryBackup.Manifest {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    format = try c.decode(String.self, forKey: .format)
    version = try c.decode(Int.self, forKey: .version)
    createdAt = try c.decode(String.self, forKey: .createdAt)
    librarySHA256 = try c.decode(String.self, forKey: .librarySHA256)
    recordCount = try c.decode(Int.self, forKey: .recordCount)
    attachmentCount = try c.decode(Int.self, forKey: .attachmentCount)
    storedAttachmentCount = try c.decode(Int.self, forKey: .storedAttachmentCount)
    if decoder.userInfo[LibraryBackup.syncDecodingKey] as? Bool == true {
      webDAV = try c.decodeIfPresent(LibraryBackup.SyncHeader.self, forKey: .webDAV)
    }
  }
}

extension LibraryBackup.Record {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    entry = try c.decode(Entry.self, forKey: .entry)
    attachments = try c.decode([String: [LibraryBackup.Reference]].self, forKey: .attachments)
    if decoder.userInfo[LibraryBackup.syncDecodingKey] as? Bool == true {
      syncVersion = try c.decodeIfPresent(Int.self, forKey: .syncVersion)
      lastOperation = try c.decodeIfPresent(String.self, forKey: .lastOperation)
    }
  }
}

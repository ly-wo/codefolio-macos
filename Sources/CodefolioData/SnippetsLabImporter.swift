import CryptoKit
import Foundation

enum SnippetsLabImporter {
  typealias Failure = SnippetsLabSource.Failure

  private struct Index: Decodable {
    let schema: String
    let snippets: Int?
    let date: String
    let contents: Contents
  }
  private struct Ignored: Decodable { init(from decoder: Decoder) {} }
  private struct Contents: Decodable {
    let folders: [Folder]?
    let snippets: [Snippet]
    let tags: [Tag]?
    let attachments: [Blob]?
    let smartGroups, shortcuts: [Ignored]?
  }
  private struct Folder: Decodable {
    let uuid, title: String
    let children: [Folder]?
    let dateModified, dateDeleted: String?
    let defaultLanguage: String?
  }
  private struct Tag: Decodable { let uuid, title: String }
  private struct Snippet: Decodable {
    let uuid, title, dateModified: String
    let dateCreated, dateDeleted, folder: String?
    let tags: [String]?
    let pinned, favorite, starred, locked: Bool?
    let fragments: [Part]
  }
  private struct Part: Decodable {
    let uuid, content: String
    let language: String?
    let title, note, dateCreated, dateModified: String?
    let attachments: [Link]?
    let noteAttributes: [Ignored]?
  }
  private struct Blob: Decodable, Equatable {
    let filename, checksum: String
    let bytes: Int
  }
  private struct Link: Decodable {
    let uuid, customName: String?
    let file: Blob
  }

  private static func id(_ raw: String) throws -> String {
    guard let parsed = UUID(uuidString: raw) else { throw Failure("索引中含有无效 UUID。") }
    return parsed.uuidString.lowercased()
  }

  private static func date(_ raw: String) throws -> Date {
    if let result = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) { return result }
    if let result = try? Date.ISO8601FormatStyle().parse(raw) { return result }
    throw Failure("索引中含有无效日期。")
  }

  private static func syntheticID(_ seed: String) -> String {
    var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
    bytes[6] = (bytes[6] & 15) | 128
    bytes[8] = (bytes[8] & 63) | 128
    let hex = bytes.map { String(format: "%02x", $0) }
    return [0..<4, 4..<6, 6..<8, 8..<10, 10..<16].map { hex[$0].joined() }.joined(separator: "-")
  }

  private static let languages = [
    "text": "Plain text", "plaintext": "Plain text", "markdown": "Markdown", "bash": "Shell", "sh": "Shell",
    "shell": "Shell", "python": "Python", "python3": "Python", "javascript": "JavaScript", "typescript": "TypeScript",
    "json": "JSON", "html": "HTML", "css": "CSS", "yaml": "YAML", "go": "Go", "rust": "Rust", "sql": "SQL",
    "mysql": "SQL", "java": "Java", "c": "C", "cpp": "C++", "csharp": "C#", "ruby": "Ruby", "php": "PHP",
    "dart": "Dart", "swift": "Swift", "kotlin": "Kotlin", "ini": "INI", "toml": "TOML", "docker": "Dockerfile",
    "batch": "Batch", "lua": "Lua", "xml": "XML", "unixconfig": "Unix configuration"
  ]
  private static func language(_ raw: String) -> String {
    let key = raw.lowercased()
    return languages[key.hasSuffix("lexer") ? String(key.dropLast(5)) : key] ?? raw
  }

  static func decode(_ data: Data, files: [String], load: (String) throws -> Data) throws -> LibraryBackup {
    let index: Index
    do { index = try JSONDecoder().decode(Index.self, from: data) }
    catch { throw Failure("索引不完整，或所选文件不是 SnippetsLab 备份。") }
    guard index.schema == "2.6" else { throw Failure("目前支持 SnippetsLab 2.6 备份格式。") }
    let created = try date(index.date)
    let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    let stamp = iso.format(created)
    let contents = index.contents
    guard index.snippets == nil || index.snippets == contents.snippets.count else {
      throw Failure("清单的片段总数与索引不符。")
    }
    var entries: [Entry] = []
    var entryIDs = Set<String>(), fragmentIDs = Set<String>()
    var notes: [String] = []
    func append(_ entry: Entry) throws {
      guard entries.count < SnippetsLabSource.fileLimit else { throw LibraryBackup.Failure.capacity }
      guard entryIDs.insert(entry.id).inserted else { throw Failure("存在重复的条目 UUID。") }
      try Ledger.validateForStorage(entry)
      entries.append(entry)
    }

    var folderIDs = Set<String>(), folderDefaults = 0
    func folder(_ source: Folder, parent: String?, depth: Int) throws {
      guard depth < 256 else { throw Failure("文件夹嵌套层级过深。") }
      var entry = Entry(title: source.title, kind: "folder", folder: parent, fragments: [])
      entry.id = try id(source.uuid)
      entry.modified = try source.dateModified.map { iso.format(try date($0)) } ?? stamp
      entry.deleted = source.dateDeleted != nil
      if source.defaultLanguage?.isEmpty == false { folderDefaults += 1 }
      try append(entry)
      folderIDs.insert(entry.id)
      for child in source.children ?? [] { try folder(child, parent: entry.id, depth: depth + 1) }
    }
    for source in contents.folders ?? [] { try folder(source, parent: nil, depth: 0) }
    var tags: [String: String] = [:], usedTags = Set<String>()
    for tag in contents.tags ?? [] {
      let key = try id(tag.uuid)
      guard tags.updateValue(tag.title, forKey: key) == nil else { throw Failure("存在重复的标签 UUID。") }
    }

    var declared: [String: Blob] = [:]
    func declare(_ file: Blob) throws {
      guard SnippetsLabSource.safeName(file.filename), file.bytes >= 0,
            file.checksum.utf8.count == 64, file.checksum.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
      else { throw Failure("附件索引中的文件名、长度或 SHA-256 无效。") }
      guard file.bytes <= Ledger.maximumAttachmentBytes else { throw LibraryError.oversized }
      if let existing = declared[file.filename] {
        guard existing.bytes == file.bytes, existing.checksum.lowercased() == file.checksum.lowercased()
        else { throw Failure("同一附件的索引校验信息不一致。") }
      } else { declared[file.filename] = file }
    }
    for file in contents.attachments ?? [] { try declare(file) }
    for snippet in contents.snippets {
      for part in snippet.fragments {
        for link in part.attachments ?? [] { try declare(link.file) }
      }
    }
    let allFiles = Set(declared.keys)
    guard Set(files).isSubset(of: allFiles) else { throw Failure("发现未列入附件清单的原件，请检查备份完整性。") }
    guard allFiles.count <= SnippetsLabSource.fileLimit else { throw LibraryBackup.Failure.capacity }
    guard allFiles.allSatisfy(SnippetsLabSource.safeName) else { throw Failure("附件路径不可包含子目录。") }
    var cache: [String: Data] = [:], referenced = Set<String>()
    var logicalBytes = 0, attachmentCount = 0
    func attachment(_ filename: String, named customName: String?) throws -> Attachment {
      let bytes: Data
      if let cached = cache[filename] { bytes = cached }
      else {
        bytes = try load(filename)
        guard bytes.count <= Ledger.maximumAttachmentBytes else { throw LibraryError.oversized }
        if let descriptor = declared[filename] {
          let hex = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
          guard descriptor.bytes == bytes.count, descriptor.checksum.lowercased() == hex else {
            throw LibraryBackup.Failure.checksum
          }
        }
        cache[filename] = bytes
      }
      attachmentCount += 1
      logicalBytes += bytes.count
      guard logicalBytes <= SnippetsLabSource.payloadLimit, attachmentCount <= SnippetsLabSource.fileLimit else {
        throw LibraryBackup.Failure.capacity
      }
      var name = customName.flatMap { $0.isEmpty ? nil : $0 } ?? filename
      guard SnippetsLabSource.safeName(name) else { throw Failure("附件的显示名称包含无效字符。") }
      let ext = (filename as NSString).pathExtension
      if !ext.isEmpty && !name.lowercased().hasSuffix("." + ext.lowercased()) { name += "." + ext }
      return Attachment(name: name, data: bytes)
    }

    var richNotes = 0, historicalDates = false, linkMetadata = false, locked = 0
    for snippet in contents.snippets {
      let parent = try snippet.folder.map(id)
      guard parent.map(folderIDs.contains) ?? true else { throw Failure("片段引用了不存在的文件夹。") }
      let title = snippet.title.trimmingCharacters(in: .whitespacesAndNewlines)
      var entry = Entry(title: title.isEmpty ? "未命名 Snippet" : title, folder: parent, fragments: [])
      entry.id = try id(snippet.uuid)
      entry.modified = iso.format(try date(snippet.dateModified))
      entry.deleted = snippet.dateDeleted != nil
      entry.pinned = snippet.pinned
      entry.starred = snippet.favorite == true || snippet.starred == true
      if snippet.locked == true { locked += 1 }
      historicalDates = historicalDates || snippet.dateCreated != nil || snippet.dateDeleted != nil
      for raw in snippet.tags ?? [] {
        let tag = try id(raw)
        guard let name = tags[tag], !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          throw Failure("片段引用了缺失或空名称的标签。")
        }
        usedTags.insert(tag)
        entry.tags.append(name)
      }
      guard !snippet.fragments.isEmpty else { throw Failure("索引含有缺少标签页的片段。") }
      for part in snippet.fragments {
        var fragment = Fragment(title: part.title ?? "", language: language(part.language ?? "TextLexer"), content: part.content)
        fragment.id = try id(part.uuid)
        guard fragmentIDs.insert(fragment.id).inserted else { throw Failure("存在重复的标签页 UUID。") }
        fragment.note = part.note ?? ""
        if part.noteAttributes?.isEmpty == false { richNotes += 1 }
        historicalDates = historicalDates || part.dateCreated != nil || part.dateModified != nil
        for link in part.attachments ?? [] {
          if link.uuid != nil { linkMetadata = true }
          fragment.attachments.append(try attachment(link.file.filename, named: link.customName))
          referenced.insert(link.file.filename)
        }
        entry.fragments.append(fragment)
      }
      try append(entry)
    }
    let orphans = allFiles.subtracting(referenced).sorted()
    for name in orphans {
      var fragment = Fragment()
      fragment.id = syntheticID("snippetslab:orphan-fragment:" + name)
      guard fragmentIDs.insert(fragment.id).inserted else { throw Failure("附件恢复标签页的 UUID 冲突。") }
      fragment.attachments = [try attachment(name, named: nil)]
      var entry = Entry(title: "SnippetsLab 未关联附件 · " + name, fragments: [fragment])
      entry.id = syntheticID("snippetslab:orphan-entry:" + name)
      entry.modified = stamp
      try append(entry)
    }
    if !orphans.isEmpty { notes.append("\(orphans.count) 个未关联附件各恢复为一个独立片段。") }
    if tags.count > usedTags.count { notes.append("\(tags.count - usedTags.count) 个未关联标签无法单独保存。") }
    if let n = contents.smartGroups?.count, n > 0 { notes.append("\(n) 个智能群组的规则无法转换。") }
    if let n = contents.shortcuts?.count, n > 0 { notes.append("\(n) 个快捷方式无法转换。") }
    if richNotes > 0 { notes.append("\(richNotes) 条富文本备注已保留文字，格式属性无法转换。") }
    if folderDefaults > 0 { notes.append("\(folderDefaults) 个文件夹的默认语言设置无法转换。") }
    if locked > 0 { notes.append("\(locked) 个源片段的编辑锁无法随备份迁移。") }
    if historicalDates { notes.append("保留片段修改时间与废纸篓状态。源创建时间、删除时间及标签页时间无对应字段。") }
    if linkMetadata { notes.append("保留附件名称、内容和所属标签页。源附件关联 UUID 无对应字段。") }
    return LibraryBackup(entries: entries, createdAt: created, snippetsLab: true, importNotes: notes)
  }
}

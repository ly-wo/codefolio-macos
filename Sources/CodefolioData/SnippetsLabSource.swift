import Darwin
import Foundation
import ZIPFoundation

/// Reads the selected index and its original attachments without unpacking a vendor archive.
enum SnippetsLabSource {
  static let metadataLimit = 100 * 1_024 * 1_024
  static let payloadLimit = 512 * 1_024 * 1_024
  static let fileLimit = 100_000


  struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = "SnippetsLab：" + reason }
  }

  static func safeName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\") &&
      !name.contains(":") && !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
  }

  static func directory(_ root: URL, indexName: String = "library.json") throws -> LibraryBackup {
    let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw Failure("无法读取所选备份文件夹。") }
    defer { close(descriptor) }
    let index = try readFile(at: descriptor, components: [indexName], limit: metadataLimit)
    let package = try package(at: descriptor)
    return try SnippetsLabImporter.decode(index, files: try filenames(at: descriptor, package: package)) { name in
      try readFile(at: descriptor, components: [package, "Database", "Attachments", name],
                   limit: Ledger.maximumAttachmentBytes)
    }
  }

  static func standalone(_ index: Data, at url: URL) throws -> LibraryBackup {
    let parent = url.deletingLastPathComponent()
    let root = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard root >= 0 else {
      return try SnippetsLabImporter.decode(index, files: []) { _ in
        throw Failure("索引包含附件，请选择完整的备份文件夹或 ZIP。")
      }
    }
    defer { close(root) }
    let package = try package(at: root, fileOnly: true)
    let names = try filenames(at: root, package: package, fileOnly: true)
    return try SnippetsLabImporter.decode(index, files: names) { name in
      try readFile(at: root, components: [package, "Database", "Attachments", name],
                   limit: Ledger.maximumAttachmentBytes)
    }
  }

  static func metadata(_ name: String) -> Bool { name == ".DS_Store" || name.hasPrefix("._") }

  private struct PackageMetadata: Decodable { let filename: String }

  private static func packageName(meta: Data?, candidates: Set<String>) throws -> String {
    guard candidates.count <= 1 else { throw Failure("备份中包含多个资料库包，无法确定附件归属。") }
    if let meta {
      guard let name = (try? JSONDecoder().decode(PackageMetadata.self, from: meta))?.filename,
            safeName(name), name.lowercased().hasSuffix(".snippetslablibrary"),
            candidates.isEmpty || candidates.contains(name) else { throw Failure("meta.json 指定的资料库包无效。") }
      return name
    }
    return candidates.first ?? "main.snippetslablibrary"
  }

  private static func package(at root: Int32, fileOnly: Bool = false) throws -> String {
    var info = stat()
    var meta: Data?
    if fstatat(root, "meta.json", &info, AT_SYMLINK_NOFOLLOW) == 0 {
      meta = try readFile(at: root, components: ["meta.json"], limit: metadataLimit)
    } else if errno != ENOENT && !(fileOnly && (errno == EACCES || errno == EPERM)) {
      throw Failure("无法读取备份包元数据。")
    }
    // A file-only security scope may allow reading library.json but not listing its parent.
    let listFD = openat(root, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard listFD >= 0 else {
      if fileOnly { return try packageName(meta: meta, candidates: []) }
      throw Failure("无法查看备份文件夹。")
    }
    guard let stream = fdopendir(listFD) else { close(listFD); throw Failure("无法查看备份文件夹。") }
    defer { closedir(stream) }
    var candidates = Set<String>()
    while true {
      errno = 0
      guard let item = readdir(stream) else {
        if errno != 0 && !(fileOnly && (errno == EACCES || errno == EPERM)) { throw Failure("备份目录读取失败。") }
        break
      }
      let name = withUnsafePointer(to: &item.pointee.d_name) { pointer in
        pointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(validatingUTF8: $0) }
      }
      if let name, !metadata(name), name.lowercased().hasSuffix(".snippetslablibrary") {
        guard safeName(name), fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFDIR else { throw Failure("备份资料库必须是普通目录。") }
        candidates.insert(name)
      }
    }
    return try packageName(meta: meta, candidates: candidates)
  }

  private static func filenames(at root: Int32, package: String, fileOnly: Bool = false) throws -> [String] {
    var directory = dup(root)
    guard directory >= 0 else { throw Failure("无法访问附件目录。") }
    for name in [package, "Database", "Attachments"] {
      let next = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      let failure = errno
      close(directory)
      if next < 0 {
        if failure == ENOENT || (fileOnly && (failure == EACCES || failure == EPERM)) { return [] }
        throw Failure("附件目录不可访问或含符号链接。")
      }
      directory = next
    }
    guard let stream = fdopendir(directory) else { close(directory); throw Failure("无法列出附件。") }
    defer { closedir(stream) }
    var result: [String] = []
    while true {
      errno = 0
      guard let entry = readdir(stream) else {
        if errno != 0 { throw Failure("无法完整读取附件目录。") }
        break
      }
      let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
        pointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(validatingUTF8: $0) }
      }
      guard let name else { throw Failure("附件文件名不是有效 UTF-8。") }
      if name == "." || name == ".." || metadata(name) { continue }
      var info = stat()
      guard safeName(name), fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
            info.st_mode & S_IFMT == S_IFREG else { throw Failure("附件目录中含有不支持的文件。") }
      guard result.count < fileLimit else { throw LibraryBackup.Failure.capacity }
      result.append(name)
    }
    return result
  }

  private static func readFile(at root: Int32, components: [String], limit: Int) throws -> Data {
    var directory = dup(root)
    guard directory >= 0 else { throw Failure("无法访问备份文件夹。") }
    defer { close(directory) }
    for name in components.dropLast() {
      let next = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard next >= 0 else { throw Failure("无法读取附件目录，请选择完整的备份文件夹或 ZIP。") }
      close(directory)
      directory = next
    }
    guard let name = components.last, safeName(name) else { throw Failure("备份含有无效文件名。") }
    let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw Failure("缺少备份文件或未获得读取权限，请选择完整的备份文件夹或 ZIP。") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure("只支持读取普通文件。") }
    guard info.st_size >= 0, info.st_size <= limit else { throw LibraryBackup.Failure.capacity }
    var bytes = Data()
    while let block = try handle.read(upToCount: min(65536, limit - bytes.count + 1)), !block.isEmpty {
      guard block.count <= limit - bytes.count else { throw LibraryBackup.Failure.capacity }
      bytes.append(block)
    }
    guard bytes.count == info.st_size else { throw Failure("文件在读取过程中发生了变化，请重试。") }
    return bytes
  }

  static func zip(_ archive: Archive) throws -> LibraryBackup {
    var files: [String: ZIPFoundation.Entry] = [:]
    var paths = Set<String>()
    var indices: [String] = []
    for entry in archive {
      var path = entry.path
      if entry.type == .directory && path.hasSuffix("/") { path.removeLast() }
      let components = path.components(separatedBy: "/")
      guard entry.type == .directory || entry.type == .file, components.allSatisfy(safeName),
            paths.insert(path).inserted else { throw Failure("ZIP 文件含有重复、不安全或不支持的条目。") }
      guard paths.count <= fileLimit else { throw LibraryBackup.Failure.capacity }
      if components.first == "__MACOSX" || entry.type == .directory { continue }
      files[path] = entry
      if components.last == "library.json", components.count <= 2 { indices.append(path) }
    }
    guard indices.count == 1, let index = indices.first, let entry = files[index] else { throw Failure("ZIP 中需要包含一份 library.json。") }
    let prefix = String(index.dropLast("library.json".count))
    let json = try extract(entry, archive, limit: metadataLimit)
    let candidates = Set(paths.compactMap { path -> String? in
      guard path.hasPrefix(prefix), let first = path.dropFirst(prefix.count).split(separator: "/").first,
            !metadata(String(first)), first.lowercased().hasSuffix(".snippetslablibrary") else { return nil }
      return String(first)
    })
    let meta = try files[prefix + "meta.json"].map { try extract($0, archive, limit: metadataLimit) }
    let package = try packageName(meta: meta, candidates: candidates)
    let attachmentRoot = prefix + package + "/Database/Attachments/"
    let names = files.keys.filter { $0.hasPrefix(attachmentRoot) }.map { String($0.dropFirst(attachmentRoot.count)) }.filter { !metadata($0) }
    return try SnippetsLabImporter.decode(json, files: names) { name in
      guard safeName(name), let file = files[attachmentRoot + name] else { throw Failure("ZIP 中缺少附件原件。") }
      return try extract(file, archive, limit: Ledger.maximumAttachmentBytes)
    }
  }

  private static func extract(_ entry: ZIPFoundation.Entry, _ archive: Archive, limit: Int) throws -> Data {
    guard entry.uncompressedSize <= UInt64(limit) else { throw LibraryBackup.Failure.capacity }
    var bytes = Data()
    let crc = try archive.extract(entry) { chunk in
      guard chunk.count <= Int(entry.uncompressedSize) - bytes.count else { throw LibraryBackup.Failure.capacity }
      bytes.append(chunk)
    }
    guard bytes.count == entry.uncompressedSize && crc == entry.checksum else { throw LibraryBackup.Failure.checksum }
    return bytes
  }
}

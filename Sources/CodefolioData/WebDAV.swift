import Foundation

public struct WebDAVSettings: Codable, Equatable {
  public let address: String
  public let username: String

  fileprivate func directoryURL() throws -> URL {
    guard let parts = URLComponents(string: address),
          let host = parts.host, !host.isEmpty,
          parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
          let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let directory = parts.url else { throw WebDAVError.invalidEndpoint }
    return directory
  }

  func pointsToSameDirectory(as other: Self) -> Bool {
    guard let directory = try? directoryURL(), let otherDirectory = try? other.directoryURL() else { return false }
    return directory.appendingPathComponent("", isDirectory: true) ==
      otherDirectory.appendingPathComponent("", isDirectory: true)
  }

  func resolvingRoot(preserving existing: Self? = nil) throws -> (settings: Self, createDirectory: Bool) {
    let directory = try directoryURL()
    let path = directory.path(percentEncoded: true)
    guard path.isEmpty || path == "/" else { return (self, false) }

    // A saved root can already contain a library from an earlier version.
    if let existing, pointsToSameDirectory(as: existing) {
      return (Self(address: existing.address, username: username), false)
    }

    let defaultDirectory = directory.appendingPathComponent("Codefolio", isDirectory: true)
    return (Self(address: defaultDirectory.absoluteString, username: username), true)
  }
}

enum WebDAVError: LocalizedError, Equatable {
  case invalidEndpoint, credentials, missingLibrary, invalidLibrary, missingETag, busy
  case createDirectoryFailed(Int), legacyChanged
  var errorDescription: String? {
    switch self {
    case .invalidEndpoint: "请输入有效的 HTTP 或 HTTPS WebDAV 目录地址。"
    case .credentials: "请填写有效的 WebDAV 用户名和密码。"
    case .missingLibrary: "WebDAV 资料库文件已移除。请检查原目录。"
    case .invalidLibrary: "WebDAV 目录中已有无法读取的 Codefolio 资料库文件。"
    case .missingETag: "服务器未提供可用于安全同步的强 ETag。"
    case .busy: "WebDAV 上有其他设备正在写入。稍后将重试。"
    case .legacyChanged: "旧版客户端已在同一目录写入另一份同步数据。请暂停旧版同步，保留两份文件，核对并合并差异后再继续。"
    case .createDirectoryFailed(let status): "无法创建 WebDAV 的 Codefolio 目录（HTTP \(status)）。请检查目录权限。"
    }
  }
}

struct WebDAVSnapshot: Codable {
  var format = "codefolio-webdav-1"
  var library = identifier()
  var revision = 0
  var entries: [String: Entry] = [:]
  var lastOperations: [String: String] = [:]
  var legacyETag: String?

  func validate(bound: String?) throws {
    guard format == "codefolio-webdav-1", UUID(uuidString: library) != nil,
          revision >= 0, revision < Int.max else { throw WebDAVError.invalidLibrary }
    if let bound, bound != library { throw LibraryError.wrongLibrary }
    guard legacyETag.map(WebDAVClient.isStrongTag) ?? true,
          lastOperations.allSatisfy({ entries[$0.key] != nil && !$0.value.isEmpty }) else { throw WebDAVError.invalidLibrary }
    guard entries.allSatisfy({ key, entry in
      guard key == entry.id, UUID(uuidString: key)?.uuidString.lowercased() == key,
            entry.fragments.allSatisfy({ UUID(uuidString: $0.id)?.uuidString.lowercased() == $0.id }),
            let version = entry.version else { return false }
      return version > 0 && version <= revision
    }) else { throw WebDAVError.invalidLibrary }
  }

  mutating func accept(_ request: Outbox) throws -> Acknowledgement {
    let id = request.document.id
    let current = entries[id]
    if let current {
      var comparable = current
      comparable.version = nil
      if lastOperations[id] == request.operation || comparable == request.document {
        return Acknowledgement(status: "ok", document: current)
      }
    }
    guard (current?.version ?? 0) == request.base else {
      return Acknowledgement(status: "conflict", document: current)
    }
    guard revision < Int.max - 1 else { throw WebDAVError.invalidLibrary }
    revision += 1
    var saved = request.document
    saved.version = revision
    entries[id] = saved
    lastOperations[id] = request.operation
    return Acknowledgement(status: "ok", document: saved)
  }
}

struct WebDAVClient {
  private static let maximumLegacyBytes = 100 * 1024 * 1024
  private let directory: URL
  private let url: URL
  private let legacyURL: URL
  private let authorization: String
  private let session: URLSession

  init(settings: WebDAVSettings, password: String) throws {
    directory = try settings.directoryURL()
    guard !settings.username.isEmpty, !password.isEmpty, !settings.username.contains(":"),
          settings.username.rangeOfCharacter(from: .controlCharacters) == nil else { throw WebDAVError.credentials }
    url = directory.appendingPathComponent("codefolio-library.codefoliolibrary")
    legacyURL = directory.appendingPathComponent("codefolio-library-v1.json")
    authorization = "Basic " + Data("\(settings.username):\(password)".utf8).base64EncodedString()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 25
    configuration.timeoutIntervalForResource = 80
    session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
  }

  private func request(at url: URL) -> URLRequest {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
    return request
  }

  fileprivate static func isStrongTag(_ tag: String) -> Bool {
    tag.first == "\"" && tag.last == "\"" && tag.count > 2 &&
      tag.dropFirst().dropLast().utf8.allSatisfy { $0 == 0x21 || ($0 >= 0x23 && $0 != 0x7f) }
  }

  private func download<T>(at address: URL, limit: Int, decode: (URL) throws -> T) async throws -> (T, String)? {
    for attempt in 0..<2 {
      let (file, response) = try await session.download(for: request(at: address))
      defer { try? FileManager.default.removeItem(at: file) }
      guard let response = response as? HTTPURLResponse else { throw LibraryError.invalidReply }
      if response.statusCode == 404 { return nil }
      guard response.statusCode == 200 else { throw LibraryError.http(response.statusCode) }
      let tag = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespaces) ?? ""
      if attempt == 0, tag.hasPrefix("W/") {
        try await Task.sleep(for: .milliseconds(1_250))
        continue
      }
      guard Self.isStrongTag(tag) else { throw WebDAVError.missingETag }
      guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize.map({ $0 <= limit }) == true else {
        throw LibraryError.oversized
      }
      return try (decode(file), tag)
    }
    throw WebDAVError.missingETag
  }

  private func checkLegacyFile(expected tag: String?) async throws {
    var req = request(at: legacyURL)
    if let tag { req.setValue(tag, forHTTPHeaderField: "If-None-Match") }
    req.httpMethod = "HEAD"
    let (_, head) = try await session.data(for: req)
    guard var response = head as? HTTPURLResponse else { throw LibraryError.invalidReply }
    if [405, 501].contains(response.statusCode) {
      req.httpMethod = "GET"
      let (temporaryFile, get) = try await session.download(for: req)
      defer { try? FileManager.default.removeItem(at: temporaryFile) }
      guard let http = get as? HTTPURLResponse else { throw LibraryError.invalidReply }
      response = http
    }
    if response.statusCode == 404 || (response.statusCode == 304 && tag != nil) { return }
    guard response.statusCode == 200 else { throw LibraryError.http(response.statusCode) }
    guard let tag, response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespaces) == tag else {
      throw WebDAVError.legacyChanged
    }
  }

  private func put(_ snapshot: WebDAVSnapshot, ifMatch tag: String?) async throws -> Bool {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try LibraryBackup.writeWebDAV(snapshot, to: file)
    guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize.map({ $0 <= LibraryBackup.maximumArchiveBytes }) == true else {
      throw LibraryError.oversized
    }
    var request = request(at: url)
    request.httpMethod = "PUT"
    request.setValue("application/zip", forHTTPHeaderField: "Content-Type")
    request.setValue(tag ?? "*", forHTTPHeaderField: tag == nil ? "If-None-Match" : "If-Match")
    let (_, response) = try await session.upload(for: request, fromFile: file)
    guard let response = response as? HTTPURLResponse else { throw LibraryError.invalidReply }
    if response.statusCode == 412 { return false }
    guard [200, 201, 204].contains(response.statusCode) else { throw LibraryError.http(response.statusCode) }
    return true
  }

  private func makeCollection() async throws {
    var request = request(at: directory)
    request.httpMethod = "MKCOL"
    let (_, response) = try await session.data(for: request)
    guard let response = response as? HTTPURLResponse else { throw LibraryError.invalidReply }
    // A peer may have created the directory between PUT and MKCOL.
    guard [201, 405].contains(response.statusCode) else {
      throw WebDAVError.createDirectoryFailed(response.statusCode)
    }
  }

  private func load(bound: String?, minimumRevision: Int, createDirectory: Bool = false) async throws -> (snapshot: WebDAVSnapshot, tag: String) {
    var mayCreateDirectory = createDirectory
    for _ in 0..<4 {
      if let (package, tag) = try await download(at: url, limit: LibraryBackup.maximumArchiveBytes, decode: LibraryBackup.readForWebDAV) {
        let snapshot = package.snapshot
        try snapshot.validate(bound: bound)
        guard snapshot.revision >= minimumRevision else { throw LibraryError.invalidReply }
        try await checkLegacyFile(expected: snapshot.legacyETag)
        if !package.needsInitialization { return (snapshot, tag) }
        // A portable backup placed in an unbound directory becomes a sync library exactly once.
        guard bound == nil else { throw LibraryError.wrongLibrary }
        _ = try await put(snapshot, ifMatch: tag)
        continue
      }
      var candidate = WebDAVSnapshot()
      if let (legacy, tag) = try await download(at: legacyURL, limit: Self.maximumLegacyBytes, decode: { file in
        try JSONDecoder().decode(WebDAVSnapshot.self, from: Data(contentsOf: file))
      }) {
        candidate = legacy
        candidate.legacyETag = tag
        try candidate.validate(bound: bound)
        guard candidate.revision >= minimumRevision else { throw LibraryError.invalidReply }
      } else if bound != nil {
        throw WebDAVError.missingLibrary
      }
      do {
        _ = try await put(candidate, ifMatch: nil)
      } catch LibraryError.http(let status) where mayCreateDirectory && [404, 409].contains(status) {
        try await makeCollection()
        mayCreateDirectory = false
      }
    }
    throw WebDAVError.busy
  }

  func connect(bound: String?, minimumRevision: Int = 0, createDirectory: Bool = false) async throws -> String {
    try await load(bound: bound, minimumRevision: minimumRevision, createDirectory: createDirectory).snapshot.library
  }

  func exchange(_ operations: [Outbox], library: String,
                minimumRevision: Int = 0) async throws -> (WebDAVSnapshot, [Acknowledgement]) {
    for _ in 0..<4 {
      let loaded = try await load(bound: library, minimumRevision: minimumRevision)
      var snapshot = loaded.snapshot
      let revision = snapshot.revision
      var replies: [Acknowledgement] = []
      for operation in operations { replies.append(try snapshot.accept(operation)) }
      if snapshot.revision == revision { return (snapshot, replies) }
      if try await put(snapshot, ifMatch: loaded.tag) { return (snapshot, replies) }
    }
    throw WebDAVError.busy
  }

  func close() { session.finishTasksAndInvalidate() }
}

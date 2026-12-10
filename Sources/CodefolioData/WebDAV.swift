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
  case createDirectoryFailed(Int)
  var errorDescription: String? {
    switch self {
    case .invalidEndpoint: "请输入有效的 HTTP 或 HTTPS WebDAV 目录地址。"
    case .credentials: "请填写有效的 WebDAV 用户名和密码。"
    case .missingLibrary: "WebDAV 资料库文件已移除。请检查原目录。"
    case .invalidLibrary: "WebDAV 目录中已有无法读取的 Codefolio 资料库文件。"
    case .missingETag: "服务器未提供可用于安全同步的强 ETag。"
    case .busy: "WebDAV 上有其他设备正在写入。稍后将重试。"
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

  func validate(bound: String?) throws {
    guard format == "codefolio-webdav-1", UUID(uuidString: library) != nil,
          revision >= 0, revision < Int.max else { throw WebDAVError.invalidLibrary }
    if let bound, bound != library { throw LibraryError.wrongLibrary }
    guard entries.allSatisfy({ key, entry in
      guard key == entry.id, UUID(uuidString: key) != nil, let version = entry.version else { return false }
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
  private static let maximumBytes = 100 * 1024 * 1024
  private let directory: URL
  private let url: URL
  private let authorization: String
  private let session: URLSession

  init(settings: WebDAVSettings, password: String) throws {
    directory = try settings.directoryURL()
    guard !settings.username.isEmpty, !password.isEmpty, !settings.username.contains(":"),
          settings.username.rangeOfCharacter(from: .controlCharacters) == nil else { throw WebDAVError.credentials }
    url = directory.appendingPathComponent("codefolio-library-v1.json")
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

  private func load(retryFreshTag: Bool = true) async throws -> (snapshot: WebDAVSnapshot, tag: String)? {
    let (file, response) = try await session.download(for: request(at: url))
    defer { try? FileManager.default.removeItem(at: file) }
    guard let response = response as? HTTPURLResponse else { throw LibraryError.invalidReply }
    if response.statusCode == 404 { return nil }
    guard response.statusCode == 200 else { throw LibraryError.http(response.statusCode) }
    let receivedTag = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespaces)
    if retryFreshTag, receivedTag?.hasPrefix("W/") == true {
      // Some servers emit a weak tag for one second after writing a file.
      try await Task.sleep(for: .milliseconds(1_250))
      return try await load(retryFreshTag: false)
    }
    guard let etag = receivedTag,
          etag.first == "\"", etag.last == "\"", etag.count > 2,
          !etag.dropFirst().dropLast().contains("\"") else { throw WebDAVError.missingETag }
    let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size <= Self.maximumBytes else { throw LibraryError.oversized }
    guard let snapshot = try? JSONDecoder().decode(WebDAVSnapshot.self, from: Data(contentsOf: file)) else {
      throw WebDAVError.invalidLibrary
    }
    return (snapshot, etag)
  }

  private func put(_ snapshot: WebDAVSnapshot, ifMatch tag: String?) async throws -> Bool {
    var request = request(at: url)
    request.httpMethod = "PUT"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(tag ?? "*", forHTTPHeaderField: tag == nil ? "If-None-Match" : "If-Match")
    let payload = try Ledger.encode(snapshot)
    guard payload.count <= Self.maximumBytes else { throw LibraryError.oversized }
    let (_, response) = try await session.upload(for: request, from: payload)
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

  func connect(bound: String?, createDirectory: Bool = false) async throws -> String {
    var mayCreateDirectory = createDirectory
    for _ in 0..<4 {
      if let (found, _) = try await load() {
        try found.validate(bound: bound)
        return found.library
      }
      guard bound == nil else { throw WebDAVError.missingLibrary }
      do {
        _ = try await put(WebDAVSnapshot(), ifMatch: nil)
      } catch LibraryError.http(let status) where mayCreateDirectory && [404, 409].contains(status) {
        try await makeCollection()
        mayCreateDirectory = false
      }
    }
    throw WebDAVError.busy
  }

  func exchange(_ operations: [Outbox], library: String,
                minimumRevision: Int = 0) async throws -> (WebDAVSnapshot, [Acknowledgement]) {
    for _ in 0..<4 {
      guard let loaded = try await load() else { throw WebDAVError.missingLibrary }
      var snapshot = loaded.snapshot
      try snapshot.validate(bound: library)
      let revision = snapshot.revision
      guard revision >= minimumRevision else { throw LibraryError.invalidReply }
      var replies: [Acknowledgement] = []
      for operation in operations { replies.append(try snapshot.accept(operation)) }
      if snapshot.revision == revision { return (snapshot, replies) }
      if try await put(snapshot, ifMatch: loaded.tag) { return (snapshot, replies) }
    }
    throw WebDAVError.busy
  }

  func close() { session.finishTasksAndInvalidate() }
}

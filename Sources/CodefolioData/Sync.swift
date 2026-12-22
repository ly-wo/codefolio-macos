import Combine
import Foundation
import Security

final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

private struct Identity: Decodable {
  let library: String
  let protocolVersion: Int
  enum CodingKeys: String, CodingKey { case library; case protocolVersion = "protocol" }
}

private struct ChangePage: Decodable { let documents: [Entry] }

public struct SyncAPI {
  private let endpoint: URL
  private let token: String
  private let session: URLSession

  public init(address: String, token: String) throws {
    guard let parsed = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
          let host = parsed.host?.lowercased(), !host.isEmpty, parsed.user == nil, parsed.password == nil,
          parsed.query == nil, parsed.fragment == nil,
          parsed.scheme == "https" || (parsed.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)),
          let endpoint = parsed.url else { throw LibraryError.invalidEndpoint }
    let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard token.utf8.count >= 32, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
      throw LibraryError.invalidToken
    }
    self.token = token
    self.endpoint = endpoint
    let settings = URLSessionConfiguration.ephemeral
    settings.timeoutIntervalForRequest = 20
    settings.timeoutIntervalForResource = 25
    session = URLSession(configuration: settings, delegate: NoRedirect(), delegateQueue: nil)
  }

  private func request<T: Decodable>(_ path: String, library: String? = nil,
                                     after: Int? = nil, data: Data? = nil) async throws -> T {
    var url = URLComponents(url: endpoint.appendingPathComponent("v1").appendingPathComponent(path),
                            resolvingAgainstBaseURL: false)!
    if let after { url.queryItems = [URLQueryItem(name: "after", value: String(after))] }
    var request = URLRequest(url: url.url!)
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    if let library { request.setValue(library, forHTTPHeaderField: "X-Codefolio-Library") }
    if let data {
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = data
    }
    let (bytes, response) = try await session.data(for: request)
    guard let response = response as? HTTPURLResponse else { throw LibraryError.invalidReply }
    guard response.statusCode == 200 else { throw LibraryError.http(response.statusCode) }
    guard bytes.count <= 22 * 1024 * 1024 else { throw LibraryError.oversized }
    return try JSONDecoder().decode(T.self, from: bytes)
  }

  public func identify(bound: String?) async throws -> String {
    let identity: Identity = try await request("library")
    guard identity.protocolVersion == 1, !identity.library.isEmpty else { throw LibraryError.invalidReply }
    if let bound, bound != identity.library { throw LibraryError.wrongLibrary }
    return identity.library
  }

  public func push(_ operation: Outbox, library: String) async throws -> Acknowledgement {
    try await request("push", library: library, data: Ledger.encode(operation))
  }

  public func changes(after cursor: Int, library: String) async throws -> [Entry] {
    let page: ChangePage = try await request("changes", library: library, after: cursor)
    return page.documents
  }

  public func close() { session.finishTasksAndInvalidate() }
}

package enum Vault {
  static func query(_ service: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
     kSecAttrAccount as String: "sync-token"]
  }
  package static func get(_ service: String) -> String? {
    var item = query(service)
    item[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
          let data = result as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }
  package static func remove(_ service: String) throws {
    let status = SecItemDelete(query(service) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
  }

  package static func set(_ token: String, service: String) throws {
    var item = query(service)
    let data = Data(token.utf8)
    let update = [kSecValueData as String: data]
    let result = SecItemUpdate(item as CFDictionary, update as CFDictionary)
    if result == errSecSuccess { return }
    if result == errSecItemNotFound {
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      if SecItemAdd(item as CFDictionary, nil) == errSecSuccess { return }
    }
    throw NSError(domain: NSOSStatusErrorDomain, code: Int(result))
  }
}

@MainActor
public final class LibraryModel: ObservableObject {
  @Published public private(set) var ledger = Ledger() {
    didSet { cachedListing = nil }
  }
  private var cachedListing: LibraryListing?
  @Published public var error: String?
  @Published public private(set) var busy = false
  @Published public private(set) var syncError: String?
  @Published public private(set) var libraryURL: URL
  public let defaultLibraryURL: URL
  // Local-only permission. Never encoded into Ledger, backups, or sync payloads.
  @Published package private(set) var assistantScope = AssistantScope()
  @Published package private(set) var librarySession = UUID()
  private var scopeKey: String { service + ".assistant." + libraryURL.standardizedFileURL.path }

  package func authorizeAssistant(_ scope: AssistantScope) {
    assistantScope = scope
    if let data = try? JSONEncoder().encode(scope) { UserDefaults.standard.set(data, forKey: scopeKey) }
  }

  private let locationKey: String?
  private let service: String
  private var readable = true
  private var requested = false

  public init(service: String, path: URL? = nil) {
    self.service = service
    let directory = URL.applicationSupportDirectory.appending(path: "Codefolio Native", directoryHint: .isDirectory)
    let defaultFile = directory.appending(path: "main.codefoliodb")
    defaultLibraryURL = path.map(Self.databaseURL) ?? defaultFile
    locationKey = path == nil ? service + ".libraryLocation" : nil
    let savedPath = locationKey.flatMap { UserDefaults.standard.string(forKey: $0) }
    let files = FileManager.default
    let legacy = directory.appending(path: "library.json")
    let selected = savedPath.map { URL(fileURLWithPath: $0) } ?? path ??
      (!files.fileExists(atPath: defaultFile.path) && files.fileExists(atPath: legacy.path) ? legacy : defaultFile)
    libraryURL = selected
    do {
      let exists = files.fileExists(atPath: selected.path)
      if savedPath != nil && !exists { throw CocoaError(.fileNoSuchFile) }
      let destination = Self.databaseURL(selected)
      if selected.pathExtension.lowercased() == "json", exists {
        let old = try Ledger.load(at: selected)
        if files.fileExists(atPath: destination.path) {
          // A previous launch may have finished the conversion before recording the new location.
          var restored = try LibraryDatabase.read(destination)
          let revision = restored.diskRevision
          restored.diskRevision = nil
          guard restored == old else { throw CocoaError(.fileWriteFileExists) }
          restored.diskRevision = revision
          ledger = restored
        } else {
          ledger = try LibraryDatabase.create(old, at: destination)
        }
      } else if files.fileExists(atPath: destination.path) {
        ledger = try LibraryDatabase.read(destination)
      } else {
        ledger = try LibraryDatabase.create(Ledger(), at: destination)
      }
      remember(destination)
    } catch {
      readable = false
      self.error = "无法打开资料库。" + error.localizedDescription
    }
  }

  private static func databaseURL(_ url: URL) -> URL {
    guard url.pathExtension.lowercased() == "json" else { return url }
    if url.lastPathComponent == "library.json" {
      return url.deletingLastPathComponent().appending(path: "main.codefoliodb")
    }
    return url.deletingPathExtension().appendingPathExtension(Ledger.fileExtension)
  }

  private func remember(_ url: URL) {
    if let locationKey { UserDefaults.standard.set(url.path, forKey: locationKey) }
    libraryURL = url
    librarySession = UUID()
    assistantScope = UserDefaults.standard.data(forKey: scopeKey)
      .flatMap { try? JSONDecoder().decode(AssistantScope.self, from: $0) } ?? AssistantScope()
  }

  public func openLibrary(at url: URL) throws {
    guard !busy else { throw CocoaError(.fileLocking) }
    guard url.isFileURL, url.pathExtension.lowercased() == Ledger.fileExtension else {
      throw LibraryDatabase.Failure.invalid
    }
    var loaded = try LibraryDatabase.read(url)
    if url.standardizedFileURL != libraryURL.standardizedFileURL, loaded.syncDisabled != true,
       loaded.webDAV != nil || loaded.endpoint != nil {
      // A portable document cannot authorize using this Mac's credentials with an endpoint it supplied.
      let previous = loaded
      loaded.syncDisabled = true
      try loaded.write(at: url, previous: previous)
    }
    readable = true
    requested = false
    error = nil
    syncError = nil
    ledger = loaded
    remember(url.standardizedFileURL)
  }

  public var listing: LibraryListing {
    if let cachedListing { return cachedListing }
    let listing = LibraryListing(ledger.entries)
    cachedListing = listing
    return listing
  }

  public var entries: [Entry] { listing.entries }

  private func commit(_ change: (inout Ledger) throws -> Void) throws {
    guard readable else { throw CocoaError(.fileReadCorruptFile) }
    var draft = ledger
    try change(&draft)
    try draft.write(at: libraryURL, previous: ledger)
    ledger = draft
  }

  @discardableResult
  public func save(_ entry: Entry, originallyModified: String? = nil, keepAsConflict: Bool = false) -> Bool {
    do {
      var draft = entry
      let current = ledger.entries[entry.id]
      if keepAsConflict || (originallyModified != nil && current != nil && current?.modified != originallyModified) {
        draft = entry.withNewIdentity()
        draft.conflictOf = entry.id
        while draft.title.utf16.count > 248 { draft.title.removeLast() }
        draft.title += "（冲突副本）"
      }
      try commit { try $0.save(draft) }
      Task { await sync() }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  public func importBackup(_ data: Data) throws -> Int {
    try importBackup(LibraryBackup.readLegacy(data))
  }

  public func importBackup(_ backup: LibraryBackup) throws -> Int {
    var count = 0
    try commit { count = try $0.importBackup(backup) }
    Task { await sync() }
    return count
  }

  @discardableResult
  public func updateSnippets(in ids: Set<String>, change: (inout Entry) -> Void) -> Bool {
    let drafts = ids.sorted().compactMap { id -> Entry? in
      guard let entry = ledger.entries[id], entry.kind == "snippet" else { return nil }
      var draft = entry
      change(&draft)
      return draft == entry ? nil : draft
    }
    guard !drafts.isEmpty else { return true }
    do {
      try commit { ledger in
        for draft in drafts { try ledger.save(draft) }
      }
      Task { await sync() }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  @discardableResult
  public func updateTags(in ids: Set<String>? = nil, change: ([String]) -> [String]) -> Bool {
    let candidates = ids.map { $0.compactMap { ledger.entries[$0] } } ?? Array(ledger.entries.values)
    let drafts = candidates.compactMap { entry -> Entry? in
      guard entry.kind == "snippet", ids == nil || !entry.deleted else { return nil }
      let tags = change(entry.tags)
      guard tags != entry.tags else { return nil }
      var draft = entry
      draft.tags = tags
      return draft
    }
    guard !drafts.isEmpty else { return true }
    do {
      try commit { ledger in
        for draft in drafts { try ledger.saveTagChanges(draft) }
      }
      Task { await sync() }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  public var status: String {
    if busy { return "正在同步" }
    if syncError != nil { return "同步失败" }
    if !hasSyncConnection { return "仅本机" }
    if ledger.syncPaused == true { return "自动同步已暂停" }
    return ledger.queue.isEmpty ? "已连接" : "\(ledger.queue.count) 项待同步"
  }

  public var hasSyncConnection: Bool { ledger.syncDisabled != true && (ledger.endpoint != nil || ledger.webDAV != nil) }

  public func relocateLibrary(to directory: URL) throws {
    guard readable, !busy else { throw CocoaError(.fileWriteUnknown) }
    let target = directory.appending(path: defaultLibraryURL.lastPathComponent).standardizedFileURL
    guard target != libraryURL.standardizedFileURL else { return }
    let manager = FileManager.default
    guard !manager.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    try manager.moveItem(at: libraryURL, to: target)
    remember(target)
  }

  public func restoreBackup(_ data: Data) throws -> Int {
    try restoreBackup(LibraryBackup.readLegacy(data))
  }

  public func restoreBackup(_ backup: LibraryBackup) throws -> Int {
    var count = 0
    try commit { count = try $0.restoreBackup(backup) }
    librarySession = UUID()
    authorizeAssistant(AssistantScope())
    Task { await sync() }
    return count
  }

  public func setSyncPaused(_ value: Bool) {
    do {
      try commit { $0.syncPaused = value }
      if !value { Task { await sync() } }
    } catch { self.error = error.localizedDescription }
  }

  public func disconnectSync() {
    guard hasSyncConnection, !busy else { return }
    do {
      try commit { $0.syncDisabled = true }
      syncError = nil
      if ledger.webDAV != nil, let library = ledger.library { try Vault.remove(webDAVService(library)) }
      else { try Vault.remove(service) }
    } catch { self.error = error.localizedDescription }
  }

  public func connectWebDAV(address: String, username: String, password: String) async {
    guard !busy else { return }
    busy = true
    do {
      let entered = WebDAVSettings(address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                  username: username.trimmingCharacters(in: .whitespacesAndNewlines))
      let (settings, createDirectory) = try entered.resolvingRoot(preserving: ledger.webDAV)
      let client = try WebDAVClient(settings: settings, password: password)
      defer { client.close() }
      let sameDirectory = ledger.webDAV?.pointsToSameDirectory(as: settings) == true
      let id = try await client.connect(bound: sameDirectory ? ledger.library : nil,
                                        minimumRevision: sameDirectory ? ledger.cursor : 0, createDirectory: createDirectory)
      try Vault.set(password, service: webDAVService(id))
      try commit {
        if $0.webDAV == nil || $0.library != id { try $0.resetRemoteVersions() }
        $0.library = id
        $0.endpoint = nil
        $0.webDAV = settings
        $0.syncPaused = nil
        $0.syncDisabled = nil
      }
      error = nil
    } catch { self.error = error.localizedDescription }
    busy = false
    await sync()
  }

  public func connect(address: String, token: String) async {
    guard !busy else { return }
    busy = true
    do {
      let api = try SyncAPI(address: address, token: token)
      defer { api.close() }
      let id = try await api.identify(bound: ledger.webDAV == nil ? ledger.library : nil)
      try Vault.set(token.trimmingCharacters(in: .whitespacesAndNewlines), service: service)
      try commit {
        if $0.webDAV != nil { try $0.resetRemoteVersions() }
        $0.webDAV = nil
        $0.library = id
        $0.endpoint = address.trimmingCharacters(in: .whitespacesAndNewlines)
        $0.syncPaused = nil
        $0.syncDisabled = nil
      }
      self.error = nil
    } catch { self.error = error.localizedDescription }
    busy = false
    await sync()
  }

  public func sync(force: Bool = false) async {
    guard hasSyncConnection else { return }
    guard force || ledger.syncPaused != true else { return }
    if busy { requested = true; return }
    if let settings = ledger.webDAV {
      await syncWebDAV(settings)
      return
    }
    guard let address = ledger.endpoint else { return }
    guard let token = Vault.get(service) else {
      syncError = "请重新输入同步密钥。"
      return
    }
    busy = true
    requested = false
    defer {
      busy = false
      if requested { Task { await sync() } }
    }
    do {
      let api = try SyncAPI(address: address, token: token)
      defer { api.close() }
      let id = try await api.identify(bound: ledger.library)
      for _ in 0..<128 {
        guard !ledger.queue.isEmpty else { break }
        var request: Outbox?
        try commit { request = $0.next() }
        guard let request else { break }
        let reply = try await api.push(request, library: id)
        try commit { try $0.acknowledge(request, reply) }
      }
      for _ in 0..<256 {
        let previous = ledger.cursor
        let page = try await api.changes(after: previous, library: id)
        guard !page.isEmpty else { break }
        try commit {
          try $0.merge(page)
          guard $0.cursor > previous else { throw LibraryError.invalidReply }
        }
      }
      try commit { $0.lastSync = .now }
      syncError = nil
    } catch { syncError = error.localizedDescription }
  }

  private func webDAVService(_ id: String) -> String { service + ".webdav." + id }

  private func syncWebDAV(_ settings: WebDAVSettings) async {
    guard let library = ledger.library, let password = Vault.get(webDAVService(library)) else {
      syncError = "请重新输入 WebDAV 密码。"
      return
    }
    busy = true
    requested = false
    defer {
      busy = false
      if requested { Task { await sync() } }
    }
    do {
      let client = try WebDAVClient(settings: settings, password: password)
      defer { client.close() }
      for _ in 0..<8 {
        var requests: [Outbox] = []
        if !ledger.queue.isEmpty { try commit { requests = $0.prepareWebDAVBatch() } }
        let (snapshot, replies) = try await client.exchange(requests, library: library, minimumRevision: ledger.cursor)
        try commit { draft in
          for (request, reply) in zip(requests, replies) { try draft.acknowledge(request, reply) }
          try draft.merge(snapshot.entries.values.filter { ($0.version ?? 0) > draft.cursor })
          draft.lastSync = .now
        }
        if ledger.queue.isEmpty { break }
      }
      syncError = nil
    } catch { syncError = error.localizedDescription }
  }
}

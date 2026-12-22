import AppKit
import CryptoKit
import Foundation
import Network
import Security

// Local desktop registration: https://developers.openai.com/siwc/token-sharing-open-source
// Never reuse another client's ID, credentials or browser cookies.
enum ChatGPTLoginFailure: LocalizedError, Equatable {
  case unavailable, busy, browser, callback, denied, timeout, account, identity, noPlan, keychain, expired
  case offline, rejected, unconfirmed, needsLogin

  static func tokenEndpointError(_ response: Data) -> Self {
    guard let fields = try? JSONSerialization.jsonObject(with: response) as? [String: Any] else { return .rejected }
    let code = fields["error"] as? String ?? (fields["error"] as? [String: Any])?["code"] as? String
      ?? fields["code"] as? String
    switch code {
    case "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
         "refresh_token_invalidated", "refresh_token_reused":
      return .expired
    default: return .rejected
    }
  }

  var errorDescription: String? {
    switch self {
    case .unavailable: "此版本尚未开放 ChatGPT 套餐授权。"
    case .busy: "这条连接正在授权或更新，请稍后再试。"
    case .browser: "无法启动系统浏览器或本机登录回调。"
    case .callback: "登录回调无效，请重新登录。"
    case .denied: "已取消授权，未发起模型请求。"
    case .timeout: "登录等待超时，请重新登录。"
    case .account: "返回的账号与此连接不符。请为其他账号添加新连接。"
    case .identity: "无法验证 ChatGPT 身份，请重新登录。"
    case .noPlan: "已登录，尚未取得 ChatGPT 套餐使用权限。"
    case .keychain: "无法安全读取或写入本机钥匙串，请检查访问权限。"
    case .expired: "ChatGPT 授权已失效，请重新登录。"
    case .offline: "暂时无法连接 OpenAI，未切换到其他服务。"
    case .rejected: "OpenAI 未接受本次授权，请核对账号和应用的接入资格。"
    case .unconfirmed: "已在本机退出。远端撤销未确认，请在 ChatGPT 设置中检查应用授权。"
    case .needsLogin: "请先使用 ChatGPT 登录。"
    }
  }
}

private typealias AuthError = ChatGPTLoginFailure

private extension Data {
  var oauthBase64: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }
  init(urlBase64 value: String) throws {
    let text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    guard !text.isEmpty, let data = Data(base64Encoded: text + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4))
    else { throw AuthError.identity }
    self = data
  }
}

struct ChatGPTLoginAttempt {
  static let issuer = "https://auth.openai.com"
  static let resource = "https://api.openai.com/v1"
  static let registration = "dynamic_agent_client"
  static let permission = "chatgpt.tokens.use.direct"
  let client: String?
  let hostID: String
  let state = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).oauthBase64 }
  let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).oauthBase64 }
  let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).oauthBase64 }

  struct Callback {
    let code: String
    let client: String
    let redirectURI: String
  }

  func browserURL(redirect: String, hint: String?, reconsent: Bool) throws -> URL {
    var components = URLComponents(string: Self.issuer + "/api/accounts/authorize")!
    var query = [
      "client_id": client ?? Self.registration, "ext_agent_host_id": hostID,
      "response_type": "code", "redirect_uri": redirect, "state": state, "nonce": nonce,
      "scope": "openid profile email offline_access resource.invoke " + Self.permission,
      "resource": Self.resource, "code_challenge_method": "S256",
      "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).oauthBase64
    ]
    if client == nil { query["agent_name_hint"] = "Codefolio" }
    else if let hint { query["id_token_hint"] = hint }
    if reconsent { query["prompt"] = "consent" }
    components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
    guard let url = components.url else { throw AuthError.browser }
    return url
  }

  // Ignore unrelated browser requests and callbacks for stale attempts without consuming this flow.
  func parse(target: String, redirect: String) throws -> Callback? {
    guard target.hasPrefix("/auth/callback?"), let parts = URLComponents(string: target),
          parts.fragment == nil, let fields = parts.queryItems else { return nil }
    func unique(_ name: String) -> String? {
      let values = fields.filter { $0.name == name }
      return values.count == 1 ? values[0].value : nil
    }
    guard unique("state") == state else { return nil }
    if fields.contains(where: { $0.name == "error" }) {
      throw unique("error") == "access_denied" ? AuthError.denied : AuthError.rejected
    }
    let issued = fields.contains(where: { $0.name == "client_id" }) ? unique("client_id") : client
    guard let issued, !issued.isEmpty, issued != Self.registration,
          let code = unique("code"), !code.isEmpty else { throw AuthError.callback }
    guard client == nil || client == issued else { throw AuthError.account }
    return Callback(code: code, client: issued, redirectURI: redirect)
  }
}

@MainActor
final class ChatGPTLoopback {
  private var listener: NWListener?
  private var waiter: CheckedContinuation<ChatGPTLoginAttempt.Callback, Error>?
  private var timeout: Task<Void, Never>?
  private var connections: [ObjectIdentifier: NWConnection] = [:]
  private var redirect = ""
  private let attempt: ChatGPTLoginAttempt
  private let present: @MainActor (URL) -> Bool

  init(_ attempt: ChatGPTLoginAttempt, present: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
    self.attempt = attempt
    self.present = present
  }

  func open(hint: String?, reconsent: Bool) async throws -> ChatGPTLoginAttempt.Callback {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    guard let server = try? NWListener(using: params) else { throw AuthError.browser }
    listener = server
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { pending in
        waiter = pending
        server.stateUpdateHandler = { [weak self] state in
          Task { @MainActor in
            guard let self, self.waiter != nil else { return }
            switch state {
            case .ready:
              guard let port = self.listener?.port else { self.finish(.failure(AuthError.browser)); return }
              self.redirect = "http://127.0.0.1:\(port.rawValue)/auth/callback"
              guard let url = try? self.attempt.browserURL(redirect: self.redirect, hint: hint, reconsent: reconsent),
                    self.present(url) else { self.finish(.failure(AuthError.browser)); return }
            case .failed, .waiting: self.finish(.failure(AuthError.browser))
            default: break
            }
          }
        }
        server.newConnectionHandler = { [weak self] connection in
          Task { @MainActor in
            guard let self, self.waiter != nil, self.connections.count < 8 else { connection.cancel(); return }
            self.connections[ObjectIdentifier(connection)] = connection
            connection.start(queue: .main)
            self.read(connection, Data())
          }
        }
        timeout = Task { [weak self] in
          try? await Task.sleep(for: .seconds(300))
          if !Task.isCancelled { self?.finish(.failure(AuthError.timeout)) }
        }
        server.start(queue: .main)
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.cancel() }
    }
  }

  func cancel() { finish(.failure(CancellationError())) }

  private func finish(_ result: Result<ChatGPTLoginAttempt.Callback, Error>) {
    let pending = waiter
    waiter = nil
    timeout?.cancel()
    listener?.cancel()
    listener = nil
    connections.values.forEach { $0.cancel() }
    connections.removeAll()
    pending?.resume(with: result)
  }

  private func read(_ connection: NWConnection, _ prefix: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, done, error in
      Task { @MainActor in
        guard let self, self.waiter != nil else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        var request = prefix
        if let bytes { request.append(bytes) }
        if request.count < 16384 && error == nil && !done && request.range(of: Data("\r\n\r\n".utf8)) == nil {
          self.read(connection, request)
          return
        }
        self.connections.removeValue(forKey: id)
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let row = lines.first?.split(separator: " ") ?? []
        guard request.count < 16384, row.count == 3, row[0] == "GET",
              let port = self.listener?.port, lines.contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port.rawValue)" })
        else { connection.cancel(); return }
        do {
          guard let value = try self.attempt.parse(target: String(row[1]), redirect: self.redirect) else {
            connection.cancel()
            return
          }
          self.finish(.success(value))
        } catch { self.finish(.failure(error)) }
        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n请返回 Codefolio 查看授权结果。"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
      }
    }
  }
}


// Validate OpenAI's RS256 ID token using Security.framework, never the bearer token or an untrusted key URL.
enum ChatGPTIdentity {
  static func verify(_ token: String, keys: Data, client: String, nonce: String) throws -> String {
    let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 3,
          let header = try JSONSerialization.jsonObject(with: Data(urlBase64: parts[0])) as? [String: Any],
          header["alg"] as? String == "RS256", let kid = header["kid"] as? String,
          let jwks = try JSONSerialization.jsonObject(with: keys) as? [String: Any],
          let list = jwks["keys"] as? [[String: Any]],
          let jwk = list.first(where: { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" }),
          (jwk["use"] as? String ?? "sig") == "sig",
          (jwk["alg"] as? String ?? "RS256") == "RS256",
          let n = jwk["n"] as? String, let e = jwk["e"] as? String else { throw AuthError.identity }
    // Security accepts a PKCS#1 DER public key. JWKS uses unsigned, base64url-encoded integers.
    func der(_ tag: UInt8, _ bytes: Data) -> Data {
      let count = bytes.count
      let length: [UInt8]
      if count < 128 { length = [UInt8(count)] }
      else if count < 256 { length = [0x81, UInt8(count)] }
      else { length = [0x82, UInt8(count >> 8), UInt8(count & 255)] }
      return Data([tag] + length) + bytes
    }
    func integer(_ text: String) throws -> Data {
      let raw = try Data(urlBase64: text)
      guard let first = raw.first, (1...2048).contains(raw.count) else { throw AuthError.identity }
      return der(2, first >= 128 ? Data([0]) + raw : raw)
    }
    let material = try der(0x30, integer(n) + integer(e))
    let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
    guard let key = SecKeyCreateWithData(material as CFData, attributes as CFDictionary, nil),
          SecKeyGetBlockSize(key) >= 256,
          SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                Data((parts[0] + "." + parts[1]).utf8) as CFData,
                                try Data(urlBase64: parts[2]) as CFData, nil),
          let claims = try JSONSerialization.jsonObject(with: Data(urlBase64: parts[1])) as? [String: Any],
          claims["iss"] as? String == ChatGPTLoginAttempt.issuer,
          let exp = claims["exp"] as? Double, exp > Date().timeIntervalSince1970,
          claims["nonce"] as? String == nonce, let subject = claims["sub"] as? String, !subject.isEmpty
    else { throw AuthError.identity }
    let audiences = claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]
    guard audiences.contains(client), (audiences.count == 1 && claims["azp"] == nil) || claims["azp"] as? String == client
    else { throw AuthError.identity }
    return subject
  }
}

struct ChatGPTTokenGrant: Decodable {
  let id_token: String?
  let refresh_token: String?
  let access_token: String?
  let token_type: String?
  let expires_in: Int?
  let scope: String?
}

struct ChatGPTAccountSession: Codable, Equatable {
  let client: String
  let subject: String
  var idToken: String?
  var refresh: String?
  var access: String?
  var expires: Date?
  var scopes: [String] = []
  var allowed: Bool {
    scopes.contains(ChatGPTLoginAttempt.permission) && scopes.contains("resource.invoke") && access != nil
  }

  mutating func apply(_ grant: ChatGPTTokenGrant, renewing: Bool) throws {
    if let scope = grant.scope { scopes = scope.split(separator: " ").map(String.init) }
    if !renewing { idToken = grant.id_token }
    refresh = grant.refresh_token
    if !scopes.contains(ChatGPTLoginAttempt.permission) || !scopes.contains("resource.invoke") {
      access = nil
      expires = nil
      return
    }
    guard let token = grant.access_token, !token.isEmpty, grant.token_type?.lowercased() == "bearer",
          let lifetime = grant.expires_in, lifetime > 0,
          !scopes.contains("offline_access") || !(refresh ?? "").isEmpty else { throw AuthError.rejected }
    access = token
    expires = Date().addingTimeInterval(TimeInterval(lifetime))
  }
}

private final class PlanTransport: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }

  static func request(_ path: String, form: [String: String]? = nil) async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 20
    let session = URLSession(configuration: config, delegate: PlanTransport(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: URL(string: ChatGPTLoginAttempt.issuer + path)!)
    if let form {
      request.httpMethod = "POST"
      request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      var parts = URLComponents()
      parts.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
      request.httpBody = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
    }
    let result: (Data, URLResponse)
    do { result = try await session.data(for: request) }
    catch { try Task.checkCancellation(); throw AuthError.offline }
    guard let response = result.1 as? HTTPURLResponse else { throw AuthError.offline }
    if response.statusCode == 200 { return result.0 }
    if response.statusCode >= 500 { throw AuthError.offline }
    throw AuthError.tokenEndpointError(result.0)
  }

  static func exchange(_ form: [String: String]) async throws -> ChatGPTTokenGrant {
    var values = form
    values["resource"] = ChatGPTLoginAttempt.resource
    let data = try await request("/api/accounts/oauth/token", form: values)
    guard let grant = try? JSONDecoder().decode(ChatGPTTokenGrant.self, from: data) else { throw AuthError.rejected }
    return grant
  }
}

private enum PlanKeychain {
  private static func query(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: "app.codefolio.chatgpt-plan.v1",
     kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
  }

  static func read<T: Decodable>(_ account: String) throws -> T? {
    var item = query(account)
    item[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(item as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data,
          let value = try? JSONDecoder().decode(T.self, from: data) else { throw AuthError.keychain }
    return value
  }

  static func save<T: Encodable>(_ value: T, account: String, insertOnly: Bool = false) throws {
    let data = try JSONEncoder().encode(value)
    var item = query(account)
    if !insertOnly {
      let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
      if status == errSecSuccess { return }
      if status != errSecItemNotFound { throw AuthError.keychain }
    }
    item[kSecValueData as String] = data
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess || (insertOnly && status == errSecDuplicateItem) else { throw AuthError.keychain }
  }

  static func remove(_ account: String) throws {
    let status = SecItemDelete(query(account) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw AuthError.keychain }
  }

  static func hostID() throws -> String {
    if let value: String = try read("host") { return value }
    try save("urn:uuid:" + UUID().uuidString.lowercased(), account: "host", insertOnly: true)
    guard let value: String = try read("host") else { throw AuthError.keychain }
    return value
  }

  // Serialize rotating credentials across multiple application launches. The lock holds no data.
  static func lock(_ key: String) throws -> FileHandle {
    let directory = URL.applicationSupportDirectory.appending(path: "Codefolio Native/Authorization")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fd = open(directory.appendingPathComponent(key).path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw AuthError.keychain }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw AuthError.busy }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }
}


@MainActor
final class ChatGPTAuthorization {
  // Paid or remotely hosted distributions must first confirm their separate eligibility.
  #if CODEFOLIO_DISABLE_CHATGPT_PLAN
  static let isAvailable = false
  #else
  static let isAvailable = true
  #endif
  static let shared = ChatGPTAuthorization(key: "default")
  private static var connections: [UUID: ChatGPTAuthorization] = [:]

  static func connection(_ id: UUID) -> ChatGPTAuthorization {
    if let existing = connections[id] { return existing }
    let connection = ChatGPTAuthorization(key: id.uuidString)
    connections[id] = connection
    return connection
  }

  private let key: String
  private var callback: ChatGPTLoopback?
  private var signingIn = false
  private var disconnecting = false
  private var generation = UUID()
  private var refreshTask: Task<String, Error>?
  // Do not keep bearer tokens in memory for the lifetime of a preferences view.
  private struct Status {
    let label: String
    let allowed: Bool
    init?(_ account: ChatGPTAccountSession?) {
      guard let account, account.idToken != nil else { return nil }
      label = "ChatGPT · " + String(account.client.suffix(6))
      allowed = account.allowed
    }
  }
  private lazy var known = Status(try? PlanKeychain.read(key))

  private init(key: String) { self.key = key }

  var isSignedIn: Bool { Self.isAvailable && !disconnecting && known != nil }
  var hasPlanAccess: Bool { isSignedIn && known?.allowed == true }
  var accountLabel: String? { isSignedIn ? known?.label : nil }

  private func load() throws -> ChatGPTAccountSession? {
    let value: ChatGPTAccountSession? = try PlanKeychain.read(key)
    known = Status(value)
    return value
  }

  private func save(_ value: ChatGPTAccountSession) throws {
    try PlanKeychain.save(value, account: key)
    known = Status(value)
  }

  func signIn() async throws {
    guard Self.isAvailable else { throw AuthError.unavailable }
    guard !signingIn, !disconnecting, refreshTask == nil else { throw AuthError.busy }
    signingIn = true
    defer { signingIn = false; callback = nil }
    let epoch = generation
    let original = try load()
    let host = try PlanKeychain.hostID()
    var client = original?.client
    for index in 0...1 {
      try Task.checkCancellation()
      guard epoch == generation else { throw CancellationError() }
      let attempt = ChatGPTLoginAttempt(client: client, hostID: host)
      let receiver = ChatGPTLoopback(attempt)
      callback = receiver
      let result = try await receiver.open(hint: original?.idToken, reconsent: isSignedIn && !hasPlanAccess)
      try Task.checkCancellation()
      guard epoch == generation else { throw CancellationError() }
      let grant: ChatGPTTokenGrant
      do {
        grant = try await PlanTransport.exchange([
          "grant_type": "authorization_code", "client_id": result.client, "code": result.code,
          "redirect_uri": result.redirectURI, "code_verifier": attempt.verifier
        ])
      } catch AuthError.expired where index == 0 {
        // Start over with a fresh code, state and verifier but the already issued registration.
        client = result.client
        continue
      }
      guard let idToken = grant.id_token else { throw AuthError.identity }
      let keys = try await PlanTransport.request("/.well-known/jwks.json")
      guard let subject = try? ChatGPTIdentity.verify(idToken, keys: keys, client: result.client, nonce: attempt.nonce)
      else { throw AuthError.identity }
      guard original == nil || original?.subject == subject else { throw AuthError.account }
      var next = ChatGPTAccountSession(client: result.client, subject: subject)
      try next.apply(grant, renewing: false)
      try Task.checkCancellation()
      guard epoch == generation else { throw CancellationError() }
      let lock = try PlanKeychain.lock(key)
      defer { try? lock.close() }
      guard try load() == original else { throw AuthError.busy }
      try save(next)
      guard next.allowed else { throw AuthError.noPlan }
      return
    }
    throw AuthError.expired
  }

  /// The caller may use this token only with the fixed public OpenAI plan endpoints.
  func accessToken() async throws -> String {
    try Task.checkCancellation()
    guard Self.isAvailable else { throw AuthError.unavailable }
    guard !disconnecting, !signingIn else { throw AuthError.busy }
    let epoch = generation
    let value: String
    if let refreshTask {
      value = try await refreshTask.value
    } else {
      let task = Task { try await renewIfNeeded() }
      refreshTask = task
      defer { refreshTask = nil }
      value = try await task.value
    }
    try Task.checkCancellation()
    guard epoch == generation, !disconnecting else { throw CancellationError() }
    return value
  }

  private func renewIfNeeded() async throws -> String {
    let lock = try PlanKeychain.lock(key)
    defer { try? lock.close() }
    guard var account = try load(), account.idToken != nil else { throw AuthError.needsLogin }
    guard account.allowed, let token = account.access else { throw AuthError.noPlan }
    if let expires = account.expires, expires.timeIntervalSinceNow > 90 { return token }
    do {
      guard let refresh = account.refresh else { throw AuthError.expired }
      let grant = try await PlanTransport.exchange([
        "grant_type": "refresh_token", "client_id": account.client, "refresh_token": refresh
      ])
      try account.apply(grant, renewing: true)
      try save(account)
      guard account.allowed, let updated = account.access else { throw AuthError.noPlan }
      return updated
    } catch AuthError.expired {
      try save(ChatGPTAccountSession(client: account.client, subject: account.subject))
      throw AuthError.expired
    }
  }

  private func cancelLogin() {
    generation = UUID()
    callback?.cancel()
  }

  /// Use only for an explicit local sign-out. Prefer revokeAndSignOut() for normal use.
  func signOut() throws {
    guard refreshTask == nil, !disconnecting else { throw AuthError.busy }
    cancelLogin()
    let lock = try PlanKeychain.lock(key)
    defer { try? lock.close() }
    guard let account = try load() else { return }
    try save(ChatGPTAccountSession(client: account.client, subject: account.subject))
    if account.refresh != nil { throw AuthError.unconfirmed }
  }

  func revokeAndSignOut() async throws { try await disconnect(forget: false) }

  /// Removing a profile also removes its identity mapping. Repeated removal is safe.
  func revokeAndForget() async throws { try await disconnect(forget: true) }

  private func disconnect(forget: Bool) async throws {
    guard !disconnecting else { throw AuthError.busy }
    disconnecting = true
    defer { disconnecting = false }
    cancelLogin()
    if let refreshTask { _ = await refreshTask.result }
    let lock = try PlanKeychain.lock(key)
    defer { try? lock.close() }
    guard let account = try load() else { return }
    var revoked = account.refresh == nil
    if let refresh = account.refresh {
      for attempt in 0...1 {
        do {
          // Revocation endpoint published by https://auth.openai.com/.well-known/openid-configuration
          _ = try await PlanTransport.request("/api/accounts/oauth/revoke", form: [
            "token": refresh, "token_type_hint": "refresh_token", "client_id": account.client
          ])
          revoked = true
          break
        } catch AuthError.offline where attempt == 0 {
          try? await Task.sleep(for: .seconds(1))
        } catch { break }
      }
    }
    if forget {
      try PlanKeychain.remove(key)
      known = nil
    } else {
      try save(ChatGPTAccountSession(client: account.client, subject: account.subject))
    }
    if !revoked { throw AuthError.unconfirmed }
  }
}

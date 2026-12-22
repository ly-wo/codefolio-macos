// Standalone integration checks for the app target. Run from the package root:
// swiftc Sources/CodefolioMac/ChatGPTAuthorization.swift Tests/ChatGPTAuthorizationSmoke.swift -o /tmp/codefolio-auth && /tmp/codefolio-auth
// No browser, account, keychain or external service is used.
import Foundation
import Security

@main
struct ChatGPTAuthorizationSmoke {
  static func require(_ condition: @autoclosure () throws -> Bool, line: Int = #line) rethrows {
    if try !condition() { fatalError("Check failed at \(line)") }
  }

  static func reject(_ failure: ChatGPTLoginFailure, _ action: () throws -> Void, line: Int = #line) throws {
    do { try action(); fatalError("Unexpected acceptance at \(line)") }
    catch let error as ChatGPTLoginFailure { require(error == failure, line: line) }
  }

  @MainActor static func main() async throws {
    let redirect = "http://127.0.0.1:1234/auth/callback"
    let first = ChatGPTLoginAttempt(client: nil, hostID: "urn:uuid:" + UUID().uuidString.lowercased())
    let returning = ChatGPTLoginAttempt(client: "app_test", hostID: first.hostID)
    let fields: (URL) -> [String: String] = { url in
      Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map {
        ($0.name, $0.value ?? "")
      })
    }
    let initial = fields(try first.browserURL(redirect: redirect, hint: nil, reconsent: false))
    require(initial["client_id"] == "dynamic_agent_client" && initial["agent_name_hint"] == "Codefolio")
    require(initial["code_challenge_method"] == "S256" && initial["code_challenge"]?.count == 43)
    require(!initial.values.contains(first.verifier) && first.verifier.count == 43)
    let next = fields(try returning.browserURL(redirect: redirect, hint: "synthetic", reconsent: true))
    require(next["client_id"] == "app_test" && next["agent_name_hint"] == nil)
    require(next["id_token_hint"] == "synthetic" && next["prompt"] == "consent")
    for field in ["state", "nonce", "code_challenge"] { require(initial[field] != next[field]) }
    let prefix = "/auth/callback?code=test&state="
    try require(first.parse(target: prefix + returning.state, redirect: redirect) == nil)
    try require(first.parse(target: prefix + first.state + "&state=t", redirect: redirect) == nil)
    try reject(.callback) { _ = try first.parse(target: prefix + first.state, redirect: redirect) }
    try reject(.denied) {
      _ = try first.parse(target: prefix + first.state + "&error=access_denied", redirect: redirect)
    }
    try reject(.account) {
      _ = try returning.parse(target: prefix + returning.state + "&client_id=other", redirect: redirect)
    }
    try require(returning.parse(target: prefix + returning.state, redirect: redirect)?.client == "app_test")

    var sent: Task<Int, Error>?
    let listener = ChatGPTLoopback(first) { url in
      let request = fields(url)
      let address = request["redirect_uri"]!
      require(URL(string: address)?.host == "127.0.0.1")
      let callback = URL(string: address + "?code=test&state=" + first.state + "&client_id=app_test")!
      sent = Task {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(from: callback)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
      }
      return true
    }
    let result = try await listener.open(hint: nil, reconsent: false)
    let received = try await sent?.value
    require(received == 200)
    require(result.client == "app_test" && result.code == "test")
    let cancelled = Task { try await ChatGPTLoopback(first) { _ in true }.open(hint: nil, reconsent: false) }
    try await Task.sleep(for: .milliseconds(100))
    cancelled.cancel()
    do { _ = try await cancelled.value; fatalError("Expected cancellation") } catch is CancellationError {}

    var session = ChatGPTAccountSession(client: "app_test", subject: "account")
    func grant(_ scope: String?, refresh: String, access: String) -> ChatGPTTokenGrant {
      ChatGPTTokenGrant(id_token: "id", refresh_token: refresh, access_token: access,
                        token_type: "Bearer", expires_in: 3600, scope: scope)
    }
    try session.apply(grant("openid", refresh: "one", access: "first"), renewing: false)
    require(!session.allowed && session.access == nil && session.idToken == "id")
    let full = "openid resource.invoke chatgpt.tokens.use.direct offline_access"
    try session.apply(grant(full, refresh: "one", access: "first"), renewing: false)
    try session.apply(grant(nil, refresh: "two", access: "second"), renewing: true)
    require(session.allowed && session.refresh == "two" && session.access == "second")
    try session.apply(grant("openid", refresh: "three", access: "third"), renewing: true)
    require(!session.allowed && session.access == nil)
    for code in ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                 "refresh_token_invalidated", "refresh_token_reused"] {
      let data = try JSONSerialization.data(withJSONObject: ["error": ["code": code]])
      require(ChatGPTLoginFailure.tokenEndpointError(data) == .expired)
    }
    require(ChatGPTLoginFailure.tokenEndpointError(Data(#"{"error":"invalid_client"}"#.utf8)) == .rejected)
    try verifyIdentity()
    print("Passed: dynamic registration, PKCE, loopback callback, cancellation, grant replacement, RS256 identity checks.")
  }

  private static func verifyIdentity() throws {
    // Sign disposable, local ID tokens to check the binding to the issuer, client, nonce and expiry.
    let options: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
    let key = SecKeyCreateRandomKey(options as CFDictionary, nil)!
    let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
    // The generated 2048-bit RSA public key uses a 257-byte INTEGER and exponent 65537.
    require(der.count == 270 && der.suffix(5) == Data([2, 3, 1, 0, 1]))
    func encode(_ bytes: Data) -> String {
      bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    let jwk = ["kty": "RSA", "kid": "local", "n": encode(der[9..<265]), "e": "AQAB"]
    let keys = try JSONSerialization.data(withJSONObject: ["keys": [jwk]])
    let header = encode(try JSONSerialization.data(withJSONObject: ["alg": "RS256", "kid": "local"]))
    func signed(issuer: String = "https://auth.openai.com", lifetime: Int = 120) throws -> String {
      let claims: [String: Any] = ["iss": issuer, "sub": "demo", "aud": "app_test",
                                   "nonce": "nonce", "exp": Int(Date().timeIntervalSince1970) + lifetime]
      let message = header + "." + encode(try JSONSerialization.data(withJSONObject: claims))
      let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(message.utf8) as CFData, nil)!
      return message + "." + encode(signature as Data)
    }
    let valid = try signed()
    try require(ChatGPTIdentity.verify(valid, keys: keys, client: "app_test", nonce: "nonce") == "demo")
    try reject(.identity) { _ = try ChatGPTIdentity.verify(valid, keys: keys, client: "other", nonce: "nonce") }
    try reject(.identity) { _ = try ChatGPTIdentity.verify(valid, keys: keys, client: "app_test", nonce: "other") }
    let unsigned = valid.split(separator: ".").dropLast().joined(separator: ".")
    let badSignature = unsigned + "." + encode(Data(repeating: 0, count: 256))
    for invalid in [badSignature, try signed(issuer: "https://example.invalid"), try signed(lifetime: -1)] {
      try reject(.identity) { _ = try ChatGPTIdentity.verify(invalid, keys: keys, client: "app_test", nonce: "nonce") }
    }
  }
}

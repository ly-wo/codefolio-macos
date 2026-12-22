import Foundation
import CodefolioData

@MainActor
final class AssistantStore: ObservableObject {
  static let shared = AssistantStore()
  private let defaults: UserDefaults
  private let key = "app.codefolio.assistant.connections.v1"
  @Published private(set) var connections: [AssistantConnection]
  @Published private(set) var revision = UUID()

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let data = defaults.data(forKey: key),
       let saved = try? JSONDecoder().decode([AssistantConnection].self, from: data) {
      connections = saved
    } else {
      connections = AssistantConnection.Kind.allCases.map { AssistantConnection($0) }
      persist()
    }
  }

  private func persist() {
    if let data = try? JSONEncoder().encode(connections) {
      defaults.set(data, forKey: key)
      revision = UUID()
    }
  }

  func profile(_ id: UUID?) -> AssistantConnection? { connections.first { $0.id == id } }
  private func service(_ id: UUID) -> String { "app.codefolio.ai.key." + id.uuidString }

  func add(_ kind: AssistantConnection.Kind) -> AssistantConnection {
    var profile = AssistantConnection(kind)
    var suffix = 2
    while connections.contains(where: { $0.name == profile.name }) {
      profile.name = kind.rawValue + " \(suffix)"
      suffix += 1
    }
    connections.append(profile)
    persist()
    return profile
  }

  func canReuse(_ draft: AssistantConnection) -> Bool {
    guard let saved = profile(draft.id), saved.credentialID != nil else { return false }
    return saved.kind == draft.kind && saved.address == draft.address && saved.auth == draft.auth
      && saved.header == draft.header && draft.credentialID == saved.credentialID
  }

  func client(_ draft: AssistantConnection, key: String = "") async throws -> AssistantClient {
    _ = try draft.endpoint()
    var secret = key
    if draft.kind == .subscription {
      secret = try await ChatGPTAuthorization.connection(draft.id).accessToken()
    } else if draft.needsKey && key.isEmpty {
      guard canReuse(draft), let id = draft.credentialID, let stored = Vault.get(service(id)) else {
        throw AssistantError("请填写此连接的密钥。")
      }
      secret = stored
    }
    return AssistantClient(draft, secret: secret)
  }

  func save(_ draft: AssistantConnection, key: String) throws {
    guard let index = connections.firstIndex(where: { $0.id == draft.id }) else { throw AssistantError("连接已删除。") }
    var value = draft
    value.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    value.model = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try value.endpoint()
    guard !value.name.isEmpty, !value.model.isEmpty, value.name.count <= 64, value.model.utf8.count <= 256,
          !value.model.contains(where: \.isNewline) else { throw AssistantError("请检查连接名称与模型 ID。") }
    guard !connections.contains(where: { $0.id != draft.id && $0.name == value.name }) else {
      throw AssistantError("连接名称已存在。")
    }
    if value.kind == .subscription, !ChatGPTAuthorization.connection(value.id).hasPlanAccess {
      throw AssistantError("请先授权使用 ChatGPT 套餐。")
    }
    let old = connections[index].credentialID
    value.credentialID = nil
    if draft.needsKey {
      if key.isEmpty {
        guard canReuse(draft) else { throw AssistantError("请重新填写密钥。") }
        value.credentialID = old
      } else {
        guard key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw AssistantError("密钥应为可见的 ASCII 字符，不能含空格或换行。") }
        let id = UUID()
        try Vault.set(key, service: service(id))
        value.credentialID = id
      }
    }
    connections[index] = value
    persist()
    if let old, old != value.credentialID { try Vault.remove(service(old)) }
  }

  func clearKey(_ id: UUID) throws {
    guard let index = connections.firstIndex(where: { $0.id == id }),
          let credential = connections[index].credentialID else { return }
    try Vault.remove(service(credential))
    connections[index].credentialID = nil
    persist()
  }

  func remove(_ id: UUID) throws {
    try clearKey(id)
    connections.removeAll { $0.id == id }
    persist()
  }

  func invalidateSessions() { revision = UUID() }
}

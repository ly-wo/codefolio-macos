import Foundation

private final class RejectRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

package struct AssistantClient: Sendable {
  typealias Object = [String: Any]
  let connection: AssistantConnection
  let secret: String
  package init(_ connection: AssistantConnection, secret: String = "") {
    self.connection = connection
    self.secret = secret
  }

  func request(_ prompt: AssistantPrompt?) throws -> URLRequest {
    var request = URLRequest(url: try connection.endpoint(catalog: prompt == nil))
    if connection.kind == .subscription || connection.needsKey {
      guard !secret.isEmpty, secret.utf8.count <= 32_768, secret.utf8.allSatisfy({ (33...126).contains($0) }) else {
        throw AssistantError("凭据为空或格式有误，请重新输入。")
      }
      if connection.auth == .header {
        request.setValue(secret, forHTTPHeaderField: connection.header)
      } else {
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
      }
    }
    guard let prompt else { return request }
    guard !connection.model.isEmpty else { throw AssistantError("请选择模型。") }
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let user = ["role": "user", "content": prompt.source]
    var payload: Object = ["model": connection.model, "stream": false]
    if connection.wire == .responses {
      payload["instructions"] = prompt.directives
      payload["input"] = [user]
      payload["store"] = false
      if connection.kind == .subscription {
        payload["stream"] = true
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
      }
    } else {
      payload["messages"] = [["role": "system", "content": prompt.directives], user]
    }
    request.httpBody = try JSONSerialization.data(withJSONObject: payload)
    return request
  }

  private func send(_ prompt: AssistantPrompt?) async throws -> Data {
    let request = try request(prompt)
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = prompt == nil ? 15 : 100
    config.timeoutIntervalForResource = prompt == nil ? 20 : 180
    let session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    do {
      try Task.checkCancellation()
      let (stream, response) = try await session.bytes(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      switch status {
      case 200...299: break
      case 300...399: throw AssistantError("已拒绝跳转，请直接填写最终服务地址。")
      case 401: throw AssistantError(connection.kind == .subscription ? "登录已失效，请重新授权。" : "认证失败，请检查密钥和认证方式。")
      case 403: throw AssistantError("当前账号或连接没有访问权限。请检查套餐、模型与服务配置。")
      case 429: throw AssistantError(connection.kind == .subscription ? "ChatGPT 用量受限，请查看套餐用量。未切换至付费 API。" : "请求受限，请检查额度或稍后重试。")
      default: throw AssistantError("服务返回 HTTP \(status)，请检查地址、协议和模型权限。")
      }
      var data = Data()
      for try await byte in stream {
        guard data.count < 4_194_304 else { throw AssistantError("响应过大，已停止接收。") }
        data.append(byte)
      }
      try Task.checkCancellation()
      return data
    } catch is CancellationError { throw CancellationError() }
    catch let error as AssistantError { throw error }
    catch {
      if Task.isCancelled { throw CancellationError() }
      if (error as? URLError)?.code == .timedOut { throw AssistantError("请求超时，未自动重发。请先检查用量。") }
      throw AssistantError("无法连接服务，请检查网络、证书和服务地址。")
    }
  }

  package func models() async throws -> [String] {
    try parseModels(await send(nil))
  }

  package func generate(_ prompt: AssistantPrompt) async throws -> String {
    try parseOutput(await send(prompt))
  }

  func parseModels(_ data: Data) throws -> [String] {
    let response = try object(data)
    let records = (response["models"] ?? response["data"]) as? [Object] ?? []
    var seen: Set<String> = []
    let names = records.compactMap { item -> String? in
      if connection.kind == .subscription && item["visibility"] as? String != "list" { return nil }
      guard let name = (item["slug"] ?? item["id"] ?? item["name"] ?? item["model"]) as? String,
            !name.isEmpty, name.utf8.count <= 256, !name.contains(where: \.isNewline), seen.insert(name).inserted else { return nil }
      return name
    }
    guard !names.isEmpty else { throw AssistantError("没有可用模型。请检查授权或模型配置。") }
    return names
  }

  private func object(_ data: Data) throws -> Object {
    guard let value = try? JSONSerialization.jsonObject(with: data) as? Object, value["error"] == nil || value["error"] is NSNull else {
      throw AssistantError("响应格式有误或模型返回错误，未采纳任何内容。")
    }
    return value
  }

  func parseOutput(_ data: Data) throws -> String {
    let incomplete = AssistantError("没有收到完整的模型结果。请检查输出限制、协议或账号状态。")
    func messageContent(_ message: Object?) throws -> String? {
      guard let message, message["refusal"] as? String == nil,
            (message["role"] as? String ?? "assistant") == "assistant",
            message["tool_calls"] == nil || message["tool_calls"] is NSNull ||
              (message["tool_calls"] as? [Object])?.isEmpty == true else { throw incomplete }
      return message["content"] as? String
    }
    let result: String?
    if connection.wire == .responses {
      let response: Object
      if connection.kind == .subscription {
        var complete: Object?
        var merged = ""
        guard let events = String(data: data, encoding: .utf8) else { throw incomplete }
        for line in events.split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
          let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
          if json == "[DONE]" { break }
          guard let event = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object else { throw incomplete }
          if let code = ((event["response"] as? Object)?["error"] as? Object)?["code"] as? String
              ?? (event["error"] as? Object)?["code"] as? String ?? event["code"] as? String {
            switch code {
            case "subscription_sharing_usage_limit_exceeded": throw AssistantError("ChatGPT 套餐用量已达上限。未切换至付费 API。")
            case "subscription_sharing_usage_unavailable": throw AssistantError("暂时无法使用 ChatGPT 套餐，请稍后再试。未切换至付费 API。")
            default: break
            }
          }
          switch event["type"] as? String {
          case "response.output_text.delta": merged += event["delta"] as? String ?? ""
          case "error", "response.failed", "response.incomplete", "response.refusal.delta": throw incomplete
          case "response.completed": complete = event["response"] as? Object
          default: continue
          }
        }
        guard var final = complete, final["status"] as? String == "completed" else { throw incomplete }
        if final["output"] == nil { final["output_text"] = merged }
        response = final
      } else { response = try object(data) }
      guard response["status"] as? String == "completed", response["error"] == nil || response["error"] is NSNull else {
        throw incomplete
      }
      var text = ""
      for item in response["output"] as? [Object] ?? [] {
        if item["type"] as? String == "reasoning" { continue }
        guard item["type"] as? String == "message", item["role"] as? String == "assistant",
              (item["status"] as? String ?? "completed") == "completed",
              let pieces = item["content"] as? [Object] else { throw incomplete }
        for piece in pieces {
          guard piece["type"] as? String == "output_text", let part = piece["text"] as? String else { throw incomplete }
          text += part
        }
      }
      result = response["output"] == nil ? response["output_text"] as? String : text
    } else if connection.wire == .ollama {
      let object = try object(data)
      guard object["done"] as? Bool == true, (object["done_reason"] as? String ?? "stop") == "stop" else { throw incomplete }
      result = try messageContent(object["message"] as? Object)
    } else {
      let response = try object(data)
      guard let choice = (response["choices"] as? [Object])?.first, choice["finish_reason"] as? String == "stop" else { throw incomplete }
      result = try messageContent(choice["message"] as? Object)
    }
    guard let result, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !result.utf8.contains(0), result.utf8.count <= 200_000 else { throw incomplete }
    return result
  }
}

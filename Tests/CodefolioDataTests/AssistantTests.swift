import Foundation
import XCTest
@testable import CodefolioData

final class AssistantTests: XCTestCase {
  let fixture = "let json = JSON.stringify(value);"
  func testEndpointsAndCredentials() throws {
    var remote = AssistantConnection(.remote)
    remote.address = "https://nas.example.invalid/r/ollama/api/chat/"
    XCTAssertEqual(try remote.endpoint().path, "/r/ollama/api/chat")
    XCTAssertEqual(try remote.endpoint(catalog: true).path, "/r/ollama/api/tags")
    remote.auth = .header
    for invalid in ["Cookie", "X-Forwarded-Host", "Content-Encoding", "Proxy-Authorization", "Bad\n", "Bad_Header"] {
      remote.header = invalid
      XCTAssertThrowsError(try remote.endpoint())
    }
    remote.header = "X-API-Key"
    XCTAssertThrowsError(try AssistantClient(remote, secret: "demo\r\nsample").request(nil))
    let request = try AssistantClient(remote, secret: "demo-sample").request(nil)
    XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Key"), "demo-sample")
    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    for invalid in ["http://someone:password@example.invalid", "https://host?key=1",
                    "https://host#fragment", "file:///tmp/test", "http://host:65536", "http://ollama.com"] {
      remote.address = invalid
      XCTAssertThrowsError(try remote.endpoint())
    }
    for kind in [AssistantConnection.Kind.api, .subscription, .cloud] {
      var fixed = AssistantConnection(kind)
      fixed.address = fixed.address.replacingOccurrences(of: "https:", with: "http:")
      XCTAssertThrowsError(try fixed.endpoint())
    }
    var plan = AssistantConnection(.subscription)
    plan.address = "https://other.example.invalid/v1"
    XCTAssertThrowsError(try AssistantClient(plan, secret: "demo").request(nil))
    var local = AssistantConnection(.local)
    local.address = "http://10.0.0.5"
    XCTAssertThrowsError(try local.endpoint())
    XCTAssertThrowsError(try AssistantClient(.init(.cloud)).request(nil))
  }

  func testHTTPConnectionsWithAndWithoutAuthentication() throws {
    let prompt = try AssistantPrompt(action: .explain, instruction: "", source: fixture)
    for wire in AssistantConnection.Wire.allCases {
      var profile = AssistantConnection(wire == .ollama ? .remote : .custom)
      profile.model = "test"
      profile.wire = wire
      let catalog = wire == .ollama ? "/api/tags" : "/models"
      let generate = wire == .ollama ? "/api/chat" : wire == .chat ? "/chat/completions" : "/responses"
      for host in ["nas.example.invalid", "192.168.2.4", "203.0.113.5", "[2001:db8::5]", "127.0.0.1"] {
        profile.address = "http://\(host):8080/proxy"
        for auth in AssistantConnection.Auth.allCases {
          profile.auth = auth
          let saved = try JSONDecoder().decode(AssistantConnection.self, from: JSONEncoder().encode(profile))
          let client = AssistantClient(saved, secret: "example")
          for (request, suffix) in try [(client.request(nil), catalog), (client.request(prompt), generate)] {
            XCTAssertEqual(request.url?.absoluteString, profile.address + suffix)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), auth == .bearer ? "Bearer example" : nil)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Key"), auth == .header ? "example" : nil)
          }
        }
      }
    }
  }

  func testModelCatalogAndPayloads() throws {
    let prompt = try AssistantPrompt(action: .rewrite, instruction: "用两个空格缩进", source: fixture)
    for kind in AssistantConnection.Kind.allCases {
      var connection = AssistantConnection(kind)
      if connection.address.isEmpty { connection.address = "https://gateway.example.invalid/v1" }
      connection.model = "test"
      let service = AssistantClient(connection, secret: "demo-sample")
      let request = try service.request(prompt)
      let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String:Any])
      XCTAssertEqual(payload["stream"] as? Bool, kind == .subscription)
      let content = (payload[connection.wire == .responses ? "input" : "messages"] as? [[String:String]])?.last?["content"]
      XCTAssertEqual(content, fixture)
      if kind == .subscription || connection.needsKey {
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer demo-sample")
      } else { XCTAssertNil(request.value(forHTTPHeaderField: "Authorization")) }
    }
    let client = AssistantClient(.init(.subscription))
    let catalog = #"{"models":[{"slug":"hidden"},{"visibility":"list","slug":"available"}]}"#
    XCTAssertEqual(try client.parseModels(Data(catalog.utf8)), ["available"])
    let ollama = AssistantClient(.init(.remote))
    XCTAssertEqual(try ollama.parseModels(Data(#"{"models":[{"name":"tiny:1"}]}"#.utf8)), ["tiny:1"])
  }

  func testOutputRejectsIncompleteResponses() throws {
    let plan = AssistantClient(.init(.subscription))
    let delta = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"good\"}\r\n\r\n"
    XCTAssertThrowsError(try plan.parseOutput(Data(delta.utf8)))
    let final = delta + "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"}}\n\n"
    XCTAssertEqual(try plan.parseOutput(Data(final.utf8)), "good")
    let limit = #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#
    XCTAssertThrowsError(try plan.parseOutput(Data(limit.utf8))) {
      XCTAssertTrue($0.localizedDescription.contains("上限"))
    }
    let local = AssistantClient(.init(.local))
    XCTAssertThrowsError(try local.parseOutput(Data(#"{"done":true,"message":{"content":"text","tool_calls":[{}]}}"#.utf8)))
    XCTAssertThrowsError(try local.parseOutput(Data(#"{"done":false,"message":{"content":"part"}}"#.utf8)))
    let custom = AssistantClient(.init(.custom))
    XCTAssertThrowsError(try custom.parseOutput(Data(#"{"choices":[{"finish_reason":"length","message":{"content":"part"}}]}"#.utf8)))
    XCTAssertEqual(try custom.parseOutput(Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"ok"}}]}"#.utf8)), "ok")
    let api = AssistantClient(.init(.api))
    XCTAssertEqual(try api.parseOutput(Data(#"{"error":null,"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}]}"#.utf8)), "ok")
  }

  func testSelectionIsolatedAndVariantKeepsOriginal() throws {
    var source = Fragment(title: "原始", language: "JavaScript", content: "// 🌿 只保留在本机\n" + fixture + "\n// 收尾")
    source.note = "不发送"
    source.attachments = [.init(name: "文档.bin", data: Data([0,1,255]))]
    let item = Entry(title: "变体测试", fragments: [source, Fragment(content: "其他标签")])
    let edit = try AssistantEdit(entry: item, fragmentID: source.id,
      selection: (source.content as NSString).range(of: fixture), action: .rewrite, instruction: "增加缩进")
    XCTAssertEqual(edit.prompt.source, fixture)
    let draft = try edit.inserting("new", title: "输出", into: item)
    XCTAssertEqual(draft.fragments.map(\.content), [source.content,"// 🌿 只保留在本机\nnew\n// 收尾","其他标签"])
    XCTAssertEqual(draft.fragments[0], source)
    XCTAssertTrue(draft.fragments[1].attachments.isEmpty)
    XCTAssertEqual(draft.fragments[1].note, "")
    XCTAssertEqual(edit.differences("new").map(\.mark), ["−","+"])
    XCTAssertThrowsError(try edit.inserting("new", title: "输出", into: draft))
    XCTAssertEqual(try AssistantEdit.reverting(draft.fragments[1], original: source, from: draft), item)
    var acknowledged = item
    acknowledged.version = 42
    XCTAssertEqual(try edit.inserting("new", title: "输出", into: acknowledged).version, 42)
    acknowledged.fragments[0].note = "已从其他设备修改"
    XCTAssertThrowsError(try edit.inserting("new", title: "输出", into: acknowledged))
    var changed = draft
    changed.fragments[1].content += "!"
    XCTAssertThrowsError(try AssistantEdit.reverting(draft.fragments[1], original: source, from: changed))
    var fresh = item
    fresh.fragments[0].content += "\n"
    XCTAssertThrowsError(try edit.inserting("new", title: "输出", into: fresh))
    XCTAssertThrowsError(try AssistantEdit(entry: item, fragmentID: source.id, selection: NSRange(location: 999, length: 3), action: .explain, instruction: ""))
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    var ledger = Ledger()
    try ledger.save(draft)
    try LibraryBackup(ledger: ledger).write(to: path)
    XCTAssertEqual(try LibraryBackup.read(from: path).entries.first?.fragments, draft.fragments)
  }

  func testReplaceSelectionAndDocumentPreserveIdentityAndUndo() throws {
    var source = Fragment(title: "示例", language: "Swift", content: "🌿\r\n改这里 / 改这里\nend")
    source.note = "保留"
    source.attachments = [.init(name: "demo.bin", data: Data([1, 0, 255]))]
    let item = Entry(title: "替换", fragments: [Fragment(content: "其他标签"), source])
    let range = (source.content as NSString).range(of: "改这里", options: .backwards)
    let edit = try AssistantEdit(entry: item, fragmentID: source.id, selection: range,
                                 action: .rewrite, instruction: "简化")
    var expected = item
    expected.fragments[1].content = "🌿\r\n改这里 / 完成\nend"
    let saved = try edit.replacing("完成", in: item)
    XCTAssertEqual(saved, expected)
    XCTAssertEqual(try AssistantEdit.reverting(saved.fragments[1], original: source, from: saved), item)
    XCTAssertThrowsError(try edit.replacing("完成", in: saved))
    XCTAssertThrowsError(try edit.replacing("改这里", in: item))
    XCTAssertThrowsError(try edit.replacing("  ", in: item))
    var changed = saved
    changed.fragments[1].content += "!"
    XCTAssertThrowsError(try AssistantEdit.reverting(saved.fragments[1], original: source, from: changed))
    let single = Entry(title: "全文", fragments: [source])
    let full = try AssistantEdit(entry: single, fragmentID: source.id, selection: nil,
                                 action: .rewrite, instruction: "简化")
    var acknowledged = single
    acknowledged.version = 42
    let replaced = try full.replacing("new", in: acknowledged)
    XCTAssertEqual(replaced.fragments[0].content, "new")
    XCTAssertEqual(try AssistantEdit.reverting(replaced.fragments[0], original: source, from: replaced), acknowledged)
    acknowledged.fragments[0].note = "来自另一窗口"
    XCTAssertThrowsError(try full.replacing("new", in: acknowledged))
    let explanation = try AssistantEdit(entry: single, fragmentID: source.id, selection: nil,
                                        action: .explain, instruction: "")
    XCTAssertThrowsError(try explanation.replacing("new", in: single))
  }

  func testFolderAndSecretGuard() throws {
    let root = Entry(title:"Root", kind:"folder", fragments:[])
    let child = Entry(title:"Child", kind:"folder", folder:root.id, fragments:[])
    let entry = Entry(title:"Example", folder:child.id)
    var ledger = Ledger()
    try ledger.save(root); try ledger.save(child); try ledger.save(entry)
    var scope = AssistantScope()
    XCTAssertFalse(scope.permits(entry, ledger: ledger))
    scope.active = UUID()
    XCTAssertTrue(scope.permits(entry, ledger: ledger))
    scope.excluded = [root.id]
    XCTAssertFalse(scope.permits(entry, ledger: ledger))
    for line in ["API_KEY = \"dummy-key\"", "Bearer demo-credential", "-----BEGIN PRIVATE KEY-----",
                 "https://someone:pass@example.invalid", "password: something"] {
      XCTAssertThrowsError(try AssistantPrompt(action: .rewrite, instruction: line, source: fixture))
      XCTAssertThrowsError(try AssistantPrompt(action: .explain, instruction: "", source: line))
    }
  }
}

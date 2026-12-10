import CodefolioData
import Foundation

enum PluginCLI {
  private static let usage = "codefolio plugin list | serve <插件 ID> | run <插件 ID> <命令> <JSON 参数>"

  static func run(_ args: [String]) throws {
    let catalog = try PluginCatalog.local()
    switch args.first {
    case "list" where args.count == 1:
      let rows: [[String: Any]] = try catalog.list().map {
        ["id": $0.id, "name": $0.manifest.name, "version": $0.manifest.version, "enabled": $0.enabled,
         "commands": $0.manifest.commands.map(\.name)]
      }
      try write(rows)
    case "serve" where args.count == 2:
      var server = PluginServer(id: args[1], catalog: catalog)
      while let line = readLine() {
        if let reply = server.handle(Data(line.utf8)) { try write(reply) }
      }
    case "run" where args.count == 4:
      // A stalled script can only terminate this invocation, including when called by a long-lived MCP host.
      alarm(15)
      defer { alarm(0) }
      let data = args[3] == "-" ? try FileHandle.standardInput.readToEnd() ?? Data() : Data(args[3].utf8)
      guard data.count <= 128 * 1024 else { throw PluginFailure("命令参数超过 128 KB。") }
      let values = try JSONDecoder().decode([String: String].self, from: data)
      let package = try catalog.active(args[1])
      let output = try PluginRuntime.run(package, command: args[2], arguments: values, library: PluginCatalog.currentLibrary)
      guard try catalog.active(args[1]).fingerprint() == package.fingerprint() else {
        throw PluginFailure("插件在执行过程中已变更。")
      }
      try FileHandle.standardOutput.write(contentsOf: output)
    default: throw PluginFailure(usage)
    }
  }

  private static func write(_ object: Any) throws {
    try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: object) + Data([10]))
  }
}

private struct RPCFailure: Error {
  let code: Int, message: String
  init(_ code: Int, _ message: String) { self.code = code; self.message = message }
}

private struct PluginServer {
  let id: String
  let catalog: PluginCatalog
  var initialized = false

  mutating func handle(_ data: Data) -> [String: Any]? {
    var requestID: Any = NSNull()
    do {
      guard data.count <= 256 * 1024 else { throw RPCFailure(-32600, "Request too large") }
      let object: Any
      do { object = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }
      catch { throw RPCFailure(-32700, "Parse error") }
      guard let request = object as? [String: Any], request["jsonrpc"] as? String == "2.0",
            let method = request["method"] as? String else { throw RPCFailure(-32600, "Invalid Request") }
      guard let value = request["id"] else { return nil }
      guard value is String || ((value as? NSNumber).map { CFGetTypeID($0) != CFBooleanGetTypeID() } == true) else {
        throw RPCFailure(-32600, "Invalid request ID")
      }
      requestID = value
      let params = request["params"] as? [String: Any] ?? [:]
      let result = try dispatch(method, params)
      return ["jsonrpc": "2.0", "id": requestID, "result": result]
    } catch {
      let failure = error as? RPCFailure ?? RPCFailure(-32603, error.localizedDescription)
      return ["jsonrpc": "2.0", "id": requestID, "error": ["code": failure.code, "message": failure.message]]
    }
  }

  private mutating func dispatch(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
    if method == "ping" { return [:] }
    if method == "initialize" {
      guard !initialized, let requested = params["protocolVersion"] as? String else {
        throw RPCFailure(-32602, "Invalid initialization")
      }
      let package = try catalog.active(id)
      initialized = true
      let supported = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
      return ["protocolVersion": supported.contains(requested) ? requested : supported[0],
              "capabilities": ["tools": [:] as [String: Bool]],
              "serverInfo": ["name": package.manifest.name, "version": package.manifest.version]]
    }
    guard initialized else { throw RPCFailure(-32002, "Server not initialized") }
    if method == "tools/list" {
      let commands = try catalog.active(id).manifest.commands
      let tools: [[String: Any]] = commands.map { command in
        let properties = Dictionary(uniqueKeysWithValues: command.parameters.map {
          ($0.name, ["type": "string", "description": $0.description])
        })
        return ["name": command.name, "description": command.description,
                "inputSchema": ["type": "object", "properties": properties, "additionalProperties": false,
                                "required": command.parameters.filter(\.required).map(\.name)] as [String: Any]]
      }
      return ["tools": tools]
    }
    guard method == "tools/call" else { throw RPCFailure(-32601, "Method not found") }
    guard let name = params["name"] as? String,
          let arguments = (params["arguments"] ?? [String: String]()) as? [String: String] else {
      throw RPCFailure(-32602, "Invalid tool arguments")
    }
    let package = try catalog.active(id)
    guard package.manifest.commands.contains(where: { $0.name == name }) else { throw RPCFailure(-32602, "Unknown tool") }
    do {
      guard let executable = Bundle.main.executableURL else { throw PluginFailure("找不到插件工具。") }
      let text = try PluginInvocation.call(executable, plugin: id, command: name, arguments: arguments)
      return ["content": [["type": "text", "text": text]]]
    } catch { return ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]] }
  }
}

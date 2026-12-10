import Foundation
import JavaScriptCore

package enum PluginRuntime {
  /// Production callers execute this synchronous entry point in a short-lived CLI worker.
  package static func run(_ plugin: PluginPackage, command name: String, arguments: [String: String],
                          library: () throws -> URL) throws -> Data {
    guard let command = plugin.manifest.commands.first(where: { $0.name == name }) else { throw PluginFailure("找不到插件命令。") }
    let required = command.parameters.filter(\.required).map(\.name)
    guard Set(required).isSubset(of: arguments.keys),
          Set(arguments.keys).isSubset(of: command.parameters.map(\.name)) else { throw PluginFailure("命令参数与插件声明不符。") }
    let libraryURL = plugin.manifest.permissions.isEmpty ? nil : try library()
    guard let context = JSContext() else { throw PluginFailure("无法启动插件脚本。") }
    let invoke: @convention(block) (String, String) -> String = { action, parameter in
      do {
        guard let permission = PluginPermission(rawValue: action), plugin.manifest.permissions.contains(permission),
              let libraryURL else { throw PluginFailure("插件没有此资料库权限。") }
        let value = try Self.access(permission, parameter, at: libraryURL)
        return String(decoding: try JSONSerialization.data(withJSONObject: ["value": value]), as: UTF8.self)
      } catch {
        let error = ["error": error.localizedDescription]
        return String(decoding: (try? JSONEncoder().encode(error)) ?? Data(), as: UTF8.self)
      }
    }
    context.setObject(invoke, forKeyedSubscript: "invokeHost" as NSString)
    let bridge = context.evaluateScript("""
      (function(invoke, parse, stringify) {
        function call(name, value) {
          if (typeof value !== "string") throw new TypeError("Expected a string");
          const reply = parse(invoke(name, value));
          if (reply.error) throw new Error(reply.error);
          return reply.value;
        }
        const host = Object.freeze({
          search: q => call("snippets.search", q),
          read: id => call("snippets.read", id)
        });
        return (name, args) => stringify(run(name, parse(args), host));
      })(invokeHost, JSON.parse, JSON.stringify)
      """)
    context.setObject(nil, forKeyedSubscript: "invokeHost" as NSString)
    context.evaluateScript(plugin.script)
    if let error = context.exception { throw PluginFailure(error.toString()) }
    let json = String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self)
    let result = bridge?.call(withArguments: [name, json])
    if let error = context.exception { throw PluginFailure(error.toString()) }
    guard let result, result.isString, let text = result.toString(), text.utf8.count <= 16 * 1024 * 1024 else {
      throw PluginFailure("插件须返回可序列化且不超过 16 MB 的 JSON 结果。")
    }
    return Data(text.utf8)
  }

  private static func access(_ permission: PluginPermission, _ parameter: String, at url: URL) throws -> Any {
    switch permission {
    case .read:
      guard UUID(uuidString: parameter) != nil else { throw PluginFailure("子片段 ID 无效。") }
      let id = parameter.lowercased()
      var found: String?
      try LibraryDatabase.visitSnippets(at: url) { entry in
        if let fragment = entry.fragments.first(where: { $0.id == id }) { found = fragment.content }
      }
      guard let found else { throw PluginFailure("找不到这个子片段。") }
      return found
    case .search:
      let words = parameter.split(whereSeparator: \.isWhitespace)
      var matches: [(stamp: String, id: String, item: [String: Any])] = []
      func ordered(_ a: (String, String, [String: Any]), _ b: (String, String, [String: Any])) -> Bool {
        a.0 == b.0 ? a.1 < b.1 : a.0 > b.0
      }
      try LibraryDatabase.visitSnippets(at: url) { entry in
        for fragment in entry.fragments {
          let fields = [entry.title, fragment.label, fragment.language, fragment.content] + entry.tags
          guard words.allSatisfy({ word in fields.contains { $0.localizedStandardContains(word) } }) else { continue }
          let item: [String: Any] = ["id": entry.id, "partID": fragment.id, "title": entry.title,
                                     "fragment": fragment.label, "language": fragment.language, "tags": entry.tags]
          matches.append((entry.modified, fragment.id, item))
          if matches.count == 80 { matches = Array(matches.sorted(by: ordered).prefix(40)) }
        }
      }
      return matches.sorted(by: ordered).prefix(40).map(\.item)
    }
  }
}

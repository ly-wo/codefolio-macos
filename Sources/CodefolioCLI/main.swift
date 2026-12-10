import AppKit
import CodefolioData
import Foundation

struct Snapshot: Decodable {
  let version: Int
  let items: [Snippet]
}
struct Snippet: Codable {
  let id: String
  let partID: String
  let title: String
  let fragment: String
  let language: String
  let content: String
  let tags: [String]
}

struct CommandError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

let usage = """
  codefolio search [--text|--alfred] [关键词]
  codefolio read <子片段 ID>
  codefolio copy <子片段 ID>
  codefolio open <子片段 ID>
  codefolio plugin list | serve <插件 ID> | run <插件 ID> <命令> <JSON 参数>
  常规启动器命令需开启「设置 → 集成 → 允许启动器访问本机片段」后使用。
  """

func readSnapshot() throws -> [Snippet] {
  let index = ProcessInfo.processInfo.environment["CODEFOLIO_LAUNCHER_INDEX"].map { URL(fileURLWithPath: $0) }
    ?? URL.applicationSupportDirectory.appending(path: "Codefolio Native/Launcher/snippets-v1.json")
  guard FileManager.default.fileExists(atPath: index.path) else {
    throw CommandError(message: "请在 Codefolio 的集成设置中开启本机片段访问。")
  }
  let size = try index.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
  guard size <= 100 * 1024 * 1024 else { throw CommandError(message: "本机片段索引过大。") }
  let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: index))
  guard snapshot.version == 1 else { throw CommandError(message: "本机片段索引版本不兼容。") }
  return snapshot.items
}

func search(_ arguments: [String], in all: [Snippet]) throws {
  var query = arguments
  let format = query.first.flatMap { ["--text", "--alfred"].contains($0) ? $0 : nil }
  if format != nil { query.removeFirst() }
  let words = query.joined(separator: " ").split(whereSeparator: \.isWhitespace)
  let results = all.lazy.filter { item in
    let values = [item.title, item.fragment, item.language, item.content] + item.tags
    return words.allSatisfy { word in values.contains { $0.localizedStandardContains(word) } }
  }.prefix(40)
  if format == "--text" {
    for item in results {
      print("\(item.title) · \(item.fragment) [\(item.language)]")
      print("ID: \(item.partID)")
      print(String(item.content.prefix(600)) + "\n")
    }
    if results.isEmpty { print("未找到片段。") }
  } else if format == "--alfred" {
    let items: [[String: Any]] = results.map { item in
      ["title": item.title, "subtitle": item.fragment + " · " + item.language,
       "arg": item.partID, "uid": item.partID, "valid": true,
       "text": ["copy": item.content, "largetype": String(item.content.prefix(1000))],
       "mods": ["alt": ["arg": "open:" + item.partID, "subtitle": "在 Codefolio 中打开"]]]
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["items": items]))
  } else {
    FileHandle.standardOutput.write(try Ledger.encode(results.map { item in
      ["id": item.id, "partID": item.partID, "title": item.title, "fragment": item.fragment, "language": item.language]
    }))
  }
}

func run(_ arguments: [String]) throws {
  guard let command = arguments.first, !["--help", "-h", "help"].contains(command) else { print(usage); return }
  if command == "plugin" { try PluginCLI.run(Array(arguments.dropFirst())); return }
  let snippets = try readSnapshot()
  switch command {
  case "search": try search(Array(arguments.dropFirst()), in: snippets)
  case "read", "copy", "open":
    guard arguments.count == 2, UUID(uuidString: arguments[1]) != nil,
          let item = snippets.first(where: { $0.partID == arguments[1].lowercased() || $0.id == arguments[1].lowercased() })
    else { throw CommandError(message: "找不到指定的片段。") }
    if command == "read" { FileHandle.standardOutput.write(Data(item.content.utf8)) }
    else if command == "copy" {
      NSPasteboard.general.clearContents()
      guard NSPasteboard.general.setString(item.content, forType: .string)
      else { throw CommandError(message: "无法写入剪贴板。") }
    } else {
      guard UUID(uuidString: item.id) != nil, let url = URL(string: "codefolio://snippet/" + item.id),
            NSWorkspace.shared.open(url) else { throw CommandError(message: "无法打开 Codefolio。") }
    }
  default: throw CommandError(message: usage)
  }
}

do { try run(Array(CommandLine.arguments.dropFirst())) }
catch {
  let message = error.localizedDescription
  if CommandLine.arguments.dropFirst().starts(with: ["search", "--alfred"]) {
    let data = try? JSONSerialization.data(withJSONObject: ["items": [["title": message, "valid": false]]])
    if let data { FileHandle.standardOutput.write(data) }
  } else {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(EXIT_FAILURE)
  }
}

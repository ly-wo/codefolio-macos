import CryptoKit
import Foundation
import JavaScriptCore

package struct PluginFailure: LocalizedError {
  package let errorDescription: String?
  package init(_ message: String) { errorDescription = message }
}

package enum PluginPermission: String, Codable {
  case search = "snippets.search", read = "snippets.read"

  package var title: String {
    switch self {
    case .search: "搜索片段标题、标签和代码"
    case .read: "读取子片段正文"
    }
  }
}

package struct PluginManifest: Codable, Identifiable {
  package struct Parameter: Codable {
    package let name, description: String
    package let required: Bool
  }
  package struct Command: Codable {
    package let name, description: String
    package let parameters: [Parameter]
  }

  package let apiVersion: Int
  package let id, name, version, summary: String
  package let permissions: [PluginPermission]
  package let commands: [Command]

  func validate() throws {
    func matches(_ value: String, _ pattern: String) -> Bool {
      value.range(of: pattern, options: .regularExpression) != nil
    }
    func descriptive(_ text: String, max: Int) -> Bool {
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= max
    }
    let symbol = #"\A[A-Za-z][A-Za-z0-9_]{0,63}\z"#
    guard apiVersion == 1 else { throw PluginFailure("此插件需要其他版本的插件 API。") }
    guard id.utf8.count <= 128, matches(id, #"\A[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)+\z"#),
          matches(version, #"\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z"#),
          descriptive(name, max: 120), descriptive(summary, max: 1024),
          Set(permissions).count == permissions.count, (1...32).contains(commands.count),
          Set(commands.map(\.name)).count == commands.count else { throw PluginFailure("插件清单格式无效。") }
    for command in commands {
      guard matches(command.name, symbol), descriptive(command.description, max: 1024), command.parameters.count <= 16,
            Set(command.parameters.map(\.name)).count == command.parameters.count,
            command.parameters.allSatisfy({ matches($0.name, symbol) && descriptive($0.description, max: 512) }) else {
        throw PluginFailure("插件命令或参数定义无效。")
      }
    }
  }
}

package struct PluginPackage: Codable {
  package let manifest: PluginManifest
  package let script: String

  static func load(_ folder: URL) throws -> Self {
    func read(_ name: String, limit: Int) throws -> Data {
      let file = folder.appending(path: name)
      let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
      guard values.isSymbolicLink != true, values.isRegularFile == true, let size = values.fileSize, size <= limit else {
        throw PluginFailure("插件中的 \(name) 不是有效的本地文件。")
      }
      return try Data(contentsOf: file)
    }
    let manifest = try JSONDecoder().decode(PluginManifest.self, from: read("manifest.json", limit: 64 * 1024))
    try manifest.validate()
    guard let script = String(data: try read("main.js", limit: 512 * 1024), encoding: .utf8),
          !script.isEmpty else { throw PluginFailure("插件脚本必须使用 UTF-8 编码。") }
    let context = JSGlobalContextCreate(nil)
    defer { JSGlobalContextRelease(context) }
    let source = JSStringCreateWithCFString(script as CFString)
    defer { JSStringRelease(source) }
    guard JSCheckScriptSyntax(context, source, nil, 1, nil) else { throw PluginFailure("main.js 包含语法错误。") }
    return Self(manifest: manifest, script: script)
  }

  package func fingerprint() throws -> String {
    Data(SHA256.hash(data: try Ledger.encode(self))).base64EncodedString()
  }
}

package struct ManagedPlugin: Identifiable {
  package let package: PluginPackage
  package let builtIn, enabled: Bool
  package var id: String { package.manifest.id }
  package var manifest: PluginManifest { package.manifest }
}

package struct PluginCatalog {
  private struct State: Codable {
    var version = 1
    var installed: [String: PluginPackage] = [:]
    var approvals: [String: String] = [:]
  }
  private let folder: URL
  private let builtins: [String: PluginPackage]
  private var registry: URL { folder.appending(path: "catalog.json") }

  package init(folder: URL, bundled: URL) throws {
    self.folder = folder
    var builtins: [String: PluginPackage] = [:]
    for url in try FileManager.default.contentsOfDirectory(at: bundled, includingPropertiesForKeys: nil)
        where url.pathExtension == "codefolioplugin" {
      let plugin = try PluginPackage.load(url)
      guard builtins.updateValue(plugin, forKey: plugin.manifest.id) == nil else { throw PluginFailure("内置插件 ID 重复。") }
    }
    self.builtins = builtins
  }

  package static var hostBundle: Bundle? {
    if let url = Bundle.main.executableURL?.resolvingSymlinksInPath() {
      let candidate = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      if candidate.pathExtension == "app" { return Bundle(url: candidate) }
    }
    return nil
  }

  package static func local() throws -> Self {
    guard let host = hostBundle, let resources = host.resourceURL, let id = host.bundleIdentifier else {
      throw PluginFailure("请使用 Codefolio.app 随附的插件工具。")
    }
    let folder = URL.applicationSupportDirectory.appending(path: id + "/Plugins")
    return try Self(folder: folder, bundled: resources.appending(path: "Plugins"))
  }

  package static func currentLibrary() throws -> URL {
    guard let id = hostBundle?.bundleIdentifier,
          let path = UserDefaults.standard.persistentDomain(forName: id)?["app.codefolio.native.mac.libraryLocation"] as? String else {
      throw PluginFailure("请先在 Codefolio 中打开一个资料库。")
    }
    return URL(fileURLWithPath: path)
  }

  private func readState() throws -> State {
    do {
      let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: registry))
      guard state.version == 1 else { throw PluginFailure("插件配置版本不兼容。") }
      return state
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return State() }
  }

  private func change(_ update: (inout State) throws -> Void) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let lock = open(folder.appending(path: "catalog.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard lock >= 0 else { throw POSIXError(.EACCES) }
    defer { close(lock) }
    guard flock(lock, LOCK_EX) == 0 else { throw PluginFailure("无法锁定插件配置。") }
    var state = try readState()
    try update(&state)
    try Ledger.encode(state).write(to: registry, options: .atomic)
  }

  package func list() throws -> [ManagedPlugin] {
    let state = try readState()
    return try builtins.merging(state.installed) { builtin, _ in builtin }.values.map { package in
      let id = package.manifest.id
      return ManagedPlugin(package: package, builtIn: builtins[id] != nil,
                           enabled: try state.approvals[id] == package.fingerprint())
    }.sorted {
      if $0.builtIn != $1.builtIn { return $0.builtIn }
      return ($0.manifest.name, $0.id) < ($1.manifest.name, $1.id)
    }
  }

  package func active(_ id: String) throws -> PluginPackage {
    let state = try readState()
    guard let plugin = builtins[id] ?? state.installed[id], try state.approvals[id] == plugin.fingerprint() else {
      throw PluginFailure("插件未启用。请在 Codefolio 的插件管理中启用。")
    }
    return plugin
  }

  @discardableResult
  package func install(from folder: URL) throws -> String {
    let plugin = try PluginPackage.load(folder)
    let id = plugin.manifest.id
    try change { state in
      guard builtins[id] == nil else { throw PluginFailure("这个 ID 属于内置插件。") }
      if let old = state.installed[id], plugin.manifest.version.compare(old.manifest.version, options: .numeric) != .orderedDescending {
        throw PluginFailure("已安装相同或更高版本。")
      }
      state.installed[id] = plugin
      state.approvals[id] = nil
    }
    return id
  }

  package func setEnabled(_ enabled: Bool, plugin: ManagedPlugin) throws {
    try change { state in
      guard let current = builtins[plugin.id] ?? state.installed[plugin.id],
            try current.fingerprint() == plugin.package.fingerprint() else { throw PluginFailure("插件已更改。请重新打开插件管理。") }
      state.approvals[plugin.id] = enabled ? try current.fingerprint() : nil
    }
  }

  package func uninstall(_ id: String) throws {
    try change { state in
      guard builtins[id] == nil, state.installed.removeValue(forKey: id) != nil else { throw PluginFailure("无法卸载此插件。") }
      state.approvals[id] = nil
    }
  }
}

@testable import CodefolioData
import Foundation
import XCTest

final class PluginTests: XCTestCase {
  private let root = FileManager.default.temporaryDirectory.appending(path: identifier())
  private var bundled: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "plugins")
  }
  override func tearDownWithError() throws {
    if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
  }

  func testAgentUsesCurrentDocumentsAndExcludesTrashAndAttachmentBytes() throws {
    let catalog = try PluginCatalog(folder: root.appending(path: "registry"), bundled: bundled)
    let installed = try XCTUnwrap(catalog.list().first)
    XCTAssertTrue(installed.builtIn)
    XCTAssertFalse(installed.enabled)
    XCTAssertThrowsError(try catalog.active(installed.id))
    try catalog.setEnabled(true, plugin: installed)
    let plugin = try catalog.active(installed.id)
    let file = root.appending(path: "main.codefoliodb")
    var ledger = Ledger()
    var doc = Entry(title: "测试", fragments: [Fragment(language: "Swift", content: "独立正文")])
    doc.tags = ["test"]
    doc.fragments[0].attachments = [Attachment(name: "private", data: Data("private attachment".utf8))]
    try ledger.save(doc)
    var trashed = Entry(title: "Deleted", fragments: [Fragment(content: "独立正文")])
    trashed.deleted = true
    try ledger.save(trashed)
    _ = try LibraryDatabase.create(ledger, at: file)
    let matches = try PluginRuntime.run(plugin, command: "search_snippets", arguments: ["query": "独立正文"]) { file }
    let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: matches) as? [[String: Any]])
    XCTAssertEqual(rows.count, 1)
    XCTAssertEqual(rows[0]["partID"] as? String, doc.fragments[0].id)
    XCTAssertNil(rows[0]["content"])
    XCTAssertNil(rows[0]["attachments"])
    let data = try PluginRuntime.run(plugin, command: "read_snippet", arguments: ["partID": doc.fragments[0].id]) { file }
    XCTAssertEqual(try JSONDecoder().decode(String.self, from: data), "独立正文")
    XCTAssertThrowsError(try PluginRuntime.run(plugin, command: "read_snippet", arguments: ["partID": trashed.fragments[0].id]) { file })
    XCTAssertThrowsError(try PluginRuntime.run(plugin, command: "read_snippet", arguments: [:]) { file })
    try catalog.setEnabled(false, plugin: installed)
    let reopened = try PluginCatalog(folder: root.appending(path: "registry"), bundled: bundled)
    XCTAssertThrowsError(try reopened.active(installed.id))
    XCTAssertThrowsError(try reopened.uninstall(installed.id))
  }

  func testImportedPluginRunsOwnCodeAndUpgradeRevokesPreviousApproval() throws {
    let folder = root.appending(path: "sample.codefolioplugin")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let metadata = """
      {"apiVersion":1,"id":"test.sample","name":"整理文本","version":"1.0.0","summary":"示例",
       "permissions":[],"commands":[{"name":"upper","description":"转大写","parameters":[{"name":"text","description":"文字","required":true}]}]}
      """
    let file = folder.appending(path: "manifest.json")
    try Data(metadata.utf8).write(to: file)
    let script = folder.appending(path: "main.js")
    try Data("function run(name, args) { return args.text.toUpperCase(); }".utf8).write(to: script)
    let catalog = try PluginCatalog(folder: root.appending(path: "state"), bundled: bundled)
    let id = try catalog.install(from: folder)
    let first = try XCTUnwrap(catalog.list().first { $0.id == id })
    XCTAssertFalse(first.enabled)
    try catalog.setEnabled(true, plugin: first)
    let approved = try catalog.active(id)
    let output = try PluginRuntime.run(approved, command: "upper", arguments: ["text": "ok"]) {
      XCTFail("A standalone plug-in requested a library URL"); throw PluginFailure("Unexpected")
    }
    XCTAssertEqual(try JSONDecoder().decode(String.self, from: output), "OK")
    XCTAssertThrowsError(try catalog.install(from: folder))
    try Data(metadata.replacingOccurrences(of: "1.0.0", with: "1.0.1").utf8).write(to: file)
    try Data("function run(name,args,host) { return host.read(args.text); }".utf8).write(to: script)
    _ = try catalog.install(from: folder)
    XCTAssertThrowsError(try catalog.active(id))
    XCTAssertThrowsError(try catalog.setEnabled(true, plugin: first))
    try catalog.setEnabled(true, plugin: XCTUnwrap(catalog.list().first { $0.id == id }))
    XCTAssertThrowsError(try PluginRuntime.run(catalog.active(id), command: "upper", arguments: ["text": "test"]) { file }) {
      XCTAssertTrue($0.localizedDescription.contains("权限"))
    }
    try catalog.uninstall(id)
    XCTAssertNil(try catalog.list().first { $0.id == id })
    XCTAssertThrowsError(try catalog.active(id))
  }

  func testIncompatibleOrBrokenPackageDoesNotReplaceWorkingPlugin() throws {
    let folder = root.appending(path: "bad")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: bundled.appending(path: "Agent.codefolioplugin"), to: folder)
    let catalog = try PluginCatalog(folder: root.appending(path: "state"), bundled: bundled)
    XCTAssertThrowsError(try catalog.install(from: folder))
    let manifest = folder.appending(path: "manifest.json")
    let original = try String(contentsOf: manifest, encoding: .utf8).replacingOccurrences(of: "app.codefolio.agent", with: "test.example")
    try Data(original.replacingOccurrences(of: "\"apiVersion\": 1", with: "\"apiVersion\": 2").utf8).write(to: manifest)
    XCTAssertThrowsError(try catalog.install(from: folder))
    try Data(original.utf8).write(to: manifest)
    try Data("function invalid({".utf8).write(to: folder.appending(path: "main.js"))
    XCTAssertThrowsError(try catalog.install(from: folder))
    XCTAssertEqual(try catalog.list().count, 1)
  }
}

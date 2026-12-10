import AppKit
import CodefolioData
import SwiftUI
import UniformTypeIdentifiers

struct PluginPreferences: View {
  @Environment(\.dismiss) private var dismiss
  @State private var plugins: [ManagedPlugin] = []
  @State private var selection: String?
  @State private var failure: String?
  @State private var removing: ManagedPlugin?
  @State private var connectionFormat = ConnectionFormat.codex
  @State private var copied = false
  @State private var commandSheet: PluginAction?
  private enum ConnectionFormat: String, CaseIterable { case codex = "Codex", json = "MCP JSON" }
  private var selected: ManagedPlugin? { plugins.first { $0.id == selection } }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("插件管理").font(.headline)
        Spacer()
        Button("安装插件…", action: install)
      }.padding(.horizontal, 20).padding(.vertical, 14)
      Divider()
      HStack(spacing: 0) {
        List(selection: $selection) {
          ForEach([true, false], id: \.self) { builtin in
            let group = plugins.filter { $0.builtIn == builtin }
            if !group.isEmpty {
              Section(builtin ? "内置" : "已安装") {
                ForEach(group) { plugin in
                  Label(plugin.manifest.name, systemImage: "puzzlepiece.extension").tag(plugin.id)
                }
              }
            }
          }
        }.listStyle(.sidebar).frame(width: 170)
        Divider()
        if let selected {
          ScrollView { detail(selected).padding(20).frame(maxWidth: .infinity, alignment: .leading) }
        } else {
          ContentUnavailableView("请选择插件", systemImage: "puzzlepiece.extension").frame(maxWidth: .infinity)
        }
      }
      Divider()
      HStack {
        if let selected, !selected.builtIn {
          Button("卸载插件…", role: .destructive) { removing = selected }
        }
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }.padding(.horizontal, 20).padding(.vertical, 12)
    }
    .frame(width: 620, height: 435)
    .onAppear { refresh() }
    .onChange(of: selection) { copied = false }
    .onChange(of: connectionFormat) { copied = false }
    .confirmationDialog("卸载「\(removing?.manifest.name ?? "")」？",
                        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                        titleVisibility: .visible, presenting: removing) { plugin in
      Button("卸载", role: .destructive) { change { try $0.uninstall(plugin.id) } }
      Button("取消", role: .cancel) {}
    }
    .sheet(item: $commandSheet) { action in PluginCommandView(action: action) }
    .alert("插件操作失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("好") { failure = nil }
    } message: { Text(failure ?? "") }
  }

  private func detail(_ plugin: ManagedPlugin) -> some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack(alignment: .center) {
        VStack(alignment: .leading, spacing: 3) {
          Text(plugin.manifest.name).font(.title2.weight(.semibold))
          Text("版本 \(plugin.manifest.version)").font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Toggle("启用插件", isOn: Binding(get: { plugin.enabled }, set: { enabled in
          change { try $0.setEnabled(enabled, plugin: plugin) }
        })).toggleStyle(.switch).accessibilityLabel("启用" + plugin.manifest.name)
      }
      Text(plugin.manifest.summary).font(.callout).foregroundStyle(.secondary)
      Divider()
      VStack(alignment: .leading, spacing: 5) {
        Text("资料库权限").font(.headline)
        if plugin.manifest.permissions.isEmpty { Text("无").foregroundStyle(.secondary) }
        ForEach(plugin.manifest.permissions, id: \.self) { permission in
          Label(permission.title, systemImage: permission == .search ? "magnifyingglass" : "doc.plaintext")
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("可用命令").font(.headline)
        ForEach(plugin.manifest.commands, id: \.name) { command in
          VStack(alignment: .leading, spacing: 2) {
            HStack {
              Text(command.name).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
              Spacer()
              Button("运行…") { commandSheet = PluginAction(pluginID: plugin.id, command: command) }
                .controlSize(.small).disabled(!plugin.enabled).accessibilityLabel("运行 " + command.name)
            }
            Text(command.description).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      if plugin.enabled {
        Divider()
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("连接 Agent").font(.headline)
            Spacer()
            Picker("配置格式", selection: $connectionFormat) {
              ForEach(ConnectionFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize()
          }
          let configuration = connection(plugin)
          Text(configuration).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
          Button(copied ? "已复制" : (connectionFormat == .codex ? "复制连接命令" : "复制配置")) {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(configuration, forType: .string)
          }
        }
      }
    }
  }

  private func connection(_ plugin: ManagedPlugin) -> String {
    let cli = Bundle.main.bundleURL.appending(path: "Contents/Helpers/codefolio").path
    let args = ["plugin", "serve", plugin.id]
    let serverName = plugin.id.replacingOccurrences(of: ".", with: "-")
    if connectionFormat == .codex {
      let quoted = "'" + cli.replacingOccurrences(of: "'", with: "'\\''") + "'"
      return "codex mcp add \(serverName) -- \(quoted) \(args.joined(separator: " "))"
    }
    let config = ["mcpServers": [serverName: ["command": cli, "args": args] as [String: Any]]]
    let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
  }

  private func refresh(select id: String? = nil) {
    do {
      plugins = try PluginCatalog.local().list()
      if let id { selection = id }
      if !plugins.contains(where: { $0.id == selection }) { selection = plugins.first?.id }
    } catch { failure = error.localizedDescription }
  }

  private func change(_ operation: (PluginCatalog) throws -> Void) {
    do {
      try operation(PluginCatalog.local())
      refresh()
    } catch { refresh(); failure = error.localizedDescription }
  }

  private func install() {
    let panel = NSOpenPanel()
    panel.title = "安装 Codefolio 插件"
    panel.message = "选择 .codefolioplugin 文件夹或其中的 manifest.json。"
    panel.allowedContentTypes = [.json, .folder]
    panel.canChooseDirectories = true
    panel.canChooseFiles = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let folder = url.lastPathComponent == "manifest.json" ? url.deletingLastPathComponent() : url
      let id = try PluginCatalog.local().install(from: folder)
      refresh(select: id)
    } catch { failure = error.localizedDescription }
  }
}

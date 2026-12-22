import AppKit
import CodefolioData
import SwiftUI

struct IntegrationPreferences: View {
  @ObservedObject var model: LibraryModel
  @ObservedObject var tools: LibraryTools
  @AppStorage("snippetGistLinks") private var linksData = Data()
  @State private var connected = false
  @State private var showLogin = false
  @State private var showGists = false
  @State private var showModels = false
  @State private var showPlugins = false
  @State private var showCLI = false
  @State private var token = ""
  @State private var feedback: String?
  @State private var busy = false
  @State private var page = 0
  @State private var gists: [GistClient.RemoteGist] = []
  @State private var selection: String?
  @State private var hasMore = true
  @Environment(\.colorScheme) private var scheme
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme) }

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      row("片段助手", icon: "sparkles", detail: "配置 Ollama、ChatGPT 订阅、API 密钥与自定义接口。") {
        Button("模型与权限…") { showModels = true }
      }.background(palette.panel, in: RoundedRectangle(cornerRadius: 8))
      row("Codefolio 插件", icon: "puzzlepiece.extension", detail: "管理 Agent 接入与本机安装的扩展。") {
        Button("管理插件…") { showPlugins = true }
      }.background(palette.panel, in: RoundedRectangle(cornerRadius: 8))
      VStack(alignment: .leading, spacing: 4) {
        Toggle("允许启动器访问本机片段", isOn: Binding(get: { tools.launcherEnabled }, set: tools.setLauncherEnabled))
        Text("启用后，启动器和命令行可读取本机片段的标题、标签和代码。").font(.caption).foregroundStyle(.secondary)
      }
      VStack(spacing: 0) {
        row("GitHub Gist", icon: "chevron.left.forwardslash.chevron.right", detail: "连接 GitHub，发布、更新或导入 Gist。") {
          if connected { Button("导入 Gist…") { feedback = nil; showGists = true } }
          Button(connected ? "账户…" : "连接…") { token = ""; feedback = nil; showLogin = true }
        }
        Divider().padding(.leading, 47)
        row("Alfred 工作流", icon: "bolt.circle", detail: "输入 codefolio 查找，Return 复制，⌥ Return 打开。") {
          Button("安装工作流") {
            if let url = resource("Codefolio", ext: "alfredworkflow", folder: "Launchers/alfred") { NSWorkspace.shared.open(url) }
          }
        }
        Divider().padding(.leading, 47)
        row("Raycast", icon: "raycast-symbol", detail: "通过 Script Commands 搜索片段并复制指定子片段。") {
          Button("显示脚本") { reveal("codefolio-search", ext: "sh", folder: "Launchers/raycast") }
        }
        Divider().padding(.leading, 47)
        row("ZTools", icon: "bolt.square", detail: "在开发者工具中加载 plugin.json。") {
          Button("显示插件") { reveal("plugin", ext: "json", folder: "Launchers/ztools") }
        }
        Divider().padding(.leading, 47)
        row("uTools", icon: "square.grid.2x2", detail: "在开发者工具中导入 plugin.json。") {
          Button("显示插件") { reveal("plugin", ext: "json", folder: "Launchers/utools") }
        }
        Divider().padding(.leading, 47)
        row("命令行工具", icon: "terminal", detail: "以只读命令查询本机片段。搜索可输出 JSON。") {
          Button("使用说明…") { showCLI = true }
        }
      }.background(palette.panel, in: RoundedRectangle(cornerRadius: 8))
    }
    .onAppear { connected = Vault.get(GistClient.credentialService) != nil }
    .sheet(isPresented: $showModels) { ModelConnectionsView(model: model) }
    .sheet(isPresented: $showLogin) { account }
    .sheet(isPresented: $showGists) {
      gistBrowser
        .task { gists = []; page = 0; hasMore = true; await loadPage() }
    }
    .sheet(isPresented: $showPlugins) { PluginPreferences() }
    .sheet(isPresented: $showCLI) { cliGuide }
  }

  private func row<Actions: View>(_ title: String, icon: String, detail: String,
                                   @ViewBuilder actions: () -> Actions) -> some View {
    HStack(spacing: 11) {
      Image(systemName: icon == "raycast-symbol" ? "sparkle.magnifyingglass" : icon)
        .font(.system(size: 17)).foregroundStyle(palette.muted).frame(width: 22)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.body.weight(.semibold))
        Text(detail).font(.caption).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading)
      actions().controlSize(.small)
    }.padding(.horizontal, 12).padding(.vertical, 9)
  }

  private var account: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("GitHub Gist 账户").font(.headline)
      Text(connected ? "GitHub 令牌已保存在钥匙串。" : "使用具有 Gist 读取或写入权限的 GitHub 令牌。")
      SecureField(connected ? "替换令牌" : "GitHub 令牌", text: $token)
      Link("在 GitHub 管理令牌", destination: URL(string: "https://github.com/settings/tokens")!)
      if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
      HStack {
        if connected {
          Button("断开连接", role: .destructive) {
            do {
              try Vault.remove(GistClient.credentialService)
              connected = false
              showLogin = false
            } catch { feedback = error.localizedDescription }
          }.disabled(busy)
        }
        Spacer()
        Button("关闭") { showLogin = false }.keyboardShortcut(.cancelAction).disabled(busy)
        Button("验证并保存") {
          let credential = token.trimmingCharacters(in: .whitespacesAndNewlines)
          token = ""
          busy = true
          Task {
            defer { busy = false }
            do {
              _ = try await GistClient.list(token: credential)
              try Vault.set(credential, service: GistClient.credentialService)
              connected = true
              showLogin = false
            } catch { feedback = error.localizedDescription }
          }
        }.buttonStyle(.borderedProminent).disabled(busy || token.isEmpty)
      }
    }.padding(20).frame(width: 420)
      .interactiveDismissDisabled(busy)
  }

  private var gistBrowser: some View {
    VStack(alignment: .leading, spacing: 11) {
      Text("从 GitHub 导入 Gist").font(.headline)
      List(selection: $selection) {
        ForEach(gists) { gist in
          HStack {
            Text(gist.title).lineLimit(1)
            Spacer()
            Text(gist.isPublic ? "公开" : "非公开").foregroundStyle(.secondary)
          }.tag(gist.id)
        }
      }.frame(height: 236)
      if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
      HStack {
        Button("加载更多") { Task { await loadPage() } }.disabled(busy || !hasMore)
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button("关闭") { showGists = false }.keyboardShortcut(.cancelAction).disabled(busy)
        Button("导入所选", action: importSelected).buttonStyle(.borderedProminent)
          .disabled(busy || selection == nil)
      }
    }.padding(20).frame(width: 470)
      .interactiveDismissDisabled(busy)
  }

  private var cliGuide: some View {
    let sample = "\"/Applications/Codefolio.app/Contents/Helpers/codefolio\""
    return VStack(alignment: .leading, spacing: 12) {
      Text("用命令行访问资料库").font(.headline)
      Text("先开启本机片段访问。将 App 放入「应用程序」，在终端运行下列命令。")
      Text(sample + " search \"Swift\"\n" + sample + " read <子片段 ID>")
        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
      HStack {
        Spacer()
        Button("显示命令行工具") {
          let cli = Bundle.main.bundleURL.appending(path: "Contents/Helpers/codefolio")
          NSWorkspace.shared.activateFileViewerSelecting([cli])
        }
        Button("关闭") { showCLI = false }.keyboardShortcut(.cancelAction)
      }
    }.padding(20).frame(width: 520)
  }

  private func loadPage() async {
    guard !busy, let credential = Vault.get(GistClient.credentialService) else { return }
    busy = true
    defer { busy = false }
    do {
      let added = try await GistClient.list(token: credential, page: page + 1)
      let current = Set(gists.map(\.id))
      gists += added.filter { !current.contains($0.id) }
      page += 1
      hasMore = added.count == 30
      feedback = gists.isEmpty ? "此账户没有 Gist。" : nil
    } catch { feedback = error.localizedDescription }
  }

  private func importSelected() {
    guard let selection, let credential = Vault.get(GistClient.credentialService) else { return }
    var saved = (try? JSONDecoder().decode([String: GistReference].self, from: linksData)) ?? [:]
    if saved.contains(where: { id, reference in reference.id == selection && model.ledger.entries[id]?.deleted == false }) {
      feedback = "此 Gist 已在资料库中。"
      return
    }
    busy = true
    Task {
      defer { busy = false }
      do {
        let gist = try await GistClient.fetch(selection, token: credential)
        let entry = try gist.snippet()
        guard model.save(entry) else { feedback = model.error; return }
        saved[entry.id] = gist.reference
        linksData = try JSONEncoder().encode(saved)
        feedback = "已导入「\(entry.title)」。"
      } catch { feedback = error.localizedDescription }
    }
  }

  private func resource(_ name: String, ext: String, folder: String) -> URL? {
    let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: folder)
    if url == nil { tools.error = "当前应用包缺少 \(name).\(ext)。" }
    return url
  }

  private func reveal(_ name: String, ext: String, folder: String) {
    if let file = resource(name, ext: ext, folder: folder) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
  }
}

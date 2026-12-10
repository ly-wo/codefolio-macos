import AppKit
import CodefolioData
import SwiftUI
import UniformTypeIdentifiers

struct SyncPreferences: View {
  @ObservedObject var model: LibraryModel
  @State private var provider = Provider.webDAV
  @State private var address = ""
  @State private var username = ""
  @State private var secret = ""
  @State private var choosingLocation = false
  @State private var restoreLocation = false
  @State private var failure: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      PreferenceRow("同步方式") {
        Picker("同步方式", selection: $provider) {
          ForEach(Provider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(width: 248)
      }
      PreferenceRow("同步状态") {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 10) {
            Circle().fill(model.syncError != nil ? .orange : model.hasSyncConnection ? .green : .secondary)
              .frame(width: 7, height: 7)
            Text(model.status)
            Button("立即同步") { Task { await model.sync(force: true) } }
              .disabled(model.busy || !model.hasSyncConnection)
            if model.hasSyncConnection {
              Button("断开同步", action: model.disconnectSync).disabled(model.busy)
            }
          }
          if let lastSync = model.ledger.lastSync {
            Text("上次同步 \(lastSync.formatted(date: .abbreviated, time: .shortened))")
              .font(.caption).foregroundStyle(.secondary)
          }
          if let error = model.error ?? model.syncError {
            Text(error).font(.caption).foregroundStyle(.orange)
          }
        }
      }
      PreferenceRow("自动同步") {
        Toggle("资料库更新后和定期同步", isOn: Binding(
          get: { model.ledger.syncPaused != true }, set: { model.setSyncPaused(!$0) }
        )).disabled(!model.hasSyncConnection)
      }
      Divider()
      PreferenceRow(provider == .webDAV ? "WebDAV 目录" : "服务地址") {
        TextField("服务器地址", text: $address,
                  prompt: Text(provider == .webDAV ? "https://server.example/webdav/Codefolio/" : "https://"))
          .labelsHidden().frame(maxWidth: 408)
      }
      if provider == .webDAV {
        PreferenceRow("用户名") { TextField("用户名", text: $username).labelsHidden().frame(maxWidth: 282) }
      }
      PreferenceRow(provider == .webDAV ? "密码" : "访问密钥") {
        SecureField(provider == .webDAV ? "WebDAV 密码" : "访问密钥", text: $secret)
          .labelsHidden().frame(maxWidth: 282)
      }
      PreferenceRow("") {
        VStack(alignment: .leading, spacing: 7) {
          Button("连接并同步", action: connect)
            .buttonStyle(.borderedProminent)
            .disabled(model.busy || address.isEmpty || secret.isEmpty || (provider == .webDAV && username.isEmpty))
          Text(provider == .webDAV
               ? "支持 HTTP 和 HTTPS。填写服务器根地址时，使用 Codefolio 子目录。"
               : "使用现有 Codefolio 服务的设备可继续通过服务地址同步。")
            .font(.caption).foregroundStyle(.secondary)
          if provider == .webDAV && address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://") {
            Text("HTTP 连接不会加密密码和资料库内容。")
              .font(.caption).foregroundStyle(.secondary)
          }
          if changingProvider {
            Text("切换服务时会将本机资料库加入目标，冲突版本会保留为独立副本。")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      Divider()
      PreferenceRow("本机资料库") {
        VStack(alignment: .leading, spacing: 9) {
          Label(model.libraryURL.path, systemImage: "doc")
            .lineLimit(1).truncationMode(.middle).help(model.libraryURL.path).textSelection(.enabled)
          HStack {
            Button("移动资料库…") { choosingLocation = true }.disabled(model.busy)
            Button("打开资料库…") {
              let panel = NSOpenPanel()
              panel.allowedContentTypes = [UTType(exportedAs: "app.codefolio.library")]
              guard panel.runModal() == .OK, let url = panel.url else { return }
              do {
                try model.openLibrary(at: url)
                provider = model.ledger.endpoint == nil ? .webDAV : .codefolio
                loadAddress()
              } catch { failure = error.localizedDescription }
            }.disabled(model.busy)
            Button("在 Finder 中显示") {
              let url = model.libraryURL
              if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
              else { NSWorkspace.shared.open(url.deletingLastPathComponent()) }
            }.disabled(!FileManager.default.fileExists(atPath: model.libraryURL.deletingLastPathComponent().path))
            Button("还原为默认…") { restoreLocation = true }
              .disabled(model.busy || model.libraryURL == model.defaultLibraryURL)
          }
        }
      }
    }
    .onAppear {
      provider = model.ledger.endpoint == nil ? .webDAV : .codefolio
      loadAddress()
    }
    .onChange(of: provider) { loadAddress() }
    .fileImporter(isPresented: $choosingLocation, allowedContentTypes: [.folder]) { result in
      do { try move(to: result.get()) }
      catch { failure = error.localizedDescription }
    }
    .confirmationDialog("移动回默认位置？", isPresented: $restoreLocation, titleVisibility: .visible) {
      Button("移回默认位置") {
        do { try move(to: model.defaultLibraryURL.deletingLastPathComponent()) }
        catch { failure = error.localizedDescription }
      }
    } message: { Text("资料库的同步设置和待同步更改会一起移动。") }
    .alert("资料库操作失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("好") { failure = nil }
    } message: { Text(failure ?? "") }
  }

  private func move(to folder: URL) throws {
    let scoped = folder.startAccessingSecurityScopedResource()
    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
    try model.relocateLibrary(to: folder)
  }

  private var changingProvider: Bool {
    if provider == .webDAV, let settings = model.ledger.webDAV { return address != settings.address }
    if provider == .codefolio, let endpoint = model.ledger.endpoint { return address != endpoint }
    return model.hasSyncConnection
  }

  private func loadAddress() {
    address = (provider == .webDAV ? model.ledger.webDAV?.address : model.ledger.endpoint) ?? ""
    username = model.ledger.webDAV?.username ?? ""
    secret = ""
  }

  private func connect() {
    let credential = secret
    secret = ""
    switch provider {
    case .webDAV:
      let enteredAddress = address
      Task {
        await model.connectWebDAV(address: enteredAddress, username: username, password: credential)
        if provider == .webDAV, address == enteredAddress, model.error == nil, let settings = model.ledger.webDAV {
          address = settings.address
        }
      }
    case .codefolio:
      Task { await model.connect(address: address, token: credential) }
    }
  }

  private enum Provider: String, CaseIterable {
    case webDAV = "WebDAV"
    case codefolio = "Codefolio 服务"
  }
}

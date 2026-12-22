import SwiftUI
import CodefolioData

@MainActor
struct ModelConnectionsView: View {
  @ObservedObject var model: LibraryModel
  @ObservedObject private var store = AssistantStore.shared
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @State private var draft = AssistantConnection(.local)
  @State private var secret = ""
  @State private var reveal = false
  @State private var privacy = false
  @State private var models: [String] = []
  @State private var status = ""
  @State private var failed = false
  @State private var tested = false
  @State private var job: Task<Void, Never>?
  @State private var removeConfirmation = false
  @State private var manualConfirmation = false
  @State private var discardTarget: AssistantConnection?
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme) }
  private var active: AssistantConnection? { store.profile(model.assistantScope.active) }
  private var plan: ChatGPTAuthorization { .connection(draft.id) }
  private var savedConfiguration: Bool {
    store.profile(draft.id) == draft && secret.isEmpty && !draft.model.isEmpty &&
      (!draft.needsKey || store.canReuse(draft))
  }

  private var ready: Bool {
    !draft.name.isEmpty && !draft.model.isEmpty && (tested || savedConfiguration || draft.kind == .custom)
      && (!draft.needsKey || !secret.isEmpty || store.canReuse(draft))
      && (draft.kind != .subscription || models.contains(draft.model) || savedConfiguration)
      && (!savedConfiguration || active?.id != draft.id)
      && (draft.kind != .subscription || plan.hasPlanAccess)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Label("片段助手", systemImage: "sparkles").font(.headline)
        Spacer()
        Picker("设置", selection: $privacy) {
          Text("模型连接").tag(false)
          Text("权限范围").tag(true)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 180)
      }.padding(.horizontal, 18).frame(height: 52)
      Divider()
      Group {
        if privacy { permissions }
        else {
          HStack(spacing: 0) {
            sidebar.frame(width: 173).background(palette.panel)
            Divider()
            ScrollView {
              if store.connections.isEmpty {
                ContentUnavailableView("添加模型连接", systemImage: "sparkles", description: Text("从左下角添加本机或远端服务。"))
              } else { form.padding(17) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }.frame(height: 386).disabled(job != nil)
      Divider()
      HStack(spacing: 9) {
        if job != nil {
          ProgressView().controlSize(.small)
          Text(status).lineLimit(1)
          Spacer()
          Button("取消") { job?.cancel() }
        } else {
          Text(active.map { "默认 · " + $0.name } ?? "生成已关闭")
            .foregroundStyle(.secondary).lineLimit(1)
          if active != nil { Button("关闭生成") { activate(nil) }.buttonStyle(.link) }
          Spacer()
          Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
          if !privacy && !store.connections.isEmpty {
            Button("测试连接") { run("读取模型列表…") { try await probe() } }
              .disabled(draft.kind == .subscription && !plan.hasPlanAccess)
            Button(savedConfiguration ? "设为默认" : "保存并设为默认") {
              if savedConfiguration { activate(draft.id) }
              else if !tested { manualConfirmation = true }
              else { save() }
            }.buttonStyle(.borderedProminent).disabled(!ready)
          }
        }
      }.controlSize(.small).padding(.horizontal, 16).frame(height: 48).background(palette.panel)
    }
    .background(palette.canvas).tint(palette.accent).frame(width: 650)
    .interactiveDismissDisabled(job != nil)
    .onAppear { if let first = active ?? store.connections.first { select(first) } }
    .onDisappear { job?.cancel(); secret = "" }
    .onChange(of: model.librarySession) { job?.cancel(); dismiss() }
    .confirmationDialog("移除这个连接及其本机凭据？", isPresented: $removeConfirmation) {
      Button("移除连接", role: .destructive) { delete() }
    }
    .confirmationDialog("此网关未验证模型列表。使用手填的模型和地址？", isPresented: $manualConfirmation) {
      Button("保存手动配置") { save() }
    }
    .confirmationDialog("放弃未保存的连接修改？", isPresented: Binding(
      get: { discardTarget != nil }, set: { if !$0 { discardTarget = nil } })) {
      if let target = discardTarget { Button("放弃修改", role: .destructive) { select(target) } }
    }
  }

  private var sidebar: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(spacing: 3) {
          ForEach(store.connections) { item in
            Button {
              guard item.id != draft.id else { return }
              if store.profile(draft.id) != draft || !secret.isEmpty { discardTarget = item } else { select(item) }
            } label: {
              HStack(spacing: 8) {
                Image(systemName: icon(item.kind)).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                  Text(item.name).fontWeight(.medium)
                  Text(item.model.isEmpty ? "待配置" : item.model).font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1)
                Spacer(minLength: 0)
                if item.id == active?.id { Circle().fill(palette.success).frame(width: 7, height: 7) }
              }.padding(.horizontal, 8).frame(height: 45).contentShape(Rectangle())
                .background(item.id == draft.id ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain)
          }
        }.padding(8)
      }
      Divider()
      HStack {
        Menu("添加连接", systemImage: "plus") {
          ForEach(AssistantConnection.Kind.allCases, id: \.self) { kind in
            Button(kind.rawValue) { select(store.add(kind)) }
          }
        }.menuStyle(.borderlessButton).fixedSize()
        Spacer()
        Button { removeConfirmation = true } label: { Image(systemName: "trash") }
          .buttonStyle(.plain).help("删除连接").disabled(store.connections.isEmpty)
      }.padding(11)
    }
  }

  private func icon(_ kind: AssistantConnection.Kind) -> String {
    switch kind {
    case .local: "desktopcomputer"
    case .remote: "server.rack"
    case .cloud: "cloud"
    case .subscription: "sparkles"
    case .api: "chevron.left.forwardslash.chevron.right"
    case .custom: "slider.horizontal.3"
    }
  }

  private var form: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(draft.kind.rawValue).font(.headline)
        Spacer()
        if tested { Label("已读取模型", systemImage: "checkmark").foregroundStyle(palette.success).font(.caption) }
      }
      if !status.isEmpty {
        Text(status).foregroundStyle(failed ? palette.warning : palette.muted)
          .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
      field("连接名称") { TextField("连接名称", text: $draft.name) }
      if draft.kind == .subscription {
        subscription
      } else {
        if draft.kind == .custom {
          field("接口协议") {
            Picker("接口协议", selection: secured(\.wire)) {
              Text("Chat Completions").tag(AssistantConnection.Wire.chat)
              Text("Responses").tag(AssistantConnection.Wire.responses)
            }.labelsHidden().pickerStyle(.segmented)
          }
        }
        field("服务地址") {
          if draft.configurableAddress {
            TextField(draft.wire == .ollama ? "https://host/ollama" : "https://host/v1", text: secured(\.address))
              .accessibilityLabel("服务地址")
          } else { Text(draft.address).textSelection(.enabled) }
        }
        if draft.kind == .remote || draft.kind == .custom {
          field("身份验证") {
            Picker("身份验证", selection: secured(\.auth)) {
              ForEach(AssistantConnection.Auth.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden()
          }
        }
        if draft.requiresLANConsent {
          field("明文连接") {
            Toggle("允许可信内网 HTTP，仅限免密，正文可能被读取", isOn: $draft.allowInsecureLAN)
              .font(.caption).disabled(draft.needsKey)
          }
        }
        if draft.auth == .header { field("请求头") { TextField("X-API-Key", text: secured(\.header)) } }
        if draft.needsKey { credential }
      }
      field("模型") {
        if draft.kind == .subscription {
          Text(draft.model.isEmpty ? "登录后选择可用模型" : draft.model).lineLimit(1)
        } else {
          TextField("测试连接或输入模型 ID", text: $draft.model).accessibilityLabel("模型 ID")
        }
        if !models.isEmpty {
          Menu("选择模型") {
            ForEach(models, id: \.self) { name in Button(name) { draft.model = name } }
          }.fixedSize()
        }
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(draft.billing).fontWeight(.medium)
        Text("测试连接仅读取模型列表。生成前会确认发往的地址与内容。").foregroundStyle(.secondary)
      }.font(.caption).padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.panel, in: RoundedRectangle(cornerRadius: 7))
    }.textFieldStyle(.roundedBorder).controlSize(.small)
  }

  private func field<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
    HStack(spacing: 9) {
      Text(label).frame(width: 60, alignment: .trailing).foregroundStyle(.secondary)
      HStack(spacing: 6) { content() }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var credential: some View {
    field("密钥") {
      let hint = store.canReuse(draft) ? "已存入钥匙串，输入可替换" : "API 密钥"
      let binding = Binding<String>(get: { secret }, set: { secret = $0; resetTest() })
      if reveal { TextField(hint, text: binding) }
      else { SecureField(hint, text: binding) }
      Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
        .buttonStyle(.plain).help("显示或隐藏输入")
      if store.canReuse(draft) {
        Button("清除") {
          do {
            try store.clearKey(draft.id)
            if active?.id == draft.id { activate(nil) }
            draft.credentialID = nil; secret = ""; resetTest()
          } catch { show(error) }
        }
      }
    }
  }

  private var subscription: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(plan.hasPlanAccess ? "已授权 · \(plan.accountLabel ?? "ChatGPT")" :
            plan.isSignedIn ? "已登录，尚未取得套餐使用权限" : "在系统浏览器登录并授权使用 ChatGPT 套餐，无需 API 密钥。")
        .font(.callout)
      HStack {
        Button(plan.isSignedIn ? "重新授权" : "使用 ChatGPT 登录") {
          run("等待浏览器授权…") {
            resetTest()
            try await plan.signIn()
            store.invalidateSessions()
            try await probe()
          }
        }.disabled(!ChatGPTAuthorization.isAvailable)
        if plan.isSignedIn {
          Button("退出登录") {
            run("正在退出…") {
              defer { resetTest(); store.invalidateSessions(); if active?.id == draft.id { activate(nil) } }
              try await plan.revokeAndSignOut()
            }
          }
        }
        Link("查看用量", destination: URL(string: "https://chatgpt.com/settings/usage")!)
      }
      if !ChatGPTAuthorization.isAvailable { Text("当前分发版本未启用订阅授权。").font(.caption) }
    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
      .background(palette.panel, in: RoundedRectangle(cornerRadius: 8))
  }

  private var permissions: some View {
    let folders = model.collections.filter { $0.kind == "folder" && !$0.deleted }
    return VStack(alignment: .leading, spacing: 10) {
      Text("排除以下文件夹及其子目录").font(.headline)
      Text("仅对当前资料库生效。勾选后不可发送其中的片段，外部 Agent 的权限单独管理。")
        .font(.callout).foregroundStyle(.secondary)
      ScrollView {
        if folders.isEmpty { Text("暂无文件夹").foregroundStyle(.secondary).padding() }
        LazyVStack(alignment: .leading, spacing: 9) {
          ForEach(FolderOutline.rows(in: folders, expanded: Set(folders.map(\.id)), filter: "", sortedByTitle: true)) { row in
            Toggle(row.folder.title, isOn: Binding(get: { model.assistantScope.excluded.contains(row.id) }, set: { value in
              var scope = model.assistantScope
              if value { scope.excluded.insert(row.id) } else { scope.excluded.remove(row.id) }
              model.authorizeAssistant(scope)
            })).padding(.leading, CGFloat(min(row.depth, 12)) * 14)
          }
        }.padding(12)
      }.background(palette.panel, in: RoundedRectangle(cornerRadius: 7))
      Label("每次发送前确认范围，拦截疑似密钥。凭据与设置不会随资料库同步。", systemImage: "lock")
        .font(.caption).foregroundStyle(.secondary)
    }.padding(18)
  }


  private func secured<Value: Equatable>(_ path: WritableKeyPath<AssistantConnection, Value>) -> Binding<Value> {
    Binding(get: { draft[keyPath: path] }, set: { value in
      guard draft[keyPath: path] != value else { return }
      draft[keyPath: path] = value
      if path != \AssistantConnection.wire as AnyKeyPath {
        secret = ""; draft.credentialID = nil; draft.allowInsecureLAN = false; reveal = false
      }
      resetTest()
    })
  }

  private func resetTest() { models = []; tested = false; status = ""; failed = false }

  private func select(_ item: AssistantConnection) {
    draft = item; secret = ""; reveal = false; resetTest()
  }

  private func activate(_ id: UUID?) {
    var scope = model.assistantScope
    scope.active = id
    model.authorizeAssistant(scope)
    status = id == nil ? "此资料库已关闭生成。" : "已为当前资料库启用 \(draft.name)。"
    failed = false
  }

  private func show(_ error: Error) {
    status = error is CancellationError ? "已取消。" : error.localizedDescription
    failed = true
  }

  private func run(_ title: String, _ operation: @escaping @MainActor () async throws -> Void) {
    guard job == nil else { return }
    status = title; failed = false
    job = Task {
      defer { job = nil }
      do { try await operation() } catch { show(error) }
    }
  }

  private func probe() async throws {
    resetTest()
    status = "正在读取模型列表…"
    let client = try await store.client(draft, key: secret)
    models = try await client.models()
    try Task.checkCancellation()
    if !models.contains(draft.model) { draft.model = models.first ?? "" }
    tested = true
    status = "找到 \(models.count) 个模型，尚未调用推理。"
  }

  private func save() {
    do {
      try store.save(draft, key: secret)
      if let current = store.profile(draft.id) { select(current) }
      activate(draft.id)
    } catch { show(error) }
  }

  private func delete() {
    run("正在移除连接…") {
      if draft.kind == .subscription { try await plan.revokeAndForget() }
      if active?.id == draft.id { activate(nil) }
      try store.remove(draft.id)
      select(store.connections.first ?? AssistantConnection(.local))
    }
  }
}

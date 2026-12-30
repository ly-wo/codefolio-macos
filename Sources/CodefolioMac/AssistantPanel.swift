import AppKit
import SwiftUI
import CodefolioData

@MainActor
final class AssistantEditor: ObservableObject {
  weak var text: NSTextView?
  var fragmentID: String?
  struct Target: Identifiable {
    let id = UUID()
    let session: UUID
    let entry: Entry
    let fragment: Fragment
    let selection: NSRange?
    let action: AssistantPrompt.Action
  }
  struct Undo {
    let session: UUID
    let entry: Entry
    let applied: Fragment
    let original: Fragment
    var replaced: Bool { applied.id == original.id }
  }
  @Published var target: Target?
  @Published var undo: Undo?
  @Published var warning: String?

  func selection(for id: String) -> NSRange? {
    guard fragmentID == id, let text, text.window != nil else { return nil }
    let range = text.selectedRange()
    return range.length == 0 ? nil : range
  }

  func start(model: LibraryModel, entryID: String, fragmentID: String,
             action: AssistantPrompt.Action, locked: Bool) {
    let range = selection(for: fragmentID)
    if let text, text.window?.firstResponder === text { text.window?.makeFirstResponder(nil) }
    guard !locked, let entry = model.ledger.entries[entryID], !entry.deleted,
          let fragment = entry.fragments.first(where: { $0.id == fragmentID }),
          matchesEditor(fragment) else { warning = "原文未保存或已更改，请检查后再试。"; return }
    if let range, Range(range, in: fragment.content) == nil {
      warning = "选区已变化，请重新选择。"; return
    }
    guard !fragment.content.isEmpty else { warning = "请先输入代码。"; return }
    warning = nil
    target = Target(session: model.librarySession, entry: entry, fragment: fragment, selection: range, action: action)
  }

  func matchesEditor(_ fragment: Fragment) -> Bool {
    guard fragment.id == fragmentID, let text, text.window != nil else { return true }
    return !text.hasMarkedText() && text.string.utf8.elementsEqual(fragment.content.utf8)
  }

  func revert(model: LibraryModel, currentID: String?, locked: Bool) -> String? {
    guard let undo, !locked, model.librarySession == undo.session, currentID == undo.applied.id,
          let latest = model.ledger.entries[undo.entry.id], AssistantEdit.unchanged(latest, since: undo.entry), matchesEditor(undo.applied) else {
      warning = "标签页已更改，无法安全撤销。"; self.undo = nil; return nil
    }
    do {
      let updated = try AssistantEdit.reverting(undo.applied, original: undo.original, from: latest)
      guard model.save(updated) else { return nil }
      self.undo = nil
      return undo.original.id
    } catch { warning = error.localizedDescription; return nil }
  }
}

@MainActor
struct AssistantPanel: View {
  @ObservedObject var model: LibraryModel
  @ObservedObject var editor: AssistantEditor
  let target: AssistantEditor.Target
  @Binding var selectedFragment: String?
  let palette: WorkspacePalette
  @ObservedObject private var store = AssistantStore.shared
  @AppStorage("snippetEditingLocks") private var locks = Data()
  @State private var action: AssistantPrompt.Action
  @State private var instruction = ""
  @State private var title = "改写"
  @State private var showSettings = false
  @State private var task: Task<Void, Never>?
  @State private var result: Suggestion?
  @State private var feedback = ""
  @State private var copied = false
  @FocusState private var focused: Bool

  private struct Suggestion {
    let edit: AssistantEdit
    let answer: String
    let diff: [AssistantEdit.Line]
    let revision: UUID
  }

  init(model: LibraryModel, editor: AssistantEditor, target: AssistantEditor.Target,
       selectedFragment: Binding<String?>, palette: WorkspacePalette) {
    self.model = model; self.editor = editor; self.target = target
    _selectedFragment = selectedFragment; self.palette = palette
    _action = State(initialValue: target.action)
  }

  private var current: Bool {
    guard target.session == model.librarySession, editor.target?.id == target.id,
          let entry = model.ledger.entries[target.entry.id], !entry.deleted, AssistantEdit.unchanged(entry, since: target.entry),
          (selectedFragment ?? entry.fragments.first?.id) == target.fragment.id,
          editor.matchesEditor(target.fragment) else { return false }
    return (try? JSONDecoder().decode(Set<String>.self, from: locks))?.contains(entry.id) != true
  }

  private var profile: AssistantConnection? { store.profile(model.assistantScope.active) }
  private var permitted: Bool { model.assistantScope.permits(target.entry, ledger: model.ledger) }
  private var preview: String {
    guard let range = target.selection, let span = Range(range, in: target.fragment.content) else {
      return target.fragment.content
    }
    return String(target.fragment.content[span])
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "sparkles").foregroundStyle(palette.accent)
        Text(result == nil ? "片段助手" : action == .explain ? "代码解释" : "改写预览").fontWeight(.semibold)
        Text(target.selection == nil ? "当前标签页" : "选区 · \(preview.count) 字符")
          .font(.caption).foregroundStyle(palette.muted).lineLimit(1)
        Spacer()
        Button { close() } label: { Image(systemName: "xmark") }
          .keyboardShortcut(.cancelAction).help("关闭建议").accessibilityLabel("关闭建议")
      }.padding(.horizontal, 13).frame(height: 36).background(palette.panel)
      Divider()
      if !current {
        unavailable("原文已更改，请关闭后重新生成。")
      } else if profile == nil || !permitted {
        unavailable(profile == nil ? "先为当前资料库选择一个模型连接。" : "此文件夹已排除，无法发送。")
      } else if let result {
        review(result)
      } else if let profile {
        GeometryReader { bounds in
          compose(profile, compact: bounds.size.height < 265)
        }
      }
      if !feedback.isEmpty {
        Text(feedback).foregroundStyle(palette.warning).font(.callout).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 8)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(palette.canvas).controlSize(.small)
    .onAppear { focused = true }
    .onDisappear { task?.cancel() }
    .onChange(of: store.revision) { invalidate() }
    .onChange(of: model.assistantScope) { invalidate() }
    .onChange(of: current) { if !current { invalidate() } }
    .sheet(isPresented: $showSettings) { ModelConnectionsView(model: model) }
  }

  private func unavailable(_ message: String) -> some View {
    VStack(spacing: 12) {
      Text(message).foregroundStyle(palette.muted)
      if current { Button("模型与权限…") { showSettings = true } }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func compose(_ connection: AssistantConnection, compact: Bool) -> some View {
    VStack(alignment: .leading, spacing: compact ? 6 : 10) {
      HStack {
        Picker("操作", selection: $action) {
          Text("改写").tag(AssistantPrompt.Action.rewrite)
          Text("解释").tag(AssistantPrompt.Action.explain)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
        Spacer()
        Button { showSettings = true } label: {
          Label(connection.name, systemImage: "gearshape").lineLimit(1)
        }.buttonStyle(.link).help("模型与权限")
      }.disabled(task != nil)
      if action == .rewrite {
        TextField("改写要求，例如保留中文，缩进改成两个空格", text: $instruction, axis: .vertical)
          .lineLimit(1...(compact ? 2 : 3)).textFieldStyle(.roundedBorder).focused($focused).disabled(task != nil)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
          Text(connection.model + " · " + (connection.httpNotice ?? connection.billing)).fontWeight(.medium)
          if let url = try? connection.endpoint() {
            Text(url.absoluteString).font(.caption.monospaced()).foregroundStyle(palette.muted).textSelection(.enabled)
          }
          if !compact { Divider() }
          Text(compact ? "发送以下正文和要求，请检查敏感信息。" : "只发送以下正文和操作要求。请先检查是否含敏感信息。")
            .foregroundStyle(palette.muted).font(.caption)
          Text(preview).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(compact ? 8 : 11)
      }.background(palette.panel, in: RoundedRectangle(cornerRadius: 7))
      HStack {
        if task != nil { ProgressView().controlSize(.small); Text("正在生成…") }
        Spacer()
        Button("取消") { close() }
        Button("确认发送") { generate(connection) }.buttonStyle(.borderedProminent)
          .disabled(task != nil || (action == .rewrite && instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
      }
    }.padding(compact ? 9 : 12)
  }

  private func review(_ suggestion: Suggestion) -> some View {
    VStack(spacing: 0) {
      ScrollView {
        if action == .rewrite {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(suggestion.diff.indices, id: \.self) { index in
              let line = suggestion.diff[index]
              HStack(alignment: .top, spacing: 8) {
                Text(line.mark).foregroundStyle(line.mark == "+" ? palette.success : palette.warning).frame(width: 18)
                Text(line.text.isEmpty ? " " : line.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
              }.padding(.vertical, 2).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                .background(line.mark == "+" ? Color.green.opacity(0.13) : line.mark == "−" ? Color.red.opacity(0.12) : .clear)
            }
          }.font(.system(size: 12, design: .monospaced)).padding(.vertical, 8)
        } else {
          Text(suggestion.answer).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }
      }
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        if action == .rewrite {
          HStack {
            Text("新标签页").foregroundStyle(palette.muted)
            TextField("名称", text: $title).textFieldStyle(.roundedBorder)
          }
          Text(target.selection == nil ? "替换当前页正文，保留备注和附件。" : "仅替换选中内容，保留备注和附件。")
            .font(.caption).foregroundStyle(palette.muted)
        }
        HStack(spacing: 6) {
          Button("返回") { result = nil; copied = false; feedback = "" }
          Button(copied ? "已复制" : "复制结果") {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(suggestion.answer, forType: .string)
          }
          Spacer(minLength: 0)
          if action == .rewrite {
            Button("存为新标签页") { save(suggestion, replace: false) }
              .help("保留原文，新标签页不复制备注和附件")
            Button("替换") { save(suggestion, replace: true) }.buttonStyle(.borderedProminent)
              .help(target.selection == nil ? "替换当前标签页正文" : "替换选中内容")
          }
        }
      }.padding(12).background(palette.panel)
    }
  }

  private func generate(_ connection: AssistantConnection) {
    guard current, permitted, task == nil else { return }
    feedback = ""
    let revision = store.revision
    task = Task {
      defer { task = nil }
      do {
        let edit = try AssistantEdit(entry: target.entry, fragmentID: target.fragment.id,
                                     selection: target.selection, action: action, instruction: instruction)
        let client = try await store.client(connection)
        try Task.checkCancellation()
        guard current, permitted, store.revision == revision, profile == connection else { throw CancellationError() }
        let answer = try await client.generate(edit.prompt)
        try Task.checkCancellation()
        guard current, permitted, store.revision == revision, profile == connection else { throw CancellationError() }
        let lines = action == .rewrite
          ? await Task.detached(priority: .userInitiated) { edit.differences(answer) }.value : []
        try Task.checkCancellation()
        guard current, permitted, store.revision == revision, profile == connection else { throw CancellationError() }
        if action == .rewrite && answer == edit.prompt.source {
          feedback = "返回内容与原文相同，没有需要保存的改动。"
          return
        }
        result = Suggestion(edit: edit, answer: answer, diff: lines, revision: revision)
      } catch is CancellationError { }
      catch { if !Task.isCancelled { feedback = error.localizedDescription } }
    }
  }

  private func save(_ suggestion: Suggestion, replace: Bool) {
    guard current, permitted, store.revision == suggestion.revision, result?.edit.variantID == suggestion.edit.variantID,
          let latest = model.ledger.entries[target.entry.id] else { return }
    do {
      let draft = try replace
        ? suggestion.edit.replacing(suggestion.answer, in: latest)
        : suggestion.edit.inserting(suggestion.answer, title: title, into: latest)
      let id = replace ? target.fragment.id : suggestion.edit.variantID
      guard let applied = draft.fragments.first(where: { $0.id == id }),
            model.save(draft), let saved = model.ledger.entries[draft.id] else { return }
      editor.undo = .init(session: target.session, entry: saved, applied: applied, original: target.fragment)
      selectedFragment = id
      close()
    } catch { feedback = error.localizedDescription }
  }

  private func invalidate() { task?.cancel(); result = nil; feedback = "" }
  private func close() { invalidate(); editor.target = nil }
}

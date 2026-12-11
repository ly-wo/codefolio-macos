import AppKit
import CodefolioData
import SwiftUI

struct SmartGroupDraft: Identifiable {
  let id = UUID()
  var original: Entry?
  var rule: SmartGroupRule = .group(.any, [.condition(.title, .contains, "")])
}

struct SmartGroupEditor: View {
  @Environment(\.dismiss) private var dismiss
  @State private var name: String
  @State private var rule: SmartGroupRule?
  @FocusState private var naming: Bool
  @State private var help = false
  private let initial: SmartGroupRule
  let save: (String, SmartGroupRule) -> Bool

  init(draft: SmartGroupDraft, save: @escaping (String, SmartGroupRule) -> Bool) {
    initial = draft.rule
    _rule = State(initialValue: draft.rule)
    _name = State(initialValue: draft.original?.title ?? "")
    self.save = save
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Text("智能群组名称：")
        TextField("", text: $name).accessibilityLabel("智能群组名称").focused($naming)
      }
      RuleRows(initial: initial, rule: $rule)
        .frame(maxWidth: .infinity, minHeight: 215, maxHeight: .infinity)
        .border(Color(nsColor: .separatorColor), width: 0.5)
      Text("按住 Option (⌥) 键点按加号，可添加嵌套条件。")
        .font(.callout).foregroundStyle(.secondary)
      HStack {
        Button { help.toggle() } label: { Image(systemName: "questionmark.circle") }
          .buttonStyle(.plain).accessibilityLabel("智能群组帮助")
          .popover(isPresented: $help) {
            Text("「任一」匹配至少一个条件，「全部」匹配每个条件，「无」排除匹配任一条件的片段。片段更改后，群组会自动更新。")
              .padding(14).frame(width: 290)
          }
        Spacer()
        Button { dismiss() } label: { Text("取消").frame(minWidth: 48) }
          .keyboardShortcut(.cancelAction)
        Button {
          if let rule, save(name.trimmingCharacters(in: .whitespacesAndNewlines), rule) { dismiss() }
        } label: { Text("好").frame(minWidth: 48) }
        .keyboardShortcut(.defaultAction)
        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rule?.isValid != true)
      }
    }
    .padding(.horizontal, 20).padding(.vertical, 17)
    .frame(width: 650, height: 350)
    .onAppear { naming = true }
  }
}

private extension SmartGroupRule.Field {
  var title: String {
    switch self {
    case .title: "标题"
    case .content: "正文"
    case .note: "备注"
    case .tag: "标签"
    case .language: "语言"
    case .fragmentTitle: "标签页名称"
    case .folder: "文件夹"
    case .attachment: "附件名称"
    case .keywords: "关键词"
    case .starred: "收藏"
    case .pinned: "置顶"
    case .fragmentCount: "标签页数量"
    case .modified: "修改时间"
    }
  }
}

private extension SmartGroupRule.Op {
  var title: String {
    switch self {
    case .contains: "包含"
    case .notContains: "不包含"
    case .equals: "等于"
    case .notEquals: "不等于"
    case .beginsWith: "开头是"
    case .endsWith: "结尾是"
    case .isEmpty: "为空"
    case .notEmpty: "不为空"
    case .words: "包含全部词"
    case .yes: "是"
    case .no: "否"
    case .greater: "大于"
    case .less: "小于"
    case .withinDays: "在最近天数内"
    case .olderThanDays: "早于天数"
    }
  }
  var needsValue: Bool { ![.isEmpty, .notEmpty, .yes, .no].contains(self) }
}

private struct RuleRows: NSViewRepresentable {
  let initial: SmartGroupRule
  @Binding var rule: SmartGroupRule?

  func makeCoordinator() -> Coordinator { Coordinator(result: $rule) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 610, height: 215))
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.backgroundColor = .controlBackgroundColor
    let editor = NSRuleEditor(frame: NSRect(x: 0, y: 0, width: 610, height: 0))
    editor.nestingMode = .compound
    editor.canRemoveAllRows = false
    editor.rowHeight = 32
    editor.autoresizingMask = [.width]
    scroll.documentView = editor
    context.coordinator.configure(editor, initial: initial)
    return scroll
  }

  func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.result = $rule }

  @MainActor final class Coordinator: NSObject, NSRuleEditorDelegate, NSTextFieldDelegate {
    typealias Field = SmartGroupRule.Field
    typealias Op = SmartGroupRule.Op
    typealias Mode = SmartGroupRule.Mode
    var result: Binding<SmartGroupRule?>
    private weak var editor: NSRuleEditor?
    private var ready = false
    private var displayedRowCount = 0

    init(result: Binding<SmartGroupRule?>) { self.result = result }

    // Encode the full criterion path; AppKit requires distinct identities for different branches.
    private func choices(after criterion: String?, compound: Bool) -> [String] {
      if compound {
        if criterion == nil { return ["intro"] }
        if criterion == "intro" { return ["intro/any", "intro/all", "intro/none"] }
        if let criterion, criterion.split(separator: "/").count == 2 { return [criterion + "/suffix"] }
        return []
      }
      guard let criterion else { return Field.allCases.map(\.rawValue) }
      let pieces = criterion.components(separatedBy: "/")
      if pieces.count == 1, let field = Field(rawValue: criterion) {
        return field.operators.map { criterion + "/" + $0.rawValue }
      }
      if pieces.count == 2, let op = Op(rawValue: pieces[1]), op.needsValue { return [criterion + "/value"] }
      return []
    }

    func ruleEditor(_ editor: NSRuleEditor, numberOfChildrenForCriterion criterion: Any?, with rowType: NSRuleEditor.RowType) -> Int {
      choices(after: criterion as? String, compound: rowType == .compound).count
    }
    func ruleEditor(_ editor: NSRuleEditor, child index: Int, forCriterion criterion: Any?, with rowType: NSRuleEditor.RowType) -> Any {
      choices(after: criterion as? String, compound: rowType == .compound)[index]
    }

    func ruleEditor(_ editor: NSRuleEditor, displayValueForCriterion criterion: Any, inRow row: Int) -> Any {
      display(criterion as? String ?? "")
    }

    private func display(_ criterion: String, text: String = "") -> Any {
      let pieces = criterion.components(separatedBy: "/")
      if pieces.first == "intro" {
        if pieces.count == 1 { return "满足以下" }
        if pieces.count == 3 { return "条件" }
        switch pieces[1] { case "all": return "全部"; case "none": return "无"; default: return "任一" }
      }
      if pieces.count == 1 { return Field(rawValue: criterion)?.title ?? criterion }
      if pieces.count == 2 { return Op(rawValue: pieces[1])?.title ?? criterion }
      let field = NSTextField(string: text)
      field.frame = NSRect(x: 0, y: 0, width: 162, height: 21)
      field.controlSize = .small
      field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      field.setAccessibilityLabel("条件值")
      field.delegate = self
      return field
    }

    func configure(_ editor: NSRuleEditor, initial: SmartGroupRule) {
      ready = false
      self.editor = editor
      editor.delegate = self
      editor.target = self
      editor.action = #selector(changed)
      if editor.numberOfRows > 0 {
        editor.removeRows(at: IndexSet(integersIn: 0..<editor.numberOfRows), includeSubrows: true)
      }
      if case .condition = initial { insert(.group(.all, [initial]), parent: -1, in: editor) }
      else { insert(initial, parent: -1, in: editor) }
      displayedRowCount = editor.numberOfRows
      ready = true
    }

    private func insert(_ node: SmartGroupRule, parent: Int, in editor: NSRuleEditor) {
      let index = editor.numberOfRows
      switch node {
      case let .group(mode, children):
        editor.insertRow(at: index, with: .compound, asSubrowOfRow: parent, animate: false)
        let modeKey = "intro/" + mode.rawValue
        let keys = ["intro", modeKey, modeKey + "/suffix"]
        editor.setCriteria(keys, andDisplayValues: keys.map { display($0) }, forRowAt: index)
        for child in children { insert(child, parent: index, in: editor) }
      case let .condition(field, op, value):
        editor.insertRow(at: index, with: .simple, asSubrowOfRow: parent, animate: false)
        let opKey = field.rawValue + "/" + op.rawValue
        let keys = op.needsValue ? [field.rawValue, opKey, opKey + "/value"] : [field.rawValue, opKey]
        editor.setCriteria(keys, andDisplayValues: keys.map { display($0, text: value) }, forRowAt: index)
      }
    }

    private func read(_ row: Int, in editor: NSRuleEditor) -> SmartGroupRule? {
      guard let keys = editor.criteria(forRow: row) as? [String], keys.count >= 2,
            let choice = keys[1].components(separatedBy: "/").last else { return nil }
      if editor.rowType(forRow: row) == .compound {
        guard let mode = Mode(rawValue: choice) else { return nil }
        let children = editor.subrowIndexes(forRow: row)
        let nodes = children.compactMap { read($0, in: editor) }
        return nodes.count == children.count ? .group(mode, nodes) : nil
      }
      guard let field = Field(rawValue: keys[0]), let op = Op(rawValue: choice) else { return nil }
      let value = (editor.displayValues(forRow: row).last as? NSTextField)?.stringValue ?? ""
      return .condition(field, op, value)
    }

    @objc private func changed() {
      guard ready, let editor else { return }
      let roots = editor.subrowIndexes(forRow: -1)
      let nodes = roots.compactMap { read($0, in: editor) }
      result.wrappedValue = nodes.count != roots.count || nodes.isEmpty ? nil :
        (nodes.count == 1 ? nodes[0] : .group(.all, nodes))
    }
    func controlTextDidChange(_ obj: Notification) { changed() }
    func ruleEditorRowsDidChange(_ notification: Notification) {
      changed()
      guard ready, let editor, displayedRowCount != editor.numberOfRows else { return }
      // AppKit may report more than one insertion for Option-click. Lay out the completed
      // tree in one pass so that a new compound row and its first child cannot overlap.
      DispatchQueue.main.async { [weak self, weak editor] in
        guard let self, let editor, self.displayedRowCount != editor.numberOfRows,
              let tree = self.result.wrappedValue else { return }
        let selection = editor.selectedRowIndexes
        let clip = editor.enclosingScrollView?.contentView
        let scrollPosition = clip?.bounds.origin
        self.configure(editor, initial: tree)
        editor.selectRowIndexes(selection, byExtendingSelection: false)
        if let clip, let scrollPosition {
          clip.scroll(to: scrollPosition)
          editor.enclosingScrollView?.reflectScrolledClipView(clip)
        }
      }
    }
  }
}

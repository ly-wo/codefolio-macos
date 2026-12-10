import AppKit
import Carbon
import CodefolioData
import SwiftUI

enum MenuBarCaptureColors {
  static func backgroundRGB(_ scheme: ColorScheme) -> UInt32 { scheme == .dark ? 0x15181d : 0xf9f9f9 }
  static func surface(_ scheme: ColorScheme) -> Color { Color(themeRGB: backgroundRGB(scheme)) }
}

struct MenuBarCapture<Options: View>: View {
  @Binding var draft: Entry
  @Binding var language: String
  let folders: [Entry]
  let entries: [Entry]
  let languages: [String]
  let error: String?
  let add: () -> Void
  @ViewBuilder let options: () -> Options

  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @AppStorage("assistantCaptureWrap") private var wrap = true
  @AppStorage("tagColors") private var tagColors = Data()
  @AppStorage("editorFontFamily") private var fontFamily = ""
  @AppStorage("editorFontSize") private var fontSize = 12
  @AppStorage("editorTabWidth") private var tabWidth = 4
  @AppStorage("editorSpaces") private var indentSpaces = false
  @State private var editingTags = false

  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }
  private var surface: Color { palette.color(.snippetBackground, fallback: MenuBarCaptureColors.surface(scheme)) }
  private var canAdd: Bool {
    !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
      !draft.fragments[0].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    VStack(spacing: 0) {
      metadata
      Divider()
      CaptureTitleField(title: $draft.title)
        .padding(.horizontal, 17).frame(height: 39)
      Divider().padding(.leading, 14)
      editor
      if let error {
        Text(error).font(.caption).foregroundStyle(.red)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12)
      }
      footer
    }
    .background(surface)
  }

  private var metadata: some View {
    HStack(spacing: 8) {
      Menu {
        Picker("文件夹", selection: $draft.folder) {
          Text("未分类").tag(String?.none)
          ForEach(folders) { Text($0.title).tag(Optional($0.id)) }
        }.pickerStyle(.inline).labelsHidden()
      } label: {
        HStack {
          Text("文件夹: " + (folders.first { $0.id == draft.folder }?.title ?? "未分类"))
            .font(.system(size: 13, weight: .medium)).lineLimit(1)
          Spacer()
          Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
        }.contentShape(Rectangle())
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
      .accessibilityLabel("选择文件夹")
      Button { editingTags.toggle() } label: {
        Image(systemName: draft.tags.isEmpty ? "tag" : "tag.fill")
          .frame(width: 29, height: 28).contentShape(Rectangle())
      }.buttonStyle(.plain)
        .help(draft.tags.isEmpty ? "编辑标签" : draft.tags.joined(separator: "、"))
        .accessibilityLabel("编辑标签").accessibilityValue(draft.tags.joined(separator: "、"))
        .popover(isPresented: $editingTags) {
          TagEditor(names: draft.tags, catalog: TagCatalog(entries: entries, colors:
            (try? JSONDecoder().decode([String: TagTint].self, from: tagColors)) ?? [:])) { change in
            draft.tags = change.apply(to: draft.tags)
            return true
          }
        }
    }
    .foregroundStyle(.secondary)
    .padding(.leading, 14).padding(.trailing, 8).frame(height: 39)
  }

  private var editor: some View {
    var colors = theme ?? EditorTheme.presets[scheme == .dark ? 1 : 0]
    colors.background = MenuBarCaptureColors.backgroundRGB(scheme)
    return FragmentSourceEditor(content: draft.fragments[0].content, pending: nil, language: language,
      palette: palette, mode: .source, setMode: nil, preferences: EditorPreferences(
        lineNumbers: false, highlightLine: false, lineEndings: false, styledHeadings: false, fontSize: fontSize,
        lineHeight: 1.15, tabWidth: tabWidth, indentSpaces: indentSpaces, autoIndent: false, invisible: false,
        detectLinks: false, fontFamily: fontFamily, wrap: wrap, wrapIndent: 0, completePairs: false,
        trimTrailing: false, formatPaste: false, overscroll: .none, markdownLists: false,
        markdownSpellcheck: false, theme: colors
      ), change: { draft.fragments[0].content = $0 }, save: { _, _ in true }, accessibilityTitle: "片段内容",
      liveBinding: true)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var footer: some View {
    HStack(spacing: 9) {
      options()
      Spacer(minLength: 4)
      Toggle("换行", isOn: $wrap).toggleStyle(.checkbox).controlSize(.regular).tint(.accentColor)
      Menu {
        Picker("语言", selection: $language) {
          ForEach(languages, id: \.self) { Text($0).tag($0) }
        }.pickerStyle(.inline).labelsHidden()
      } label: {
        HStack(spacing: 3) {
          Text(language).lineLimit(1)
          Image(systemName: "chevron.up.chevron.down").font(.system(size: 8))
        }
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("语言").accessibilityValue(language)
      Button(action: add) {
        Text("添加")
          .foregroundStyle(canAdd ? Color.primary : Color.secondary.opacity(0.65))
          .frame(width: 58, height: 18)
          .background(canAdd ? Color.primary.opacity(0.10) : .clear, in: .rect(cornerRadius: 5))
          .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.14)) }
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command).disabled(!canAdd)
    }
    .font(.system(size: 12, weight: .medium)).controlSize(.small)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 10).frame(height: 27)
    .background(palette.color(.assistantBar, fallback: Color(themeRGB: scheme == .dark ? 0x0e1116 : 0xf0f0f1)))
  }
}

private struct CaptureTitleField: NSViewRepresentable {
  @Binding var title: String

  final class Field: NSTextField {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.window else { return }
        window.makeFirstResponder(self)
        let editor = self.currentEditor() as? NSTextView
        editor?.insertionPointColor = .controlAccentColor
        editor?.setSelectedRange(NSRange(location: self.stringValue.utf16.count, length: 0))
      }
    }
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var title: Binding<String>
    init(_ title: Binding<String>) { self.title = title }
    func controlTextDidChange(_ note: Notification) {
      if let field = note.object as? NSTextField { title.wrappedValue = field.stringValue }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator($title) }

  func makeNSView(context: Context) -> NSTextField {
    let field = Field()
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.font = .systemFont(ofSize: 13, weight: .semibold)
    field.placeholderAttributedString = NSAttributedString(string: "未命名 Snippet",
      attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor])
    field.setAccessibilityLabel("片段标题")
    field.delegate = context.coordinator
    field.stringValue = title
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.title = $title
    if field.stringValue != title { field.stringValue = title }
  }
}

// A status-item popover has no SwiftUI scene command router while NSTextView owns the keyboard.
struct MenuBarKeyCommands: NSViewRepresentable {
  let browse: () -> Void
  let create: () -> Void
  let add: (() -> Void)?

  final class Coordinator {
    var commands: MenuBarKeyCommands
    var monitor: Any?
    init(_ commands: MenuBarKeyCommands) { self.commands = commands }
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    let coordinator = context.coordinator
    coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view, weak coordinator] event in
      guard let window = view?.window, window.isVisible,
            event.window === window || (event.window == nil && window.isKeyWindow),
            let commands = coordinator?.commands else { return event }
      let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
      switch (Int(event.keyCode), modifiers) {
      case (kVK_ANSI_1, [.command, .shift]): commands.browse()
      case (kVK_ANSI_2, [.command, .shift]): commands.create()
      case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command):
        guard let add = commands.add, (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
        if !event.isARepeat { add() }
      default: return event
      }
      return nil
    }
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { context.coordinator.commands = self }
  static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
    if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
  }
}

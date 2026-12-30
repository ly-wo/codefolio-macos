import AppKit
import CodefolioData
import SwiftUI

struct SnippetReader: View {
  @ObservedObject var model: LibraryModel
  @StateObject private var assistant = AssistantEditor()
  let entry: Entry
  let folderName: String?
  let conflictOriginal: Entry?
  let tagCatalog: TagCatalog
  let locked: Bool
  var detached = false
  @Binding var selectedFragment: String?
  var openFragmentWindow: ((String) -> Void)? = nil
  let changeLanguage: (String, String) -> Void
  let showLanguages: () -> Void
  let editTags: (TagEdit) -> Bool
  let showTag: (String) -> Void
  let rename: (String) -> Void
  let update: (Entry) -> Bool
  let updateNote: (String, String, String) -> Bool
  let pendingContent: [String: PendingFragmentContent]
  let updateContent: (String, String, String) -> Bool
  let addAttachments: (String, [Attachment]) throws -> Void
  let editAttachment: (String, AttachmentTarget, AttachmentEdit) throws -> Void
  let togglePin: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @Environment(\.workspaceThemeOverrides) private var rawThemeOverrides
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage("markdownDefaultPreview") private var markdownDefaultPreview = ReaderMode.source.rawValue
  @AppStorage("markdownRememberMode") private var rememberMode = false
  @AppStorage("markdownModeBySnippet") private var rememberedModes = Data()
  @AppStorage("alwaysShowSnippetNote") private var showEmptyNote = true
  @State private var editingNoteID: String?
  @State private var editingTags = false
  @State private var editingTitle = false
  @State private var renamingFragment: String?
  @State private var attachmentTarget: String?
  @State private var copied = false
  @State private var confirmTrash = false
  @State private var canUndoTrash = false
  @State private var comparing = false
  @State private var modes: [String: ReaderMode] = [:]
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }
  private var fragment: Fragment? {
    entry.fragments.first(where: { $0.id == selectedFragment }) ?? entry.fragments.first
  }

  var body: some View {
    GeometryReader { geometry in
      VStack(spacing: 0) {
        heading(compact: geometry.size.width < (detached ? 430 : 330))
          // Tab and editor backgrounds can extend into the unified title bar.
          .background(detached ? palette.canvas : .clear, ignoresSafeAreaEdges: [])
          .zIndex(detached ? 1 : 0)
        if !detached {
          palette.color(.subsectionDivider, fallback: palette.line).frame(height: 1)
        }
        FragmentTabs(fragments: entry.fragments, selection: $selectedFragment, renaming: $renamingFragment,
                     change: entry.deleted || locked ? nil : updateFragments, openWindow: openFragmentWindow)
        if let fragment {
          let canEdit = !entry.deleted && !locked
          let noteVisible = !fragment.note.isEmpty || (canEdit && ((showEmptyNote && !detached) || editingNoteID == fragment.id))
          if noteVisible {
            FragmentNoteRow(note: fragment.note, save: canEdit ? { original, text in
              updateNote(fragment.id, original, text)
            } : nil, startEditing: editingNoteID == fragment.id, finished: { editingNoteID = nil })
            .id(fragment.id)
          }
          FragmentAttachments(fragment: fragment, edit: canEdit ? { target, change in
            try editAttachment(fragment.id, target, change)
          } : nil)
          .id(fragment.id)
          if noteVisible || !fragment.attachments.isEmpty {
            Divider()
          }
          if let warning = assistant.warning {
            HStack {
              Text(warning).font(.caption)
              Spacer()
              Button("关闭") { assistant.warning = nil }
            }.controlSize(.small).padding(8).background(palette.panel)
          } else if let undo = assistant.undo, undo.entry.id == entry.id, undo.applied.id == fragment.id {
            HStack {
              Label(undo.replaced ? "已替换正文" : "已新增「" + fragment.label + "」", systemImage: "checkmark").lineLimit(1)
              Spacer()
              Button("撤销") {
                if let original = assistant.revert(model: model, currentID: fragment.id, locked: !canEdit) {
                  selectedFragment = original
                }
              }.disabled(!canEdit)
              Button { assistant.undo = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
            }.controlSize(.small).padding(8).background(palette.selection)
          }
          ZStack {
            FragmentContentPane(fragment: fragment, mode: mode(for: fragment),
                                pending: canEdit ? pendingContent[fragment.id] : nil,
                                save: canEdit ? { original, text in updateContent(fragment.id, original, text) } : nil,
                                assistant: assistant, startAssistant: canEdit ? startAssistant : nil)
              .id(fragment.id)
              .opacity(assistant.target == nil ? 1 : 0)
              .allowsHitTesting(assistant.target == nil)
              .accessibilityHidden(assistant.target != nil)
            if let target = assistant.target {
              AssistantPanel(model: model, editor: assistant, target: target,
                             selectedFragment: $selectedFragment, palette: palette).id(target.id)
            }
          }
          Divider()
          HStack {
            FragmentLanguageButton(fragment: fragment, select: { language in
              guard language != fragment.language else { return }
              modes[fragment.id] = nil
              changeLanguage(fragment.id, language)
            }, showLanguages: showLanguages)
              .disabled(!canEdit)
              .id(fragment.id)
            Spacer()
            Text("\(fragment.content.components(separatedBy: "\n").count) 行 · \(fragment.content.count) 字符")
          }
          .font(.caption2.monospacedDigit()).foregroundStyle(palette.muted)
          .padding(.leading, 3).padding(.trailing, 8).frame(height: 29)
        } else {
          ContentUnavailableView("暂无内容", systemImage: "doc.text")
        }
      }
    }
    .background(palette.canvas.opacity(!reduceTransparency && palette.interface.option(.wallpaper, fallback: false) ? 0.88 : 1))
    .tint(palette.accent)
    .onChange(of: fragment?.id) { copied = false; assistant.target = nil; assistant.warning = nil }
    .onChange(of: model.librarySession) { assistant.target = nil; assistant.undo = nil }
    .onChange(of: locked) { assistant.target = nil }
    .confirmationDialog("移至回收站？", isPresented: $confirmTrash) {
      Button("移至回收站", role: .destructive) {
        var draft = entry; draft.deleted = true
        canUndoTrash = update(draft)
      }
    }
    .sheet(isPresented: $comparing) { comparison }
    .modifier(AttachmentImporter(fragmentID: $attachmentTarget) { target, attachments in
      try addAttachments(target, attachments)
      selectedFragment = target
    })
  }

  private func mode(for fragment: Fragment) -> Binding<ReaderMode> {
    Binding(get: {
      if let mode = modes[fragment.id] { return mode }
      guard fragment.language == "Markdown" else { return .source }
      if rememberMode, let raw = savedModes[entry.id], let last = ReaderMode(rawValue: raw) { return last }
      return ReaderMode(rawValue: markdownDefaultPreview) ?? .source
    }, set: { mode in
      modes[fragment.id] = mode
      if rememberMode, fragment.language == "Markdown" {
        var saved = savedModes
        saved[entry.id] = mode.rawValue
        if let data = try? JSONEncoder().encode(saved) { rememberedModes = data }
      }
    })
  }

  private var savedModes: [String: String] {
    (try? JSONDecoder().decode([String: String].self, from: rememberedModes)) ?? [:]
  }

  private func heading(compact: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        InlineSnippetTitle(value: entry.title, palette: palette, editing: $editingTitle,
                           rename: entry.deleted || locked ? nil : rename)
          .layoutPriority(1)
        if !editingTitle || entry.deleted {
          LibraryWindowDragArea().accessibilityHidden(true)
        }
        if !compact { actions }
      }
      .padding(.leading, detached ? 94 : 14)
      .padding(.trailing, 14)
      .frame(height: libraryHeaderHeight)
      .background(palette.color(detached ? .detachedToolbar : .toolbar, fallback: .clear))
      palette.color(.toolbarDivider, fallback: palette.line).frame(height: 1)
      if compact {
        actions
          .padding(.horizontal, 14)
          .padding(.top, 7)
          .padding(.bottom, detached ? 7 : 0)
      }
      if !detached {
        HStack(spacing: 8) {
          Label(folderName ?? "资料库", systemImage: "folder").lineLimit(1)
          if locked { Image(systemName: "lock.fill").help("已锁定编辑").accessibilityLabel("已锁定编辑") }
          if let fragment {
            let selectedRGB = rawThemeOverrides.colors[ThemeRole.selected.rawValue]
            Text(fragment.language)
              .font(.caption.weight(.medium))
              .foregroundStyle(selectedRGB.map { Color.contrastingText(on: $0) } ?? palette.muted)
              .padding(.horizontal, 5).padding(.vertical, 2)
              .background(palette.selection, in: RoundedRectangle(cornerRadius: 4))
              .lineLimit(1)
          }
          Text("\(entry.fragments.count) 个子片段")
          if let date = entry.localDate { Text(date, format: .dateTime.month().day()) }
        }
        .font(.caption)
        .foregroundStyle(palette.muted)
        .lineLimit(1)
        .padding(.horizontal, 14).padding(.vertical, 7)
        if !entry.deleted || !entry.tags.isEmpty { tagsRow }
      }
      if entry.conflictOf != nil {
        HStack(spacing: 8) {
          if conflictOriginal != nil { Button("比较冲突") { comparing = true } }
          Button("保留副本") { keepCopy() }.disabled(entry.deleted)
        }
        .controlSize(.small)
        .padding(.horizontal, 14).padding(.bottom, 7)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var tagsRow: some View {
    HStack(spacing: 9) {
      if !entry.deleted {
        Button { editingTags = true } label: {
          Label(entry.tags.isEmpty ? "添加标签" : "标签", systemImage: "tag")
            .font(.caption.weight(.medium))
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 7)
            .frame(height: 23)
            .background(palette.panel, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("编辑标签")
        .accessibilityLabel("编辑标签")
        .popover(isPresented: $editingTags, arrowEdge: .bottom) {
          TagEditor(names: entry.tags, catalog: tagCatalog, edit: editTags)
        }
      }
      ScrollView(.horizontal) {
        HStack(spacing: 5) {
          ForEach(SnippetTags.unique(entry.tags), id: \.self) { name in
            let tag = tagCatalog.tag(name)
            Button { showTag(tag.id) } label: { TagChip(tag: tag) }
              .buttonStyle(.plain)
              .disabled(entry.deleted)
              .help("查看标签 \(tag.name) 的片段")
          }
        }
      }
      .scrollIndicators(.hidden)
    }
    .padding(.horizontal, 14)
    .padding(.bottom, 7)
  }

  private func updateFragments(_ fragments: [Fragment]) -> Bool {
    var draft = entry
    draft.fragments = fragments
    return update(draft)
  }

  private func startAssistant(_ action: AssistantPrompt.Action) {
    guard let fragment else { return }
    assistant.start(model: model, entryID: entry.id, fragmentID: fragment.id, action: action, locked: locked)
  }

  private var actions: some View {
    HStack(spacing: 5) {
      if let fragment {
        readerButton("复制当前子片段", symbol: copied ? "checkmark" : "doc.on.doc",
                     helpText: copied ? "已复制" : nil) {
          NSPasteboard.general.clearContents()
          copied = NSPasteboard.general.setString(fragment.content, forType: .string)
        }
        .accessibilityValue(copied ? "已复制" : "")
        FragmentPreviewButton(mode: mode(for: fragment), palette: palette)
        if !entry.deleted && !locked {
          readerButton("片段助手", symbol: "sparkles") {
            if assistant.target != nil { assistant.target = nil } else { startAssistant(.rewrite) }
          }
        }
      }
      if detached && !entry.deleted {
        if locked { Image(systemName: "lock.fill").help("已锁定编辑") }
        readerButton("编辑标签", symbol: "tag") { editingTags = true }
          .popover(isPresented: $editingTags, arrowEdge: .bottom) {
            TagEditor(names: entry.tags, catalog: tagCatalog, edit: editTags)
          }
      }
      SnippetShareButton(entry: entry, tint: palette.accent)
        .frame(width: 20, height: 19)
      if entry.deleted {
        Button(canUndoTrash ? "撤销删除" : "恢复") {
          var draft = entry; draft.deleted = false
          if update(draft) { canUndoTrash = false }
        }
      } else {
        let pinTitle = entry.isPinned ? "取消置顶" : "置顶片段"
        readerButton(pinTitle, symbol: entry.isPinned ? "pin.fill" : "pin", action: togglePin)
          .accessibilityValue(entry.isPinned ? "已置顶" : "未置顶")
        readerButton(entry.starred ? "取消收藏" : "收藏", symbol: entry.starred ? "star.fill" : "star") {
          var draft = entry; draft.starred.toggle(); _ = update(draft)
        }
        Menu {
          SingleFragmentMenu(fragments: entry.fragments, selection: $selectedFragment,
                             renaming: $renamingFragment, change: locked ? nil : updateFragments)
          if detached || !showEmptyNote, fragment?.note.isEmpty == true, !locked {
            Button("添加备注…") { editingNoteID = fragment?.id }
          }
          Button("添加附件…") { attachmentTarget = fragment?.id }
            .disabled(fragment == nil || locked)
          Divider()
          Button(pinTitle, action: togglePin)
          Divider()
          Button("移至回收站", role: .destructive) { confirmTrash = true }
        } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).fixedSize().help("片段操作").accessibilityLabel("片段操作")
      }
    }.fixedSize()
  }

  private func readerButton(_ title: String, symbol: String, helpText: String? = nil,
                            action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol).frame(width: 20, height: 19) }
      .buttonStyle(.borderless).help(helpText ?? title).accessibilityLabel(title)
  }

  private var comparison: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("比较同步冲突").font(.title2.weight(.semibold))
      if let conflictOriginal {
        HSplitView {
          comparisonPane("服务端版本", fragment: conflictOriginal.fragments.first(where: { $0.id == fragment?.id }) ?? conflictOriginal.fragments.first)
          comparisonPane("本机副本", fragment: fragment)
        }.frame(height: 300)
      }
      HStack {
        Spacer()
        Button("关闭") { comparing = false }.keyboardShortcut(.cancelAction)
        Button("保留为独立片段") { keepCopy() }.buttonStyle(.borderedProminent)
          .disabled(entry.deleted)
      }
    }.padding(18).frame(width: 740)
  }

  private func comparisonPane(_ title: String, fragment: Fragment?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.headline)
      ScrollView {
        if let fragment { ReadableCode(fragment: fragment, showSource: true) }
        else { Text("暂无内容").foregroundStyle(palette.muted).padding() }
      }.background(palette.canvas)
    }.frame(minWidth: 225).padding(8)
  }

  private func keepCopy() {
    var draft = entry; draft.conflictOf = nil
    if update(draft) { comparing = false }
  }
}

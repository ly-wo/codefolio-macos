import AppKit
import CodefolioData
import SwiftUI

struct FragmentLanguageButton: View {
  let fragment: Fragment
  let select: (String) -> Void
  let showLanguages: () -> Void
  @Environment(\.isEnabled) private var enabled
  @State private var presented = false
  @State private var hovered = false

  var body: some View {
    Button { presented.toggle() } label: {
      Text(LanguageCatalog.label(fragment.language))
        .lineLimit(1)
        .padding(.horizontal, 5).frame(minWidth: 32, minHeight: 24)
        .background(.primary.opacity((hovered || presented) && enabled ? 0.08 : 0),
                    in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .accessibilityLabel("切换语言")
    .accessibilityValue(LanguageCatalog.label(fragment.language))
    .help("切换当前子片段的语言")
    .background {
      LanguagePopover(presented: $presented, fragment: fragment, select: select, showLanguages: showLanguages)
    }
    .onChange(of: enabled) { if !enabled { presented = false } }
  }
}

// NSPopover keeps the bottom edge anchored to the status bar when searching shrinks the list.
private struct LanguagePopover: NSViewRepresentable {
  @Binding var presented: Bool
  let fragment: Fragment
  let select: (String) -> Void
  let showLanguages: () -> Void

  final class Coordinator: NSObject, NSPopoverDelegate {
    let popup = NSPopover()
    var onClose: (() -> Void)?
    func popoverDidClose(_ notification: Notification) {
      popup.contentViewController = nil
      onClose?()
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSView { NSView() }

  func updateNSView(_ anchor: NSView, context: Context) {
    let popup = context.coordinator.popup
    guard presented else {
      if popup.isShown { popup.close() }
      return
    }
    guard !popup.isShown, anchor.window != nil else { return }
    context.coordinator.onClose = { presented = false }
    popup.delegate = context.coordinator
    popup.behavior = .transient
    let menu = LanguageMenu(fragment: fragment, select: select, showLanguages: showLanguages,
                            dismiss: { [weak popup] in popup?.close() })
    let host = NSHostingController(rootView: menu)
    host.sizingOptions = [.preferredContentSize]
    popup.contentViewController = host
    popup.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    host.view.window?.makeKey()
  }

  static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
    coordinator.onClose = nil
    coordinator.popup.close()
  }
}

private struct LanguageMenu: View {
  let fragment: Fragment
  let select: (String) -> Void
  let showLanguages: () -> Void
  let dismiss: () -> Void
  @AppStorage("disabledLanguages") private var disabled = Data()
  @State private var search = ""
  @State private var active: String?
  @State private var hoveredRow: String?
  @State private var feedback: String?

  private var choices: [String] {
    LanguageCatalog.menu(disabled, current: fragment.language, query: search)
  }

  var body: some View {
    let names = choices
    let height = min(456, max(96, (NSScreen.main?.visibleFrame.height ?? 760) - 200))
    VStack(spacing: 0) {
      LanguageSearchField(query: $search, move: { delta in
        guard !names.isEmpty else { return }
        hoveredRow = nil
        let index = active.flatMap { names.firstIndex(of: $0) } ?? (delta > 0 ? -1 : names.count)
        active = names[min(names.count - 1, max(0, index + delta))]
      }, submit: {
        if let active, names.contains(active) { choose(active) }
        else if !search.isEmpty, LanguageCatalog.plain.localizedStandardContains(search) { choose(LanguageCatalog.plain) }
      }, cancel: { dismiss() })
        .padding(.leading, 23).padding(.trailing, 5).frame(height: 26)
        .overlay(alignment: .leading) {
          Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.leading, 8).allowsHitTesting(false).accessibilityHidden(true)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.76), in: Capsule())
        .overlay { Capsule().strokeBorder(.separator).allowsHitTesting(false) }
        .padding(.horizontal, 4).padding(.bottom, 5)
      ScrollViewReader { reader in
        ScrollView {
          VStack(spacing: 0) {
            ForEach(names, id: \.self) { name in
              row(LanguageCatalog.label(name), name: name) { choose(name) }
                .id(name)
            }
            if names.isEmpty && !LanguageCatalog.plain.localizedStandardContains(search) {
              Text("无匹配语言").foregroundStyle(.secondary).frame(height: 32)
            }
          }
        }
        .frame(height: min(height, CGFloat(max(names.count, 1)) * 24 + (names.isEmpty ? 8 : 0)))
        .onAppear { if names.contains(fragment.language) { reader.scrollTo(fragment.language) } }
        .onChange(of: active) { if let active { reader.scrollTo(active) } }
      }
      Divider().padding(.leading, 24).padding(.trailing, 8).padding(.vertical, 5)
      row("Plain Text", name: LanguageCatalog.plain) { choose(LanguageCatalog.plain) }
      row("检测语言") {
        guard let language = LanguageDetection.detect(fragment.content) else {
          feedback = "未识别出语言，已保留当前语言。"
          return
        }
        guard availableLanguages(disabled).contains(language) else {
          feedback = "检测到 \(language)，该语言未启用。"
          return
        }
        choose(language)
      }
      if let feedback {
        Text(feedback).font(.caption).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 24)
      }
      row("更多…") {
        dismiss()
        DispatchQueue.main.async { showLanguages() }
      }
    }
    .onChange(of: search) {
      feedback = nil
      hoveredRow = nil
      active = search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : choices.first
    }
    .frame(width: 188)
    .padding(.horizontal, 6).padding(.top, 9).padding(.bottom, 5)
    .background(Color(nsColor: .textBackgroundColor).opacity(0.82))
    .font(.system(size: 13)).foregroundStyle(.primary)
    .onExitCommand { dismiss() }
  }

  private func row(_ label: String, name: String? = nil, action: @escaping () -> Void) -> some View {
    let checked = name == fragment.language
    let selected = (hoveredRow ?? active) == label
    return Button(action: action) {
      HStack(spacing: 0) {
        Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
          .frame(width: 24).opacity(checked ? 1 : 0).accessibilityHidden(true)
        Text(label).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 4)
      }
      .frame(height: 24)
      .foregroundStyle(selected ? Color(nsColor: .selectedMenuItemTextColor) : Color(nsColor: .labelColor))
      .background(selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 5))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(checked ? .isSelected : [])
    .onHover { inside in
      if inside { hoveredRow = label }
      else if hoveredRow == label { hoveredRow = nil }
    }
  }

  private func choose(_ name: String) {
    dismiss()
    select(name)
  }
}

// Let the field editor handle text input and IME composition; intercept only menu commands.
private struct LanguageSearchField: NSViewRepresentable {
  @Binding var query: String
  let move: (Int) -> Void
  let submit: () -> Void
  let cancel: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSSearchField {
    let field = MenuSearchField()
    field.placeholderString = "所有语言…"
    field.isBezeled = false
    field.drawsBackground = false
    (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
    field.setAccessibilityLabel("所有语言")
    field.focusRingType = .none
    field.delegate = context.coordinator
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
  }

  func updateNSView(_ field: NSSearchField, context: Context) {
    context.coordinator.source = self
    if field.stringValue != query && field.currentEditor() == nil { field.stringValue = query }
  }

  // SwiftUI constructs popover content before it has a window. Focus once after attachment.
  private final class MenuSearchField: NSSearchField {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, let window, self.window === window else { return }
        window.makeFirstResponder(self)
      }
    }
  }

  final class Coordinator: NSObject, NSSearchFieldDelegate {
    var source: LanguageSearchField
    init(_ source: LanguageSearchField) { self.source = source }

    func controlTextDidChange(_ notice: Notification) {
      if let field = notice.object as? NSSearchField { source.query = field.stringValue }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch command {
      case #selector(NSResponder.moveUp(_:)): source.move(-1)
      case #selector(NSResponder.moveDown(_:)): source.move(1)
      case #selector(NSResponder.insertNewline(_:)): source.submit()
      case #selector(NSResponder.cancelOperation(_:)): source.cancel()
      default: return false
      }
      return true
    }
  }
}

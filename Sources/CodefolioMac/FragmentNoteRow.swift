import AppKit
import SwiftUI

struct FragmentNoteRow: View {
  let note: String
  var save: ((String, String) -> Bool)?
  var startEditing = false
  var finished: () -> Void = {}
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @State private var draft: String?
  @State private var original = ""

  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }

  var body: some View {
    Group {
      if let draft, save != nil {
        NoteTextView(text: draft, change: { self.draft = $0 }, submit: finish, cancel: { self.draft = nil; finished() })
      } else if save != nil {
        Button {
          original = note
          draft = note
        } label: {
          Text(note.isEmpty ? "添加备注…" : note)
            .foregroundStyle(note.isEmpty ? palette.muted : palette.ink)
            .lineLimit(3)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(note.isEmpty ? "添加备注" : "修改备注")
        .accessibilityValue(note)
      } else {
        ViewThatFits(in: .vertical) {
          readOnlyText.fixedSize(horizontal: false, vertical: true)
          ScrollView { readOnlyText }
        }
        .frame(maxHeight: 108, alignment: .top)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
      }
    }
    .font(.callout)
    .background(palette.panel)
    .onChange(of: startEditing, initial: true) {
      if startEditing && save != nil { original = note; draft = note }
    }
    .onChange(of: save != nil) { _, canEdit in
      if !canEdit { draft = nil }
    }
    .onDisappear {
      if let draft { finish(draft) }
    }
  }

  private var readOnlyText: some View {
    Text(note)
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
      .accessibilityLabel("备注")
      .accessibilityValue(note)
  }

  private func finish(_ text: String) {
    guard draft != nil, let save else { return }
    if text == original || save(original, text) { draft = nil; finished() }
  }
}

private struct NoteTextView: NSViewRepresentable {
  let text: String
  let change: (String) -> Void
  let submit: (String) -> Void
  let cancel: () -> Void
  private static let font = NSFont.systemFont(ofSize: 12)
  private static let inset = NSSize(width: 14, height: 7)

  func makeCoordinator() -> Coordinator { Coordinator(actions: self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay

    let field = NSTextView(frame: scroll.contentView.bounds)
    field.string = text
    field.font = Self.font
    field.isRichText = false
    field.drawsBackground = false
    field.isVerticallyResizable = true
    field.isHorizontallyResizable = false
    field.autoresizingMask = [.width]
    field.textContainerInset = Self.inset
    field.textContainer?.lineFragmentPadding = 0
    field.textContainer?.widthTracksTextView = true
    field.setAccessibilityLabel("备注")
    field.delegate = context.coordinator
    scroll.documentView = field

    let coordinator = context.coordinator
    DispatchQueue.main.async { [weak scroll, weak field, weak coordinator] in
      guard let scroll, let field, let window = scroll.window else { return }
      coordinator?.begin(field, in: scroll, window: window)
    }
    return scroll
  }

  func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.actions = self }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    guard let width = proposal.width else { return nil }
    let size = NSSize(width: max(1, width - 2 * Self.inset.width), height: .greatestFiniteMagnitude)
    let measure = (text + "\u{00A0}" as NSString).boundingRect(
      with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: Self.font]
    )
    return CGSize(width: width, height: min(112, max(32, ceil(measure.height) + 2 * Self.inset.height)))
  }

  static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) {
    (view.documentView as? NSTextView)?.delegate = nil
    coordinator.stop()
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var actions: NoteTextView
    private weak var field: NSTextView?
    private var monitor: Any?

    init(actions: NoteTextView) { self.actions = actions }

    func begin(_ field: NSTextView, in scroll: NSScrollView, window: NSWindow) {
      self.field = field
      NotificationCenter.default.addObserver(self, selector: #selector(windowResigned),
                                             name: NSWindow.didResignKeyNotification, object: window)
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
        [weak self, weak scroll] event in
        if let scroll, let window = scroll.window,
           event.window !== window || !scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
          self?.save()
        }
        return event
      }
      if window.makeFirstResponder(field) {
        field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0))
      }
    }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    }

    func textDidChange(_ notification: Notification) {
      if let field = notification.object as? NSTextView { actions.change(field.string) }
    }

    func textDidEndEditing(_ notification: Notification) { save() }

    func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
      if command == #selector(NSResponder.cancelOperation(_:)) {
        stop()
        actions.cancel()
        return true
      }
      if command == #selector(NSResponder.insertNewline(_:)),
         NSApp.currentEvent?.modifierFlags.contains(.command) == true {
        save()
        return true
      }
      return false
    }

    @objc private func windowResigned(_ notification: Notification) { save() }

    private func save() {
      if let field { actions.submit(field.string) }
    }
  }
}

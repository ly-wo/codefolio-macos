import AppKit
import SwiftUI

struct InlineNameField: NSViewRepresentable {
  enum Style { case tab, title, attachment }
  static let titleFontSize: CGFloat = 15

  let value: String
  let placeholder: String
  let style: Style
  var foreground: Color?
  let submit: (String) -> Void
  let cancel: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField(string: value)
    field.placeholderString = placeholder
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.alignment = style == .tab ? .center : .left
    field.font = .systemFont(ofSize: style == .title ? Self.titleFontSize : NSFont.smallSystemFontSize,
                             weight: style == .attachment ? .regular : .semibold)
    if let foreground { field.textColor = NSColor(foreground) }
    field.usesSingleLineMode = true
    switch style {
    case .tab: field.setAccessibilityLabel("页签名称")
    case .title: field.setAccessibilityLabel("片段标题")
    case .attachment: field.setAccessibilityLabel("附件名称")
    }
    field.delegate = context.coordinator

    let coordinator = context.coordinator
    DispatchQueue.main.async { [weak field, weak coordinator] in
      guard let field, let window = field.window else { return }
      coordinator?.begin(field, in: window)
    }
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.actions = self
    if let foreground, field.textColor != NSColor(foreground) { field.textColor = NSColor(foreground) }
  }

  static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
    field.delegate = nil
    coordinator.stop()
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var actions: InlineNameField
    private weak var field: NSTextField?
    private var clickMonitor: Any?
    private var finished = false

    init(_ actions: InlineNameField) { self.actions = actions }

    func begin(_ field: NSTextField, in window: NSWindow) {
      guard !finished else { return }
      self.field = field
      NotificationCenter.default.addObserver(self, selector: #selector(windowResigned),
                                             name: NSWindow.didResignKeyNotification, object: window)
      clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
        [weak self] event in
        self?.saveIfClickedOutside(event)
        return event
      }
      field.selectText(nil)
      if actions.style == .title {
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: 0)
      }
    }

    func stop() {
      finished = true
      if let clickMonitor {
        NSEvent.removeMonitor(clickMonitor)
        self.clickMonitor = nil
      }
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      if command == #selector(NSResponder.insertNewline(_:)) {
        save()
        return true
      }
      if command == #selector(NSResponder.cancelOperation(_:)) {
        stop()
        actions.cancel()
        return true
      }
      return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      save()
    }

    @objc private func windowResigned(_ notification: Notification) {
      save()
    }

    private func saveIfClickedOutside(_ event: NSEvent) {
      guard let field, let window = field.window else { return }
      if event.window !== window || !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
        save()
      }
    }

    private func save() {
      guard !finished, let field else { return }
      let name = field.currentEditor()?.string ?? field.stringValue
      stop()
      actions.submit(name)
    }
  }
}

struct InlineSnippetTitle: View {
  let value: String
  let palette: WorkspacePalette
  @Binding var editing: Bool
  var rename: ((String) -> Void)?

  var body: some View {
    Group {
      if let rename {
        if editing {
          InlineNameField(value: value, placeholder: "片段标题", style: .title, foreground: palette.color(.snippetTitle, fallback: palette.ink),
                          submit: { name in
                            editing = false
                            rename(name.trimmingCharacters(in: .whitespacesAndNewlines))
                          },
                          cancel: { editing = false })
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          Button { editing = true } label: { label.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help("单击编辑标题")
            .accessibilityHint("单击编辑标题")
            .contextMenu {
              Button("复制标题") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
              }
            }
        }
      } else {
        label.textSelection(.enabled).help(value)
      }
    }
    .frame(height: 24, alignment: .leading)
    .onChange(of: rename != nil) { _, canEdit in
      if !canEdit { editing = false }
    }
  }

  private var label: some View {
    Text(value.isEmpty ? "片段标题" : value)
      .font(.system(size: InlineNameField.titleFontSize, weight: .semibold))
      .foregroundStyle(palette.color(.snippetTitle, fallback: value.isEmpty ? palette.muted : palette.ink))
      .lineLimit(1)
  }
}

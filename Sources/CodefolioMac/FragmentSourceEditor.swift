import AppKit
import CodefolioData
import SwiftUI

struct EditorPreferences: Equatable {
  let lineNumbers: Bool
  let highlightLine: Bool
  let lineEndings: Bool
  let styledHeadings: Bool
  let fontSize: Int
  let lineHeight: Double
  let tabWidth: Int
  let indentSpaces: Bool
  let autoIndent: Bool
  let invisible: Bool
  let detectLinks: Bool
  let fontFamily: String
  let wrap: Bool
  let wrapIndent: Int
  let completePairs: Bool
  let trimTrailing: Bool
  let formatPaste: Bool
  let overscroll: EditorOverscroll
  let markdownLists: Bool
  let markdownSpellcheck: Bool
  let theme: EditorTheme
}

struct FragmentSourceEditor: NSViewRepresentable {
  let content: String
  let pending: PendingFragmentContent?
  let language: String
  let palette: WorkspacePalette
  let mode: ReaderMode
  let setMode: ((ReaderMode) -> Void)?
  let preferences: EditorPreferences
  let change: (String) -> Void
  let save: ((String, String) -> Bool)?
  var accessibilityTitle = "子片段内容"
  var liveBinding = false
  var assistant: AssistantEditor?
  var fragmentID: String?
  var startAssistant: ((AssistantPrompt.Action) -> Void)?

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = FragmentSourceScrollView()
    scroll.borderType = .noBorder
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay

    let storage = NSTextStorage()
    let layout = NSLayoutManager()
    let container = NSTextContainer(containerSize: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = true
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    let text = FragmentTextView(frame: scroll.contentView.bounds, textContainer: container)
    text.minSize = .zero
    text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    text.isVerticallyResizable = true
    text.isHorizontallyResizable = false
    text.textContainerInset = NSSize(width: 8, height: 9)
    text.isRichText = false
    text.allowsUndo = true
    text.isAutomaticQuoteSubstitutionEnabled = false
    text.isAutomaticDashSubstitutionEnabled = false
    text.isAutomaticTextReplacementEnabled = false
    text.isAutomaticLinkDetectionEnabled = false
    text.isContinuousSpellCheckingEnabled = false
    text.isAutomaticSpellingCorrectionEnabled = false
    text.setAccessibilityLabel(accessibilityTitle)
    text.string = save == nil ? content : pending?.text ?? content
    text.delegate = context.coordinator
    text.onEndEditing = { [weak coordinator = context.coordinator, weak text] in
      if let text, let normalized = coordinator?.commit(text.string), normalized != text.string {
        let caret = text.selectedRange().location
        text.string = normalized
        text.setSelectedRange(NSRange(location: min(caret, normalized.utf16.count), length: 0))
      }
    }

    scroll.documentView = text
    let gutter = SourceLineNumbers(scrollView: scroll, orientation: .verticalRuler)
    gutter.clientView = text
    scroll.verticalRulerView = gutter
    scroll.hasVerticalRuler = true
    scroll.rulersVisible = preferences.lineNumbers
    context.coordinator.observeOutsideClicks(text)
    configure(text, applyStyle: true)
    text.setSelectedRange(NSRange(location: 0, length: 0))
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let text = scroll.documentView as? FragmentTextView else { return }
    let coordinator = context.coordinator
    let schemeChanged = coordinator.source.palette.scheme != palette.scheme
    let languageChanged = coordinator.source.language != language
    let preferencesChanged = coordinator.source.preferences != preferences
    coordinator.source = self
    let replace = content != text.string && (liveBinding || save == nil || text.string == coordinator.original)
    if replace {
      let caret = text.selectedRange().location
      text.string = content
      coordinator.original = content
      text.setSelectedRange(NSRange(location: min(caret, content.utf16.count), length: 0))
      text.undoManager?.removeAllActions()
    }
    if scroll.rulersVisible != preferences.lineNumbers { scroll.rulersVisible = preferences.lineNumbers }
    configure(text, applyStyle: replace || languageChanged || schemeChanged || preferencesChanged)
  }

  private func configure(_ text: FragmentTextView, applyStyle: Bool) {
    text.isEditable = save != nil
    text.mode = mode
    text.setMode = setMode
    assistant?.text = text
    assistant?.fragmentID = fragmentID
    text.startAssistant = startAssistant
    let theme = preferences.theme
    let base = NSColor(Color(themeRGB: theme.text))
    let interface = theme.overrides
    text.backgroundColor = NSColor(interface.color(.snippetBackground, fallback: Color(themeRGB: theme.background)))
    text.activeLineColor = preferences.highlightLine
      ? NSColor(interface.color(.currentLine, fallback: Color(themeRGB: theme.current))) : .clear
    text.insertionPointColor = NSColor(interface.color(.cursor, fallback: Color(nsColor: base)))
    text.selectedTextAttributes = [.foregroundColor: base,
      .backgroundColor: NSColor(interface.color(.selectedText, fallback: Color(themeRGB: theme.selection)))]
    let invisibles = theme.color(for: .invisible).map(NSColor.init) ?? .tertiaryLabelColor
    text.lineEndingColor = (language == "Markdown" || language == "CSS") && preferences.lineEndings ? invisibles : nil
    text.whitespaceColor = preferences.invisible ? invisibles : nil
    text.gutter?.textColor = theme.color(for: .line).map(NSColor.init) ?? base
    text.detectLinks = preferences.detectLinks
    text.isJSONDocument = language == "JSON"
    text.formatPastedJSON = preferences.formatPaste && (text.isJSONDocument || language == "Plain text")
    text.isContinuousSpellCheckingEnabled = language == "Markdown" && preferences.markdownSpellcheck
    text.isGrammarCheckingEnabled = text.isContinuousSpellCheckingEnabled
    text.isHorizontallyResizable = !preferences.wrap
    text.enclosingScrollView?.hasHorizontalScroller = !preferences.wrap
    text.textContainer?.widthTracksTextView = preferences.wrap
    if !preferences.wrap { text.textContainer?.containerSize.width = 10_000_000 }
    else if let width = text.enclosingScrollView?.contentSize.width { text.setFrameSize(NSSize(width: width, height: text.frame.height)) }
    (text.enclosingScrollView as? FragmentSourceScrollView)?.overscroll = preferences.overscroll.fraction
    if applyStyle {
      let size = CGFloat(min(32, max(9, preferences.fontSize)))
      text.baseFont = NSFont(name: preferences.fontFamily, size: size)
        ?? .monospacedSystemFont(ofSize: size, weight: .regular)
      text.font = text.baseFont
      text.textColor = base
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineHeightMultiple = min(2, max(1, preferences.lineHeight))
      paragraph.defaultTabInterval = ceil((" " as NSString).size(withAttributes: [.font: text.baseFont]).width)
        * CGFloat(min(8, max(2, preferences.tabWidth)))
      paragraph.tabStops = []
      if preferences.wrap {
        paragraph.headIndent = CGFloat(preferences.wrapIndent) * (" " as NSString).size(withAttributes: [.font: text.baseFont]).width
      }
      text.defaultParagraphStyle = paragraph
      text.typingAttributes[.paragraphStyle] = paragraph
      if let storage = text.textStorage, storage.length > 0 {
        storage.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: storage.length))
      }
      text.refreshLines()
      highlight(text)
    }
  }

  fileprivate func highlight(_ text: FragmentTextView) {
    guard let manager = text.layoutManager, let storage = text.textStorage else { return }
    let range = NSRange(location: 0, length: storage.length)
    manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
    manager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: range)
    manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
    if language == "Markdown" {
      styleMarkdown(text, storage: storage, manager: manager)
      if let rgb = preferences.theme.overrides.colors[ThemeRole.markdownCodeLine.rawValue] {
        for codeRange in SourceSyntax.markdownCode(in: storage.string) {
          manager.addTemporaryAttribute(.backgroundColor, value: NSColor(Color(themeRGB: rgb)), forCharacterRange: codeRange)
        }
      }
    } else if language != "Plain text", storage.length <= 120_000 {
      for match in SourceSyntax.tokens(in: storage.string, css: language == "CSS") {
        if let color = preferences.theme.color(for: match.category) {
          manager.addTemporaryAttribute(.foregroundColor, value: NSColor(color), forCharacterRange: match.range)
        }
      }
    }
    text.links = (preferences.detectLinks && storage.length <= 120_000)
      ? Self.linkDetection.matches(in: storage.string, options: [], range: range) : []
    for link in text.links {
      manager.addTemporaryAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .foregroundColor: NSColor.linkColor], forCharacterRange: link.range)
    }
  }

  private static let linkDetection = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

  private func styleMarkdown(_ text: FragmentTextView, storage: NSTextStorage, manager: NSLayoutManager) {
    let headings = preferences.styledHeadings && storage.length <= 120_000
      ? MarkdownSourceHeading.scan(storage.string as NSString, lineStarts: text.lineStarts) : []
    let sizes: [CGFloat] = [22, 19, 16, 14, 13, 12]
    storage.beginEditing()
    var end = 0
    for heading in headings {
      let body = NSRange(location: end, length: heading.line.location - end)
      applyFont(text.baseFont, to: body, in: storage)
      let font = NSFont.monospacedSystemFont(ofSize: sizes[heading.level - 1] + text.baseFont.pointSize - 12,
                                           weight: .semibold)
      applyFont(font, to: heading.line, in: storage)
      end = NSMaxRange(heading.line)
    }
    applyFont(text.baseFont, to: NSRange(location: end, length: storage.length - end), in: storage)
    storage.endEditing()

    let titleColor = preferences.theme.color(for: .keyword).map(NSColor.init) ?? text.textColor ?? .labelColor
    let markerColor = preferences.theme.color(for: .comment).map(NSColor.init) ?? titleColor
    for heading in headings {
      manager.addTemporaryAttribute(.foregroundColor, value: titleColor, forCharacterRange: heading.line)
      manager.addTemporaryAttribute(.foregroundColor, value: markerColor, forCharacterRange: heading.opening)
      if let closing = heading.closing {
        manager.addTemporaryAttribute(.foregroundColor, value: markerColor, forCharacterRange: closing)
      }
    }
  }

  private func applyFont(_ font: NSFont, to range: NSRange, in storage: NSTextStorage) {
    guard range.length > 0 else { return }
    var needsChange = false
    storage.enumerateAttribute(.font, in: range, options: .longestEffectiveRangeNotRequired) { value, _, stop in
      if value as? NSFont != font { needsChange = true; stop.pointee = true }
    }
    if needsChange { storage.addAttribute(.font, value: font, range: range) }
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    coordinator.stop()
    guard let text = scroll.documentView as? FragmentTextView else { return }
    text.delegate = nil
    text.onEndEditing = nil
    text.startAssistant = nil
    let content = text.string
    if content != coordinator.original {
      // A keyboard shortcut can replace the view before AppKit delivers focus loss.
      DispatchQueue.main.async { coordinator.commit(content) }
    }
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var source: FragmentSourceEditor
    var original: String
    private var outsideClick: Any?
    private var resignObserver: NSObjectProtocol?
    private let editorUndo = UndoManager()

    init(_ source: FragmentSourceEditor) {
      self.source = source
      original = source.save == nil ? source.content : source.pending?.original ?? source.content
    }

    fileprivate func observeOutsideClicks(_ text: FragmentTextView) {
      outsideClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
        [weak text] event in
        guard let text, let window = text.window, window.firstResponder === text,
              let scroll = text.enclosingScrollView else { return event }
        if event.window !== window || !scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
          window.makeFirstResponder(nil)
        }
        return event
      }
      resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                               object: nil, queue: .main) { [weak text] notice in
        MainActor.assumeIsolated {
          if let text, let window = text.window, notice.object as? NSWindow === window,
             window.firstResponder === text { window.makeFirstResponder(nil) }
        }
      }
    }

    func stop() {
      if let outsideClick { NSEvent.removeMonitor(outsideClick) }
      if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }

    func textDidChange(_ notification: Notification) {
      guard let text = notification.object as? FragmentTextView else { return }
      text.refreshLines()
      if !text.hasMarkedText() { source.highlight(text) }
      source.change(text.string)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      (notification.object as? FragmentTextView)?.invalidateActiveLine()
    }

    func textView(_ text: NSTextView, doCommandBy command: Selector) -> Bool {
      guard text.isEditable, !text.hasMarkedText() else { return false }
      let selection = text.selectedRange()
      if command == #selector(NSResponder.insertTab(_:)), source.preferences.indentSpaces {
        let spaces = String(repeating: " ", count: min(8, max(2, source.preferences.tabWidth)))
        text.insertText(spaces, replacementRange: selection)
        return true
      }
      if command == #selector(NSResponder.insertNewline(_:)) {
        let value = text.string as NSString
        let start = value.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let prefix = value.substring(with: NSRange(location: start, length: selection.location - start))
        let indent = prefix.prefix { $0 == " " || $0 == "\t" }
        if source.language == "Markdown", source.preferences.markdownLists {
          if prefix.trimmingCharacters(in: .whitespaces).hasPrefix("```"),
             prefix.trimmingCharacters(in: .whitespaces).dropFirst(3).allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) {
            text.insertText("\n\(indent)\n\(indent)```", replacementRange: selection)
            text.setSelectedRange(NSRange(location: selection.location + 1 + indent.utf16.count, length: 0))
            return true
          }
          if let marker = prefix.range(of: #"^\s*(?:[-+*]|[0-9]+\.)\s+"#, options: .regularExpression) {
            let oldMarker = String(prefix[marker])
            if prefix[marker.upperBound...].isEmpty {
              text.insertText("\n", replacementRange: NSRange(location: start, length: selection.location - start))
            } else {
              var next = oldMarker
              if let range = next.range(of: #"\d+"#, options: .regularExpression),
                 let number = Int(next[range]), number < Int.max { next.replaceSubrange(range, with: String(number + 1)) }
              text.insertText("\n" + next, replacementRange: selection)
            }
            return true
          }
        }
        if source.preferences.autoIndent, !indent.isEmpty {
          text.insertText("\n" + indent, replacementRange: selection)
          return true
        }
      }
      return false
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
      guard source.preferences.completePairs, !textView.hasMarkedText(),
            let replacementString, let close = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'"][replacementString]
      else { return true }
      let selected = (textView.string as NSString).substring(with: range)
      textView.insertText(replacementString + selected + close, replacementRange: range)
      textView.setSelectedRange(NSRange(location: range.location + 1, length: range.length))
      return false
    }

    func undoManager(for view: NSTextView) -> UndoManager? { editorUndo }

    @discardableResult
    func commit(_ content: String) -> String? {
      guard content != original else { return nil }
      let normalized = source.preferences.trimTrailing
        ? content.replacingOccurrences(of: #"(?m)[ \t]+(?=\r?$)"#, with: "", options: .regularExpression)
        : content
      guard source.save?(original, normalized) == true else { return nil }
      original = normalized
      return normalized
    }
  }
}

private final class FragmentTextView: NSTextView {
  var baseFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  var mode = ReaderMode.source
  var setMode: ((ReaderMode) -> Void)?
  var onEndEditing: (() -> Void)?
  var startAssistant: ((AssistantPrompt.Action) -> Void)?
  var activeLineColor = NSColor.clear
  var detectLinks = false
  var links: [NSTextCheckingResult] = []
  var isJSONDocument = false
  var formatPastedJSON = false

  override func paste(_ sender: Any?) {
    if formatPastedJSON, let plain = NSPasteboard.general.string(forType: .string),
       let formatted = JSONPaste.formatted(plain, in: string, replacing: selectedRange(), jsonDocument: isJSONDocument) {
      insertText(formatted, replacementRange: selectedRange())
    } else { super.paste(sender) }
  }

  override func mouseDown(with event: NSEvent) {
    if detectLinks, event.modifierFlags.contains(.command) {
      let position = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
      if let url = links.first(where: { NSLocationInRange(position, $0.range) })?.url,
         let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
        NSWorkspace.shared.open(url)
        return
      }
    }
    super.mouseDown(with: event)
  }

  var lineEndingColor: NSColor?
  var whitespaceColor: NSColor?
  private(set) var lineStarts = [0]
  var gutter: SourceLineNumbers? { enclosingScrollView?.verticalRulerView as? SourceLineNumbers }

  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    onEndEditing?()
    return true
  }

  func refreshLines() {
    let source = string as NSString
    lineStarts = [0]
    var offset = 0
    while offset < source.length {
      var end = offset
      var contentsEnd = offset
      source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
      if end > contentsEnd { lineStarts.append(end) }
      offset = end
    }
    gutter?.ruleThickness = CGFloat(max(33, String(lineStarts.count).count * 7 + 15))
    invalidateActiveLine()
  }

  func lineIndex(at offset: Int) -> Int {
    var lower = 0
    var upper = lineStarts.count
    while lower + 1 < upper {
      let middle = (lower + upper) / 2
      if lineStarts[middle] <= offset { lower = middle }
      else { upper = middle }
    }
    return lower
  }

  func invalidateActiveLine() {
    setNeedsDisplay(visibleRect)
    gutter?.needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let markerColor = lineEndingColor ?? whitespaceColor, let manager = layoutManager,
          let container = textContainer else { return }
    let visible = dirtyRect.intersection(visibleRect).intersection(bounds)
    guard !visible.isEmpty else { return }
    let origin = textContainerOrigin
    let textRect = visible.offsetBy(dx: -origin.x, dy: -origin.y)
    let glyphRange = manager.glyphRange(forBoundingRect: textRect, in: container)
    let source = string as NSString
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 9), .foregroundColor: markerColor,
    ]
    let symbol = "↵" as NSString
    let height = symbol.size(withAttributes: attributes).height
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSBezierPath(rect: visible).addClip()
    manager.enumerateLineFragments(forGlyphRange: glyphRange) { _, used, _, glyphs, _ in
      let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
      guard characters.length > 0 else { return }
      if let whitespaceColor = self.whitespaceColor {
        var spaceStyle = attributes
        spaceStyle[.foregroundColor] = whitespaceColor
        for position in characters.location..<min(NSMaxRange(characters), source.length) {
          let value = source.character(at: position)
          guard value == 32 || value == 9 else { continue }
          let glyph = manager.glyphIndexForCharacter(at: position)
          guard NSLocationInRange(glyph, glyphs) else { continue }
          let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
          let mark = (value == 32 ? "·" : "→") as NSString
          mark.draw(at: NSPoint(x: origin.x + rect.midX - mark.size(withAttributes: spaceStyle).width / 2,
                                y: origin.y + used.midY - height / 2), withAttributes: spaceStyle)
        }
      }
      guard self.lineEndingColor != nil else { return }
      let last = NSMaxRange(characters) - 1
      var end = last
      var bodyEnd = last
      source.getLineStart(nil, end: &end, contentsEnd: &bodyEnd, for: NSRange(location: last, length: 0))
      guard end == last + 1, end > bodyEnd, bodyEnd > self.lineStarts[self.lineIndex(at: last)] else { return }
      symbol.draw(at: NSPoint(x: origin.x + used.maxX + 2, y: origin.y + used.midY - height / 2),
                  withAttributes: attributes)
    }
  }

  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    guard let manager = layoutManager, let container = textContainer else { return }
    manager.ensureLayout(forBoundingRect: visibleRect, in: container)
    let offset = selectedRange().location
    let line: NSRect
    if offset >= (string as NSString).length && manager.extraLineFragmentTextContainer === container {
      line = manager.extraLineFragmentRect
    } else if manager.numberOfGlyphs > 0 {
      let character = min(offset, (string as NSString).length - 1)
      let glyph = manager.glyphIndexForCharacter(at: character)
      line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    } else {
      line = NSRect(x: 0, y: 0, width: 0, height: manager.defaultLineHeight(for: font ?? baseFont))
    }
    activeLineColor.setFill()
    NSRect(x: rect.minX, y: line.minY + textContainerOrigin.y, width: rect.width, height: line.height)
      .intersection(rect).fill()
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event) ?? NSMenu()
    guard setMode != nil else { return menu }
    let item = NSMenuItem(title: "预览模式", action: nil, keyEquivalent: "")
    let submenu = NSMenu(title: item.title)
    for (index, choice) in ReaderMode.allCases.enumerated() {
      let option = NSMenuItem(title: choice.rawValue, action: #selector(selectPreview(_:)), keyEquivalent: "")
      option.tag = index
      option.target = self
      option.state = choice == mode ? .on : .off
      submenu.addItem(option)
    }
    item.submenu = submenu
    if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
    menu.insertItem(item, at: 0)
    if startAssistant != nil {
      let actions = NSMenu()
      for (index, name) in ["改写…", "解释代码…"].enumerated() {
        let command = NSMenuItem(title: name, action: #selector(assist(_:)), keyEquivalent: "")
        command.tag = index
        command.target = self
        actions.addItem(command)
      }
      let parent = NSMenuItem(title: "片段助手", action: nil, keyEquivalent: "")
      parent.submenu = actions
      menu.insertItem(parent, at: 0)
    }
    return menu
  }

  @objc private func assist(_ item: NSMenuItem) { startAssistant?(item.tag == 0 ? .rewrite : .explain) }

  @objc private func selectPreview(_ item: NSMenuItem) { setMode?(ReaderMode.allCases[item.tag]) }
}

private final class FragmentSourceScrollView: NSScrollView {
  var overscroll: CGFloat = 0 {
    didSet { if oldValue != overscroll { tile() } }
  }
  override func tile() {
    super.tile()
    let bottom = bounds.height * overscroll
    if contentInsets.bottom != bottom {
      automaticallyAdjustsContentInsets = false
      contentInsets.bottom = bottom
    }
    guard let editor = documentView as? FragmentTextView else { return }
    let viewport = contentSize
    if editor.minSize != viewport { editor.minSize = viewport }
    let size = NSSize(width: viewport.width, height: max(viewport.height, editor.frame.height))
    if editor.frame.size != size { editor.setFrameSize(size) }
  }
}

private final class SourceLineNumbers: NSRulerView {
  var textColor = NSColor.secondaryLabelColor
  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    guard let editor = clientView as? FragmentTextView, let manager = editor.layoutManager,
          let container = editor.textContainer else { return }
    let gutterRect = dirtyRect.intersection(bounds)
    guard !gutterRect.isEmpty else { return }
    // Draw the gutter directly so NSRulerView does not paint its baseline into the header.
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSBezierPath(rect: gutterRect).addClip()
    editor.backgroundColor.setFill()
    gutterRect.fill()
    let editorRect = convert(gutterRect, to: editor)
    let origin = editor.textContainerOrigin
    let textRect = NSRect(x: 0, y: editorRect.minY - origin.y, width: max(1, editor.visibleRect.width),
                          height: editorRect.height)
    manager.ensureLayout(forBoundingRect: textRect, in: container)
    let range = manager.glyphRange(forBoundingRect: textRect, in: container)
    manager.enumerateLineFragments(forGlyphRange: range) { line, _, _, glyphs, _ in
      let character = manager.characterIndexForGlyph(at: glyphs.location)
      let index = editor.lineIndex(at: character)
      if editor.lineStarts[index] == character { self.drawNumber(index + 1, at: line, in: editor) }
    }
    if manager.extraLineFragmentTextContainer === container {
      drawNumber(editor.lineStarts.count, at: manager.extraLineFragmentRect, in: editor)
    } else if editor.string.isEmpty {
      let height = manager.defaultLineHeight(for: editor.font ?? editor.baseFont)
      drawNumber(1, at: NSRect(x: 0, y: 0, width: 0, height: height), in: editor)
    }
  }

  private func drawNumber(_ number: Int, at line: NSRect, in editor: FragmentTextView) {
    let center = convert(NSPoint(x: 0, y: line.midY + editor.textContainerOrigin.y), from: editor).y
    guard bounds.minY - line.height <= center && center <= bounds.maxY + line.height else { return }
    if number == editor.lineIndex(at: editor.selectedRange().location) + 1 {
      editor.activeLineColor.setFill()
      NSRect(x: bounds.minX, y: center - line.height / 2, width: bounds.width, height: line.height).fill()
    }
    let value = String(number) as NSString
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                    .foregroundColor: textColor]
    let size = value.size(withAttributes: attributes)
    value.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: center - size.height / 2),
               withAttributes: attributes)
  }
}

import CodefolioData
import AppKit
import SwiftUI

struct PendingFragmentContent {
  let original: String
  let text: String
}

struct FragmentContentPane: View {
  let fragment: Fragment
  @Binding var mode: ReaderMode
  var pending: PendingFragmentContent?
  var liveChange: ((String) -> Void)?
  var save: ((String, String) -> Bool)?
  var assistant: AssistantEditor?
  var startAssistant: ((AssistantPrompt.Action) -> Void)?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @AppStorage("editorLineNumbers") private var lineNumbers = true
  @AppStorage("editorHighlightLine") private var highlightLine = true
  @AppStorage("editorMarkdownLineEndings") private var lineEndings = true
  @AppStorage("editorMarkdownHeadings") private var styledHeadings = true
  @AppStorage("editorFontSize") private var fontSize = 12
  @AppStorage("editorLineHeight") private var lineHeight = 1.0
  @AppStorage("editorTabWidth") private var tabWidth = 4
  @AppStorage("editorSpaces") private var indentSpaces = false
  @AppStorage("editorAutoIndent") private var autoIndent = false
  @AppStorage("editorInvisible") private var invisible = false
  @AppStorage("editorDetectLinks") private var detectLinks = true
  @AppStorage("editorFontFamily") private var fontFamily = ""
  @AppStorage("editorWrap") private var wrap = true
  @AppStorage("editorWrapIndent") private var wrapIndent = false
  @AppStorage("editorWrapWidth") private var wrapWidth = 2
  @AppStorage("editorCompletePairs") private var completePairs = false
  @AppStorage("editorTrimTrailing") private var trimTrailing = false
  @AppStorage("editorFormatPaste") private var formatPaste = false
  @AppStorage("editorOverscroll") private var overscroll = EditorOverscroll.none
  @AppStorage("markdownCompleteLists") private var markdownLists = true
  @AppStorage("markdownSpellcheck") private var markdownSpellcheck = false
  @Namespace private var splitSpace
  @State private var workingText: String?
  @State private var splitFraction: CGFloat = 0.5
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }

  var body: some View {
    GeometryReader { geometry in
      let width = max(1, geometry.size.width - 1)
      HStack(spacing: 0) {
        if mode != .reading {
          source
            .frame(width: mode == .split ? width * splitFraction : geometry.size.width)
            .frame(maxHeight: .infinity)
        }
        if mode == .split { divider(width: width) }
        if mode != .source { preview }
      }
      .coordinateSpace(name: splitSpace)
    }
    .background(palette.canvas)
  }

  private var source: some View {
    FragmentSourceEditor(
      content: fragment.content, pending: pending, language: fragment.language,
      palette: palette, mode: mode, setMode: { mode = $0 },
      preferences: EditorPreferences(lineNumbers: lineNumbers, highlightLine: highlightLine, lineEndings: lineEndings,
                                     styledHeadings: styledHeadings, fontSize: fontSize, lineHeight: lineHeight,
                                     tabWidth: tabWidth, indentSpaces: indentSpaces, autoIndent: autoIndent,
                                     invisible: invisible, detectLinks: detectLinks, fontFamily: fontFamily,
                                     wrap: wrap, wrapIndent: wrapIndent ? wrapWidth : 0, completePairs: completePairs,
                                     trimTrailing: trimTrailing, formatPaste: formatPaste, overscroll: overscroll,
                                     markdownLists: markdownLists, markdownSpellcheck: markdownSpellcheck,
                                     theme: theme ?? EditorTheme.presets[scheme == .dark ? 1 : 0]),
      change: { text in
        workingText = text
        liveChange?(text)
      },
      save: save.map { commit in
        { original, content in
          guard commit(original, content) else { return false }
          workingText = nil
          return true
        }
      },
      assistant: assistant, fragmentID: fragment.id, startAssistant: startAssistant
    )
  }

  private var preview: some View {
    Group {
      if fragment.language == "Markdown" {
        ReadableCode(fragment: renderedFragment, styledMarkdown: true)
      } else {
        ScrollView {
          ReadableCode(fragment: renderedFragment)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(palette.canvas)
    .accessibilityLabel("预览内容")
    .contextMenu { Menu("预览模式") { FragmentPreviewOptions(mode: $mode) } }
  }

  private func divider(width: CGFloat) -> some View {
    palette.line.frame(width: 1)
      .overlay {
        Color.clear.frame(width: 9).contentShape(Rectangle())
          .onHover { inside in
            if inside { NSCursor.resizeLeftRight.set() }
            else { NSCursor.arrow.set() }
          }
          .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(splitSpace))
            .onChanged { splitFraction = min(0.75, max(0.25, $0.location.x / width)) })
      }
      .zIndex(1)
      .accessibilityElement()
      .accessibilityLabel("预览分隔线")
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: splitFraction = min(0.75, splitFraction + 0.05)
        case .decrement: splitFraction = max(0.25, splitFraction - 0.05)
        @unknown default: break
        }
      }
  }

  private var renderedFragment: Fragment {
    var copy = fragment
    if let text = workingText ?? pending?.text { copy.content = text }
    return copy
  }
}

struct FragmentPreviewButton: View {
  @Binding var mode: ReaderMode
  let palette: WorkspacePalette

  var body: some View {
    Button { mode = mode == .source ? .split : .source } label: {
      Image(systemName: "eye")
        .frame(width: 23, height: 20)
        .foregroundStyle(mode == .source ? palette.muted : palette.accent)
        .background(mode == .source ? .clear : palette.selection, in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(mode == .source ? "显示并排预览" : "关闭预览")
    .accessibilityLabel("预览")
    .accessibilityValue(mode.rawValue)
    .contextMenu { FragmentPreviewOptions(mode: $mode) }
  }
}

private struct FragmentPreviewOptions: View {
  @Binding var mode: ReaderMode

  var body: some View {
    ForEach(ReaderMode.allCases) { choice in
      Button { mode = choice } label: {
        if mode == choice { Label(choice.rawValue, systemImage: "checkmark") }
        else { Text(choice.rawValue) }
      }
    }
  }
}

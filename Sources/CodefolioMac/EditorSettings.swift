import AppKit
import SwiftUI

enum EditorOverscroll: String, CaseIterable, Identifiable {
  case none = "无", half = "半屏", full = "一屏"
  var id: Self { self }
  var fraction: CGFloat { self == .none ? 0 : self == .half ? 0.5 : 1 }
}

struct EditorSettings: View {
  @AppStorage("editorLineNumbers") private var lineNumbers = true
  @AppStorage("editorHighlightLine") private var highlightLine = true
  @AppStorage("editorMarkdownLineEndings") private var lineEndings = true
  @AppStorage("editorInvisible") private var invisible = false
  @AppStorage("editorDetectLinks") private var detectLinks = true
  @AppStorage("editorFontFamily") private var fontFamily = ""
  @AppStorage("editorFontSize") private var fontSize = 12
  @AppStorage("editorLineHeight") private var lineHeight = 1.0
  @AppStorage("editorTabWidth") private var tabWidth = 4
  @AppStorage("editorSpaces") private var indentSpaces = false
  @AppStorage("editorAutoIndent") private var autoIndent = false
  @AppStorage("editorWrap") private var wrap = true
  @AppStorage("editorWrapIndent") private var wrapIndent = false
  @AppStorage("editorWrapWidth") private var wrapWidth = 2
  @AppStorage("editorCompletePairs") private var completePairs = false
  @AppStorage("editorTrimTrailing") private var trimTrailing = false
  @AppStorage("editorFormatPaste") private var formatPaste = false
  @AppStorage("editorOverscroll") private var overscroll = EditorOverscroll.none
  @State private var choosingFont = false

  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      PreferenceRow("缩进") {
        Picker("缩进", selection: $indentSpaces) {
          Text("Tab").tag(false)
          Text("空格").tag(true)
        }.labelsHidden().frame(width: 112)
      }
      PreferenceRow("Tab 宽度") { Stepper("\(tabWidth) 字符", value: $tabWidth, in: 2...8).fixedSize() }
      PreferenceRow("行高") {
        Stepper(lineHeight.formatted(.number.precision(.fractionLength(1))), value: $lineHeight,
                in: 1.0...2.0, step: 0.1).fixedSize()
      }
      PreferenceRow("显示") {
        VStack(alignment: .leading, spacing: 5) {
          Toggle("行号", isOn: $lineNumbers)
          Toggle("高亮当前行", isOn: $highlightLine)
          Toggle("显示不可见字符", isOn: $invisible)
          Toggle("显示 Markdown 换行标记", isOn: $lineEndings)
          Toggle("识别超链接（⌘ 点击打开）", isOn: $detectLinks)
        }
      }
      PreferenceRow("换行") {
        VStack(alignment: .leading, spacing: 5) {
          Toggle("自动换行", isOn: $wrap)
          HStack {
            Toggle("续行缩进", isOn: $wrapIndent)
            Stepper("\(wrapWidth) 空格", value: $wrapWidth, in: 1...12).fixedSize().disabled(!wrapIndent)
          }.disabled(!wrap)
        }
      }
      PreferenceRow("代码补全") {
        VStack(alignment: .leading, spacing: 5) {
          Toggle("补全括号和引号", isOn: $completePairs)
          Toggle("换行时继承缩进", isOn: $autoIndent)
          Toggle("保存时移除行末空格", isOn: $trimTrailing)
          Toggle("粘贴时格式化 JSON", isOn: $formatPaste)
        }
      }
      PreferenceRow("溢出滚动") {
        Picker("溢出滚动", selection: $overscroll) {
          ForEach(EditorOverscroll.allCases) { Text($0.rawValue).tag($0) }
        }.labelsHidden().frame(width: 112)
      }
      PreferenceRow("字体") {
        HStack {
          Text("\(fontFamily.isEmpty ? "系统等宽" : fontFamily) · \(fontSize) pt")
            .font(.system(.body, design: .monospaced)).lineLimit(1)
            .frame(maxWidth: 288, alignment: .leading)
          Button("选择…") { choosingFont.toggle() }.popover(isPresented: $choosingFont) {
            VStack(alignment: .leading, spacing: 10) {
              Picker("字体", selection: $fontFamily) {
                Text("系统等宽").tag("")
                ForEach(NSFontManager.shared.availableFontFamilies, id: \.self) { Text($0).tag($0) }
              }.frame(width: 245)
              Stepper("字号 \(fontSize) pt", value: $fontSize, in: 9...32)
            }.padding(15)
          }
          Button("重置") { fontFamily = ""; fontSize = 12; lineHeight = 1.0 }
        }
      }
    }
  }
}

import Foundation
import QuickLook
import SwiftUI
import CodefolioData

enum ReaderMode: String, CaseIterable, Identifiable {
  case source = "仅源码", split = "并排预览", reading = "仅预览"
  var id: Self { self }
}

struct ReadableCode: View {
  let fragment: Fragment
  var showSource = false
  var styledMarkdown = false
  @Environment(\.colorScheme) private var scheme
  @State private var attachmentPreview: URL?
  @State private var attachmentError: String?
  @Environment(\.editorTheme) private var theme
  private var colors: EditorTheme { theme ?? EditorTheme.presets[scheme == .dark ? 1 : 0] }
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: colors.overrides) }
  var body: some View {
    if fragment.language == "Markdown" && !showSource {
      Group {
        if styledMarkdown { MarkdownPreview(text: fragment.content) }
        else { MarkdownSurface(text: fragment.content) }
      }
        .id(fragment.id)
        .environment(\.openURL, OpenURLAction { url in
          guard url.scheme == AttachmentFiles.linkScheme else { return .systemAction }
          do {
            guard let attachment = AttachmentFiles.resolve(url, in: fragment.attachments) else {
              throw AttachmentFileError.changed
            }
            attachmentPreview = try AttachmentFiles.temporaryCopy(attachment)
          } catch { attachmentError = error.localizedDescription }
          return .handled
        })
        .quickLookPreview($attachmentPreview)
        .onChange(of: attachmentPreview) { previous, _ in
          if let previous { AttachmentFiles.removePreview(previous) }
        }
        .onDisappear {
          if let attachmentPreview { AttachmentFiles.removePreview(attachmentPreview) }
        }
        .alert("附件", isPresented: Binding(
          get: { attachmentError != nil }, set: { if !$0 { attachmentError = nil } }
        ), presenting: attachmentError) { _ in
          Button("好", role: .cancel) {}
        } message: { message in Text(message) }
    } else {
      let lineCount = fragment.content.components(separatedBy: "\n").count
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: 14) {
          if lineCount <= 4000 {
            Text((1...lineCount).map(String.init).joined(separator: "\n"))
              .foregroundStyle(palette.muted)
              .multilineTextAlignment(.trailing)
              .fixedSize(horizontal: true, vertical: true)
              .accessibilityHidden(true)
          }
          Text(highlight(fragment.content, plain: fragment.language == "Plain text" || fragment.language == "Markdown"))
            .fixedSize(horizontal: true, vertical: true)
            .textSelection(.enabled)
        }
        .font(.system(.callout, design: .monospaced))
        .lineSpacing(5)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private func highlight(_ text: String, plain: Bool) -> AttributedString {
    guard !plain, text.utf16.count <= 120_000 else { return AttributedString(text) }
    var output = AttributedString()
    var previous = text.startIndex
    for match in SourceSyntax.tokens(in: text, css: fragment.language == "CSS") {
      guard let range = Range(match.range, in: text) else { continue }
      output += AttributedString(text[previous..<range.lowerBound])
      let value = String(text[range])
      var token = AttributedString(value)
      token.foregroundColor = colors.color(for: match.category)
      output += token
      previous = range.upperBound
    }
    output += AttributedString(text[previous...])
    return output
  }
}


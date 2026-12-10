import Foundation
import UniformTypeIdentifiers
import CodefolioData

struct SnippetExport {
  enum Format {
    case plainText, html

    var contentType: UTType { self == .html ? .html : .plainText }
    var fileExtension: String { self == .html ? "html" : "txt" }
  }

  let entry: Entry

  var title: String {
    let value = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? "未命名" : value
  }

  func filename(for format: Format) -> String {
    let forbidden = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
    let safe = title.components(separatedBy: forbidden).joined(separator: "_")
      .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
    var filename = String(safe.prefix(60))
    while filename.utf8.count > 240 { filename.removeLast() }
    return "\(filename.isEmpty ? "片段" : filename).\(format.fileExtension)"
  }

  func contents(for format: Format) -> String { format == .html ? html : plainText }

  var plainText: String {
    let sections = entry.fragments.map { fragment in
      [heading(for: fragment), fragment.note, fragment.content]
        .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
    return ([title] + sections).filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
  }

  private func heading(for fragment: Fragment) -> String {
    entry.fragments.count > 1 || !fragment.title.isEmpty ? fragment.label : ""
  }

  private var html: String {
    let sections = entry.fragments.map { fragment in
      let name = heading(for: fragment)
      let heading = name.isEmpty ? "" : "<h2>\(escape(name))</h2>"
      let note = fragment.note.isEmpty ? "" : "<p class=\"note\">\(escape(fragment.note))</p>"
      let content = fragment.language == "Markdown"
        ? MarkdownBlock.parse(fragment.content).map(render).joined(separator: "\n")
        : "<pre><code>\(escape(fragment.content))</code></pre>"
      return "<section>\(heading)\(note)\(content)</section>"
    }.joined(separator: "\n")

    return """
      <!doctype html>
      <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
      <title>\(escape(title))</title>
      <style>
      :root{color-scheme:light dark}
      body{max-width:52rem;margin:3rem auto;padding:0 1.25rem;font:1rem/1.55 system-ui,sans-serif;overflow-wrap:anywhere}
      section+section{border-top:1px solid GrayText;margin-top:2rem;padding-top:1rem}
      pre{overflow:auto;padding:1rem;background:color-mix(in srgb, CanvasText 8%, Canvas);border-radius:.45rem}
      blockquote{border-inline-start:.2rem solid GrayText;padding-inline-start:1rem;margin-inline-start:0}
      .note{white-space:pre-wrap}
      table{border-collapse:collapse} th,td{border:1px solid GrayText;padding:.3rem .55rem}
      </style></head>
      <body><main><h1>\(escape(title))</h1>
      \(sections)
      </main></body></html>
      """
  }

  private func render(_ block: MarkdownBlock) -> String {
    switch block {
    case .text(let run):
      let element: String
      switch run.kind {
      case .header(let level):
        let tag = "h\(min(max(level + 1, 2), 6))"
        element = "<\(tag)>\(inline(run.text))</\(tag)>"
      case .codeBlock:
        element = "<pre><code>\(escape(String(run.text.characters)))</code></pre>"
      case .thematicBreak:
        element = "<hr>"
      default:
        let marker = run.marker.map { escape($0) + " " } ?? ""
        element = "<p style=\"margin-inline-start:\(max(0, run.listIndent))em\">\(marker)\(inline(run.text))</p>"
      }
      return run.quoted ? "<blockquote>\(element)</blockquote>" : element
    case .table(let rows):
      let body = rows.map { row in
        let tag = row.isHeader ? "th" : "td"
        let cells = row.cells.map { "<\(tag)>\(inline($0))</\(tag)>" }.joined()
        return "<tr>\(cells)</tr>"
      }.joined()
      return "<table>\(body)</table>"
    }
  }

  private func inline(_ text: AttributedString) -> String {
    text.runs.map { run in
      var content = escape(String(text[run.range].characters))
      if let intent = run.inlinePresentationIntent {
        if intent.contains(.code) { content = "<code>\(content)</code>" }
        if intent.contains(.emphasized) { content = "<em>\(content)</em>" }
        if intent.contains(.stronglyEmphasized) { content = "<strong>\(content)</strong>" }
        if intent.contains(.strikethrough) { content = "<s>\(content)</s>" }
      }
      if let url = run.link, let scheme = url.scheme?.lowercased(),
         ["https", "http", "mailto"].contains(scheme) {
        content = "<a href=\"\(escape(url.absoluteString))\" rel=\"noreferrer\">\(content)</a>"
      }
      return content
    }.joined()
  }

  private func escape(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;")
      .replacingOccurrences(of: "'", with: "&#39;")
  }
}

import AppKit
import SwiftUI
import WebKit

struct MarkdownPreview: View {
  let text: String
  var cssOverride: String?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @Environment(\.openURL) private var openURL
  @AppStorage("markdownStyles") private var styles = Data()
  @AppStorage("markdownActiveStyle") private var active = ""
  @AppStorage("markdownCompactPreview") private var compact = false
  @AppStorage("markdownKeepBreaks") private var breaks = false
  @AppStorage("markdownSmartPunctuation") private var smart = true
  @AppStorage("markdownGuessCode") private var guess = false
  @AppStorage("markdownCopyButton") private var copy = true
  @AppStorage("markdownWrapCode") private var wrap = true
  @AppStorage("markdownHeadingDividers") private var rules = true
  @State private var document = MarkdownPage(html: "", code: [])

  private var input: MarkdownInput {
    let css = cssOverride ?? MarkdownStyle.catalog(styles).first {
      $0.id == (active.isEmpty ? compact ? "compact" : "modern" : active)
    }?.css ?? ""
    return MarkdownInput(text: text, css: css, dark: scheme == .dark, breaks: breaks, smart: smart,
                         guess: guess, copy: copy, wrap: wrap, rules: rules, interface: theme?.overrides ?? ThemeInterface())
  }

  var body: some View {
    let input = self.input
    MarkdownWebView(document: document, open: { openURL($0) })
      .accessibilityLabel("Markdown 预览")
      .task(id: input) {
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        let work = Task.detached(priority: .userInitiated) { MarkdownPage.make(input) }
        let page = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if !Task.isCancelled { document = page }
      }
  }
}

private struct MarkdownInput: Equatable, Sendable {
  let text: String
  let css: String
  let dark: Bool
  let breaks: Bool
  let smart: Bool
  let guess: Bool
  let copy: Bool
  let wrap: Bool
  let rules: Bool
  let interface: ThemeInterface
}

private struct MarkdownPage: Equatable, Sendable {
  let html: String
  let code: [String]

  private enum Callout: String, CaseIterable {
    case note, tip, important, warning, caution

    var label: String {
      switch self {
      case .note: "备注"
      case .tip: "提示"
      case .important: "重要"
      case .warning: "警告"
      case .caution: "注意"
      }
    }

    var role: ThemeRole {
      switch self {
      case .note: .calloutNote
      case .tip: .calloutTip
      case .important: .calloutImportant
      case .warning: .calloutWarning
      case .caution: .calloutCaution
      }
    }

    var fallback: String {
      switch self {
      case .note: "#528cc7"
      case .tip: "#3f8b65"
      case .important: "#9067c4"
      case .warning: "#ac700e"
      case .caution: "#d0655b"
      }
    }

    var marker: String { "[!\(rawValue.uppercased())]" }
  }

  static func make(_ input: MarkdownInput) -> Self {
    var code: [String] = []
    let blocks = MarkdownBlock.parse(input.text, preserveBreaks: input.breaks)
    var callout: (quote: Int, kind: Callout)?
    let sections = blocks.map { block -> String in
      switch block {
      case .text(let run):
        if let quote = run.quoteID, let kind = Callout.allCases.first(where: { String(run.text.characters).hasPrefix($0.marker) }) {
          let offset = run.text.characters.index(run.text.startIndex, offsetBy: kind.marker.count)
          let body = inline(AttributedString(run.text[offset...]), smart: input.smart)
          callout = (quote, kind)
          return "<aside class='callout \(kind.rawValue)'><strong>\(kind.label)</strong><p>\(body)</p></aside>"
        }
        if callout?.quote != run.quoteID { callout = nil }
        let element: String
        switch run.kind {
        case .header(let level):
          let n = min(6, max(1, level))
          element = "<h\(n)>\(inline(run.text, smart: input.smart))</h\(n)>"
        case .codeBlock(let language):
          let value = String(run.text.characters)
          let index = code.count
          code.append(value)
          let button = input.copy ? "<a class='copy' href='codefolio-copy://snippet/\(index)'>复制</a>" : ""
          let highlighted = (language?.isEmpty == false || input.guess) && value.utf16.count <= 30_000
            ? highlight(value) : escape(value)
          element = "<div class='code'>\(button)<pre><code>\(highlighted)</code></pre></div>"
        case .thematicBreak: element = "<hr>"
        default:
          let marker = run.marker.map { escape($0) + " " } ?? ""
          element = "<p style='margin-inline-start:\(max(0, run.listIndent))em'>\(marker)\(inline(run.text, smart: input.smart))</p>"
        }
        if let callout, run.quoteID == callout.quote {
          return "<aside class='callout continuation \(callout.kind.rawValue)'>\(element)</aside>"
        }
        return run.quoted ? "<blockquote>\(element)</blockquote>" : element
      case .table(let rows):
        callout = nil
        return "<table>" + rows.map { row in
          let tag = row.isHeader ? "th" : "td"
          return "<tr>" + row.cells.map { "<\(tag)>\(inline($0, smart: input.smart))</\(tag)>" }.joined() + "</tr>"
        }.joined() + "</table>"
      }
    }.joined(separator: "\n")
    let dark = input.dark
    let css = input.css.replacingOccurrences(of: "<", with: "\\3c ")
    let interface = input.interface
    func color(_ role: ThemeRole, _ fallback: String) -> String {
      guard let value = interface.colors[role.rawValue] else { return fallback }
      return String(format: "#%06x", value & 0xffffff)
    }
    let alerts = Callout.allCases.map { kind in
      ".callout.\(kind.rawValue){--callout:\(color(kind.role, kind.fallback))}"
    }.joined()
    let overrideColors: [(ThemeRole, String, String)] = [
      (.previewBackground, "body", "background-color"), (.previewText, "body", "color"),
      (.previewLink, "a", "color"), (.previewBorder, "th,td,h1,h2,hr", "border-color"),
      (.previewCode, "pre", "background-color"), (.previewKeyword, ".keyword", "color"),
      (.previewString, ".string", "color"), (.previewNumber, ".number", "color"),
      (.previewComment, ".comment", "color"), (.previewQuote, "blockquote", "border-color")
    ]
    let overrides = overrideColors.compactMap { role, selector, property in
      interface.colors[role.rawValue] == nil ? nil : "\(selector){\(property):\(color(role, ""))}"
    }.joined()
    let html = """
      <!doctype html><html lang="zh"><head><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
      <meta name="viewport" content="width=device-width,initial-scale=1">
      <style>
      :root{color-scheme:\(dark ? "dark" : "light");--rule:\(dark ? "#38353b" : "#e3dcd2");--accent:\(dark ? "#efbb77" : "#805214");--keyword:\(dark ? "#d2a2ed" : "#80349c");--string:\(dark ? "#9ed5ae" : "#266c46");--faint:\(dark ? "#a6a1a6" : "#766f66")}
      body{margin:0;padding:16px 20px;background:\(dark ? "#17171b" : "#fcf9f5");color:\(dark ? "#ebe5dd" : "#2e2824");overflow-wrap:anywhere;font:14px/1.55 system-ui}
      h1,h2,h3{line-height:1.2;margin:.75em 0 .5em} h1:first-child,h2:first-child{margin-top:0}
      \(input.rules ? "h1,h2{border-bottom:1px solid var(--rule);padding-bottom:.3em}" : "")
      h1{font-size:25px} h2{font-size:19px} h3{font-size:16px} p{margin:.5em 0;white-space:pre-line}
      a{color:var(--accent)} blockquote{border-left:2px solid var(--rule);margin:0;padding-left:12px}
      .code{position:relative} pre{margin:.65em 0;padding:12px 52px 12px 12px;border-radius:6px;background:color-mix(in srgb,currentColor 6%,transparent);white-space:\(input.wrap ? "pre-wrap" : "pre");overflow:auto}
      code{font-family:ui-monospace,monospace} .copy{position:absolute;right:7px;top:5px;font-size:11px;padding:2px 5px;opacity:0;text-decoration:none;background:Canvas;border-radius:4px}
      .code:hover .copy,.copy:focus{opacity:1} th,td{border:1px solid var(--rule);padding:4px 8px} table{border-collapse:collapse}
      hr{border:0;border-top:1px solid var(--rule)} .comment,.operation,.punctuation{color:var(--faint)} .keyword,.generic{color:var(--keyword)} .number,.literal{color:var(--accent)} .string{color:var(--string)}
      .callout{padding:6px 12px;margin:8px 0 0;border-inline-start:3px solid var(--callout);background:color-mix(in srgb,var(--callout) 12%,transparent)}
      .callout strong{color:var(--callout)} .callout p{margin:.3em 0} .callout.continuation{margin-top:0}
      \(alerts)
      \(css)
      \(overrides)
      </style></head><body>\(sections)</body></html>
      """
    return Self(html: html, code: code)
  }

  private static func inline(_ text: AttributedString, smart: Bool) -> String {
    text.runs.map { run in
      let raw = String(text[run.range].characters)
      let isCode = run.inlinePresentationIntent?.contains(.code) == true
      var content = escape(smart && !isCode ? raw.replacingOccurrences(of: "...", with: "…")
        .replacingOccurrences(of: "---", with: "—").replacingOccurrences(of: "(c)", with: "©")
        .replacingOccurrences(of: "(tm)", with: "™") : raw)
      if isCode { content = "<code>\(content)</code>" }
      if let intent = run.inlinePresentationIntent {
        if intent.contains(.emphasized) { content = "<em>\(content)</em>" }
        if intent.contains(.stronglyEmphasized) { content = "<strong>\(content)</strong>" }
        if intent.contains(.strikethrough) { content = "<s>\(content)</s>" }
      }
      if let url = run.link, ["https", "http", "mailto", "codefolio-attachment"].contains(url.scheme ?? "") {
        content = "<a href=\"\(escape(url.absoluteString))\">\(content)</a>"
      }
      return content
    }.joined()
  }

  private static func highlight(_ text: String) -> String {
    var start = text.startIndex
    var result = ""
    for match in SourceSyntax.tokens(in: text) {
      guard let range = Range(match.range, in: text) else { continue }
      let token = String(text[range])
      result += escape(String(text[start..<range.lowerBound]))
      result += "<span class='\(match.category.rawValue)'>\(escape(token))</span>"
      start = range.upperBound
    }
    return result + escape(String(text[start...]))
  }

  private static func escape(_ value: String) -> String {
    value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
      .replacingOccurrences(of: "'", with: "&#39;")
  }
}

private struct MarkdownWebView: NSViewRepresentable {
  let document: MarkdownPage
  let open: (URL) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(open: open) }

  func makeNSView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: configuration)
    web.navigationDelegate = context.coordinator
    return web
  }

  func updateNSView(_ web: WKWebView, context: Context) {
    context.coordinator.open = open
    guard context.coordinator.document != document else { return }
    context.coordinator.document = document
    web.loadHTMLString(document.html, baseURL: nil)
  }

  @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
    var open: (URL) -> Void
    var document: MarkdownPage?
    init(open: @escaping (URL) -> Void) { self.open = open }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      guard let url = action.request.url else { decisionHandler(.cancel); return }
      if action.navigationType != .linkActivated {
        decisionHandler(url.absoluteString == "about:blank" ? .allow : .cancel)
        return
      }
      decisionHandler(.cancel)
      if url.scheme == "codefolio-copy", let index = Int(url.lastPathComponent),
         let code = document?.code, code.indices.contains(index) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code[index], forType: .string)
      } else if ["https", "http", "mailto", "codefolio-attachment"].contains(url.scheme ?? "") {
        open(url)
      }
    }
  }
}

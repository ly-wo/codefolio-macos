import Foundation
import SwiftUI

struct MarkdownSurface: View {
  let text: String
  @Environment(\.colorScheme) private var scheme
  @AppStorage("markdownHeadingDividers") private var headingDividers = true
  @AppStorage("markdownCompactPreview") private var compact = false
  @State private var blocks: [MarkdownBlock] = []
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme) }

  var body: some View {
    LazyVStack(alignment: .leading, spacing: compact ? 5 : 10) {
      ForEach(blocks.indices, id: \.self) { index in
        switch blocks[index] {
        case .text(let run): paragraph(run)
        case .table(let rows): table(rows)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .textSelection(.enabled)
    .padding(compact ? 14 : 20)
    .task(id: text) {
      do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      let source = text
      let render = Task.detached(priority: .userInitiated) { MarkdownBlock.parse(source) }
      let result = await withTaskCancellationHandler {
        await render.value
      } onCancel: {
        render.cancel()
      }
      if !Task.isCancelled { blocks = result }
    }
  }

  @ViewBuilder
  private func paragraph(_ run: MarkdownBlock.Run) -> some View {
    if run.quoted {
      row(run)
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
          Rectangle().fill(palette.line).frame(width: 2)
        }
    } else {
      row(run)
    }
  }

  private func row(_ run: MarkdownBlock.Run) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      if let marker = run.marker {
        Text(marker).foregroundStyle(palette.muted)
          .frame(minWidth: 18, alignment: .leading)
      }
      blockContent(run)
    }
    .padding(.leading, CGFloat(run.listIndent) * 14)
  }

  @ViewBuilder
  private func blockContent(_ run: MarkdownBlock.Run) -> some View {
    switch run.kind {
    case .header(let level):
      VStack(alignment: .leading, spacing: compact ? 5 : 9) {
        Text(run.text)
          .font(.system(size: headingSize(level), weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        if headingDividers && level <= 2 { Divider() }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.bottom, compact ? 2 : level <= 2 ? 12 : 4)
    case .codeBlock:
      ScrollView(.horizontal) {
        Text(run.text)
          .font(.system(.callout, design: .monospaced))
          .fixedSize(horizontal: true, vertical: false)
          .padding(10)
      }
      .background(palette.panel, in: RoundedRectangle(cornerRadius: 6))
    case .thematicBreak:
      Divider()
    default:
      Text(run.text)
    }
  }

  private func headingSize(_ level: Int) -> CGFloat {
    switch level {
    case 1: 25
    case 2: 19
    case 3: 16
    default: 14
    }
  }

  private func table(_ rows: [MarkdownBlock.TableRow]) -> some View {
    ScrollView(.horizontal) {
      Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 1) {
        ForEach(rows) { row in
          GridRow {
            ForEach(row.cells.indices, id: \.self) { index in
              Text(row.cells[index])
                .fontWeight(row.isHeader ? .semibold : .regular)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(row.isHeader ? palette.panel : palette.canvas)
            }
          }
        }
      }
      .padding(1)
      .background(palette.line)
    }
  }
}

enum MarkdownBlock: Sendable {
  case text(Run)
  case table([TableRow])

  struct Run: Sendable {
    let text: AttributedString
    var kind: PresentationIntent.Kind = .paragraph
    var quoted = false
    var quoteID: Int?
    var marker: String?
    var listIndent = 0
  }

  struct TableRow: Identifiable, Sendable {
    let id: Int
    let isHeader: Bool
    var cells: [AttributedString] = []
  }

  static func parse(_ source: String, preserveBreaks: Bool = false) -> [Self] {
    guard !Task.isCancelled else { return [] }
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
    )
    let markdown = preserveBreaks ? preservingParagraphBreaks(source) : source
    guard let document = try? AttributedString(markdown: markdown, options: options),
          !document.characters.isEmpty else {
      return source.isEmpty ? [] : [.text(Run(text: AttributedString(source)))]
    }

    var blocks: [Self] = []
    var tableID: Int?
    var rows: [TableRow] = []
    var startedItems = Set<Int>()
    for (intent, range) in document.runs[\.presentationIntent] {
      if Task.isCancelled { return [] }
      let text = AttributedString(document[range])
      let components = intent?.components ?? []
      let table = components.first { if case .table = $0.kind { true } else { false } }
      if table?.identity != tableID, !rows.isEmpty {
        blocks.append(.table(rows))
        rows.removeAll(keepingCapacity: true)
      }
      tableID = table?.identity
      if table != nil, let row = components.first(where: {
        switch $0.kind {
        case .tableHeaderRow, .tableRow: true
        default: false
        }
      }) {
        if rows.last?.id != row.identity {
          let isHeader = row.kind == .tableHeaderRow
          rows.append(TableRow(id: row.identity, isHeader: isHeader))
        }
        rows[rows.count - 1].cells.append(text)
        continue
      }

      var run = Run(text: text, kind: components.first?.kind ?? .paragraph)
      run.quoteID = components.first { $0.kind == .blockQuote }?.identity
      run.quoted = run.quoteID != nil
      if let index = components.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }),
         case .listItem(let number) = components[index].kind {
        let ancestors = components.dropFirst(index + 1)
        let ordered = ancestors.first?.kind == .orderedList
        run.marker = startedItems.insert(components[index].identity).inserted ? (ordered ? "\(number)." : "•") : ""
        run.listIndent = min(5, ancestors.dropFirst().filter { if case .listItem = $0.kind { true } else { false } }.count)
      }
      blocks.append(.text(run))
    }
    if !rows.isEmpty { blocks.append(.table(rows)) }
    return blocks
  }

  private static func preservingParagraphBreaks(_ source: String) -> String {
    let lines = source.components(separatedBy: .newlines)
    var fence: Character?
    return lines.indices.map { index in
      let line = lines[index]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if let first = trimmed.first, (first == "~" || first == Character(UnicodeScalar(96)!)),
         trimmed.prefix(while: { $0 == first }).count >= 3 {
        if fence == first { fence = nil } else if fence == nil { fence = first }
        return line
      }
      guard fence == nil, index + 1 < lines.count, !trimmed.isEmpty, !line.hasPrefix("    "),
            !trimmed.hasPrefix("#"), !trimmed.hasPrefix("|"), !trimmed.hasPrefix(">"), !line.hasSuffix("  "),
            !line.hasSuffix("\\"), let next = lines[index + 1].trimmingCharacters(in: .whitespaces).first,
            !"#|>-~*=+".contains(next), next != Character(UnicodeScalar(96)!) else { return line }
      return line + "  "
    }.joined(separator: "\n")
  }
}

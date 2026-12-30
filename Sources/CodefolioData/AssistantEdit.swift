import Foundation

/// A suggestion is tied to one revision. The model only receives prompt.source.
package struct AssistantEdit: Sendable {
  package let entry: Entry
  package let fragment: Fragment
  package let range: NSRange
  package let prompt: AssistantPrompt
  package let variantID = identifier()

  package init(entry: Entry, fragmentID: String, selection: NSRange?, action: AssistantPrompt.Action,
               instruction: String) throws {
    guard !entry.deleted, entry.kind == "snippet", let fragment = entry.fragments.first(where: { $0.id == fragmentID }) else {
      throw AssistantError("片段不可编辑。")
    }
    let text = fragment.content
    let range = selection.flatMap { $0.length > 0 ? $0 : nil } ?? NSRange(location: 0, length: text.utf16.count)
    guard let span = Range(range, in: text) else { throw AssistantError("选区已变化，请重新选择。") }
    self.entry = entry
    self.fragment = fragment
    self.range = range
    prompt = try AssistantPrompt(action: action, instruction: instruction, source: String(text[span]))
  }

  // A server acknowledgement advances only the sync version. Changes to the
  // document itself (including tags, notes and attachments) invalidate the edit.
  package static func unchanged(_ current: Entry, since saved: Entry) -> Bool {
    var expected = saved
    expected.version = current.version
    return current == expected
  }

  private func rewrite(_ result: String, in current: Entry) throws -> (index: Int, content: String) {
    guard Self.unchanged(current, since: entry), !current.deleted, prompt.action == .rewrite,
          !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          result != prompt.source, !current.fragments.contains(where: { $0.id == variantID }),
          let index = current.fragments.firstIndex(where: { $0.id == fragment.id }),
          current.fragments[index].content.utf8.elementsEqual(fragment.content.utf8) else {
      throw AssistantError("原文已更改或建议没有变化，请重新检查。")
    }
    return (index, (fragment.content as NSString).replacingCharacters(in: range, with: result))
  }

  package func replacing(_ result: String, in current: Entry) throws -> Entry {
    let change = try rewrite(result, in: current)
    var draft = current
    draft.fragments[change.index].content = change.content
    return draft
  }

  package func inserting(_ result: String, title: String, into current: Entry) throws -> Entry {
    let (index, text) = try rewrite(result, in: current)
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    var next = Fragment(title: name.isEmpty ? "改写" : String(name.prefix(80)), language: fragment.language, content: text)
    next.id = variantID
    var draft = current
    draft.fragments.insert(next, at: index + 1)
    return draft
  }

  package static func reverting(_ saved: Fragment, original: Fragment, from current: Entry) throws -> Entry {
    guard !current.deleted, current.fragments.contains(where: { $0.id == original.id }),
          let index = current.fragments.firstIndex(where: { $0 == saved }),
          current.fragments[index].content.utf8.elementsEqual(saved.content.utf8) else {
      throw AssistantError("标签页已发生变化，无法安全撤销。")
    }
    var draft = current
    if saved.id == original.id {
      draft.fragments[index].content = original.content
    } else {
      draft.fragments.remove(at: index)
    }
    return draft
  }

  package struct Line: Sendable, Equatable {
    package let mark: String
    package let text: String
  }

  package func differences(_ result: String) -> [Line] {
    let a = prompt.source.components(separatedBy: "\n")
    let b = result.components(separatedBy: "\n")
    // Avoid unbounded edit-distance work for generated or minified content.
    if a.count + b.count > 1_600 {
      return [Line(mark: "−", text: prompt.source), Line(mark: "+", text: result)]
    }
    let difference = b.difference(from: a)
    var added = Set<Int>(), removed = Set<Int>()
    for change in difference {
      switch change {
      case .insert(let i, _, _): added.insert(i)
      case .remove(let i, _, _): removed.insert(i)
      }
    }
    var lines: [Line] = []
    var i = 0, j = 0
    while i < a.count || j < b.count {
      if removed.contains(i) {
        lines.append(Line(mark: "−", text: a[i])); i += 1
      } else if added.contains(j) {
        lines.append(Line(mark: "+", text: b[j])); j += 1
      } else {
        guard i < a.count, j < b.count else { break }
        lines.append(Line(mark: " ", text: b[j])); i += 1; j += 1
      }
    }
    return lines
  }
}

package struct AssistantScope: Codable, Equatable, Sendable {
  package var active: UUID?
  package var excluded: Set<String> = []
  package init() {}

  package func permits(_ entry: Entry, ledger: Ledger) -> Bool {
    guard active != nil, !entry.deleted, entry.kind == "snippet" else { return false }
    var seen = Set<String>()
    var id = entry.folder
    while let folderID = id {
      guard seen.insert(folderID).inserted, !excluded.contains(folderID),
            let folder = ledger.entries[folderID], folder.kind == "folder", !folder.deleted else { return false }
      id = folder.folder
    }
    return true
  }
}

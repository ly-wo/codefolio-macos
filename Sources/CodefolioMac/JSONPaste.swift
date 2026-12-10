import CodefolioData
import Foundation

enum JSONPaste {
  /// Reindent only the insertion. Preserve string escapes, member order and numeric literals.
  static func formatted(_ paste: String, in document: String, replacing range: NSRange, jsonDocument: Bool) -> String? {
    let text = document as NSString
    guard range.location <= text.length, range.length <= text.length - range.location else { return nil }
    let input = paste.trimmingCharacters(in: .whitespacesAndNewlines)
    guard input.first == "{" || input.first == "[", input.utf8.count <= Ledger.maximumEntryBytes,
          (try? JSONSerialization.jsonObject(with: Data(input.utf8))) != nil else { return nil }

    let prefix = text.substring(to: range.location)
    var string = StringState()
    if jsonDocument {
      for scalar in prefix.unicodeScalars { string.consume(scalar) }
      guard !string.quoted else { return nil }
    }
    let start = prefix.lastIndex(where: \.isNewline).map { prefix.index(after: $0) } ?? prefix.startIndex
    let indent = prefix[start...].prefix { $0 == " " || $0 == "\t" }
    var output = ""
    var depth = 0
    var previous: Unicode.Scalar?

    func newline() {
      output += "\n" + indent + String(repeating: "  ", count: depth)
    }

    for scalar in input.unicodeScalars {
      if string.quoted {
        output.unicodeScalars.append(scalar)
        string.consume(scalar)
      } else {
        switch scalar {
        case " ", "\t", "\r", "\n": continue
        case "}", "]":
          depth -= 1
          if previous != "{" && previous != "[" { newline() }
        default:
          if previous == "{" || previous == "[" || previous == "," { newline() }
        }
        output.unicodeScalars.append(scalar)
        switch scalar {
        case "\"": string.consume(scalar)
        case "{", "[": depth += 1
        case ":": output += " "
        default: break
        }
      }
      previous = scalar
      guard output.utf8.count <= Ledger.maximumEntryBytes else { return nil }
    }
    return output
  }

  private struct StringState {
    var quoted = false
    private var escaped = false

    mutating func consume(_ scalar: Unicode.Scalar) {
      if escaped { escaped = false }
      else if quoted && scalar == "\\" { escaped = true }
      else if scalar == "\"" { quoted.toggle() }
    }
  }
}

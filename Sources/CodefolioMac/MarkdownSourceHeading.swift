import Foundation

/// Ranges in the editable source, including the Markdown marks that the preview consumes.
struct MarkdownSourceHeading {
  let level: Int
  let line: NSRange
  let opening: NSRange
  let closing: NSRange?

  private struct Fence {
    let delimiter: unichar
    let count: Int
  }

  private static let openingPattern = try! NSRegularExpression(pattern: #" {0,3}(#{1,6})(?=[ \t]|$)"#)
  private static let closingPattern = try! NSRegularExpression(pattern: #"[ \t]+(#+)[ \t]*$"#)

  static func scan(_ source: NSString, lineStarts: [Int]) -> [Self] {
    var headings: [Self] = []
    var fence: Fence?
    let string = source as String
    for start in lineStarts where start < source.length {
      var bodyEnd = start
      source.getLineStart(nil, end: nil, contentsEnd: &bodyEnd, for: NSRange(location: start, length: 0))
      let line = NSRange(location: start, length: bodyEnd - start)
      guard line.length > 0 else { continue }
      if let marker = fenceMarker(in: source, line: line) {
        if let current = fence {
          if marker.fence.delimiter == current.delimiter && marker.fence.count >= current.count &&
            marker.tail.trimmingCharacters(in: .whitespaces).isEmpty {
            fence = nil
          }
        } else if marker.fence.delimiter == 0x7E || !marker.tail.contains("`") {
          fence = marker.fence
        }
        continue
      }
      guard fence == nil,
            let match = openingPattern.firstMatch(in: string, options: .anchored, range: line) else {
        continue
      }
      let marks = match.range(at: 1)
      let tail = NSRange(location: NSMaxRange(marks), length: bodyEnd - NSMaxRange(marks))
      let suffix = closingPattern.firstMatch(in: string, range: tail)?.range(at: 1)
      headings.append(Self(level: marks.length, line: line, opening: marks, closing: suffix))
    }
    return headings
  }

  private static func fenceMarker(in text: NSString, line: NSRange) -> (fence: Fence, tail: String)? {
    let end = NSMaxRange(line)
    var first = line.location
    while first < end && first - line.location < 3 && text.character(at: first) == 0x20 { first += 1 }
    guard first < end else { return nil }
    let delimiter = text.character(at: first)
    guard delimiter == 0x60 || delimiter == 0x7E else { return nil }
    var after = first
    while after < end && text.character(at: after) == delimiter { after += 1 }
    guard after - first >= 3 else { return nil }
    return (Fence(delimiter: delimiter, count: after - first),
            text.substring(with: NSRange(location: after, length: end - after)))
  }
}

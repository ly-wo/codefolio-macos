import Foundation

/// A sidebar projection. Normalizing an orphan or a cycle here never edits the library.
public struct FolderOutline {
  public struct Row: Identifiable {
    public var id: String { folder.id }
    public let folder: Entry
    public let depth: Int
    public let hasChildren: Bool
    public let expanded: Bool
  }

  public static func rows(in folders: [Entry], expanded: Set<String>, filter: String,
                          sortedByTitle: Bool) -> [Row] {
    let ordered = sortedByTitle ? folders.sorted {
      let comparison = $0.title.localizedStandardCompare($1.title)
      return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
    } : folders
    let ids = Set(ordered.map(\.id))
    var parents: [String: String] = [:]
    for item in ordered {
      if let parent = item.folder, ids.contains(parent) { parents[item.id] = parent }
    }
    var checked = Set<String>()
    for folder in ordered where !checked.contains(folder.id) {
      var path = Set<String>()
      var id: String? = folder.id
      while let current = id, !checked.contains(current) {
        guard path.insert(current).inserted else { parents[current] = nil; break }
        id = parents[current]
      }
      checked.formUnion(path)
    }

    var included = Set<String>()
    if !filter.isEmpty {
      for item in ordered where item.title.localizedStandardContains(filter) {
        var id: String? = item.id
        while let current = id, included.insert(current).inserted { id = parents[current] }
      }
    }
    let children = Dictionary(grouping: ordered.filter { filter.isEmpty || included.contains($0.id) }) { parents[$0.id] }
    var pending = (children[nil] ?? []).reversed().map { ($0, 0) }
    var rows: [Row] = []
    while let (item, depth) = pending.popLast() {
      let descendants = children[item.id] ?? []
      let opened = !descendants.isEmpty && (!filter.isEmpty || expanded.contains(item.id))
      rows.append(Row(folder: item, depth: depth, hasChildren: !descendants.isEmpty, expanded: opened))
      if opened { pending.append(contentsOf: descendants.reversed().map { ($0, depth + 1) }) }
    }
    return rows
  }
}

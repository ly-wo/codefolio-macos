import Foundation

/// Read-only lists for one revision of an open library, shared by its windows and assistants.
@MainActor
public final class LibraryListing {
  private let documents: [String: Entry]
  private var lastSearch: (query: String, filter: String, results: [Entry])?

  private struct CachedRule {
    let rule: SmartGroupRule?
    let usesFolderNames: Bool

    init(_ stored: String) {
      rule = SmartGroupRule(stored: stored)
      usesFolderNames = rule?.usesFolderNames ?? false
    }
  }

  private var groupRules: [String: CachedRule] = [:]
  private var folderPaths: [String: [String]] = [:]

  public func matchesGroup(_ entry: Entry, groupID: String) -> Bool {
    guard entry.kind == "snippet", !entry.deleted,
          let group = documents[groupID], group.kind == "group", !group.deleted else { return false }
    let cached: CachedRule
    if let existing = groupRules[groupID] { cached = existing }
    else {
      cached = CachedRule(group.rule)
      groupRules[groupID] = cached
    }
    guard let rule = cached.rule else { return false }
    let names = cached.usesFolderNames ? folderNames(for: entry.folder) : []
    return rule.evaluate(entry, folderNames: names, now: .now)
  }

  private func folderNames(for id: String?) -> [String] {
    guard let id else { return [] }
    if let names = folderPaths[id] { return names }
    var names: [String] = [], seen = Set<String>(), next: String? = id
    while let current = next, seen.insert(current).inserted, let folder = documents[current], folder.kind == "folder" {
      names.append(folder.title)
      next = folder.folder
    }
    folderPaths[id] = names
    return names
  }

  init(_ documents: [String: Entry]) {
    self.documents = documents
  }

  public private(set) lazy var entries: [Entry] = documents.values.sorted { left, right in
    if left.isPinned != right.isPinned { return left.isPinned }
    if left.modified != right.modified { return left.modified > right.modified }
    return left.id < right.id
  }

  public private(set) lazy var collections = entries.filter { !$0.deleted && $0.kind != "snippet" }

  public func quickResults(for query: String, filter filterText: String) -> [Entry] {
    if let lastSearch, lastSearch.query == query, lastSearch.filter == filterText { return lastSearch.results }

    let terms = Entry.searchTerms(query)
    let filter = LibrarySearch(filterText)
    let needsFolders = filter.usesFolderFilters
    var results: [Entry] = []
    for entry in entries where entry.kind == "snippet" && !entry.deleted && entry.matches(terms: terms) {
      if filter.isActive {
        let names = needsFolders ? entry.folder.flatMap { documents[$0]?.title }.map { [$0] } ?? [] : []
        guard filter.score(entry, folderNames: names) != nil else { continue }
      }
      results.append(entry)
      if results.count == 20 { break }
    }
    lastSearch = (query, filterText, results)
    return results
  }
}

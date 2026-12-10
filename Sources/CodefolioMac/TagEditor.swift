import CodefolioData
import SwiftUI

enum TagTint: String, CaseIterable, Codable, Identifiable {
  case red, orange, yellow, green, blue, purple, pink

  var id: Self { self }

  var title: String {
    switch self {
    case .red: "红色"
    case .orange: "橙色"
    case .yellow: "黄色"
    case .green: "绿色"
    case .blue: "蓝色"
    case .purple: "紫色"
    case .pink: "粉色"
    }
  }

  var color: Color {
    switch self {
    case .red: .red
    case .orange: .orange
    case .yellow: .yellow
    case .green: .green
    case .blue: .blue
    case .purple: .purple
    case .pink: .pink
    }
  }
}

enum TagSort: String, CaseIterable, Identifiable {
  case name = "名称", usage = "使用次数", color = "颜色优先"
  var id: Self { self }
}

enum TagListDisplay: String, CaseIterable, Identifiable {
  case all = "全部标签", colored = "仅带颜色的标签", hidden = "隐藏"
  var id: Self { self }
}

struct LibraryTag: Identifiable {
  var id: String
  var name: String
  var count: Int
  var tint: TagTint?
}

@MainActor
final class TagCatalogCache {
  private weak var listing: LibraryListing?
  private var colors = Data()
  private var lastCatalog: TagCatalog?

  func catalog(for listing: LibraryListing, colors: Data) -> TagCatalog {
    if self.listing === listing, self.colors == colors, let lastCatalog { return lastCatalog }
    let tints = (try? JSONDecoder().decode([String: TagTint].self, from: colors)) ?? [:]
    let catalog = TagCatalog(entries: listing.entries, colors: tints)
    self.listing = listing
    self.colors = colors
    lastCatalog = catalog
    return catalog
  }
}

struct TagCatalog {
  private let tags: [String: LibraryTag]

  init(entries: [Entry], colors: [String: TagTint]) {
    var tags: [String: LibraryTag] = [:]
    for entry in entries where entry.kind == "snippet" && !entry.deleted {
      for name in SnippetTags.unique(entry.tags) {
        let key = SnippetTags.key(name)
        if var known = tags[key] {
          known.count += 1
          if name < known.name { known.name = name }
          tags[key] = known
        } else {
          tags[key] = LibraryTag(id: key, name: name, count: 1, tint: colors[key])
        }
      }
    }
    self.tags = tags
  }

  func tag(_ name: String) -> LibraryTag {
    let key = SnippetTags.key(name)
    return tags[key] ?? LibraryTag(id: key, name: name, count: 0, tint: nil)
  }

  func sorted(by order: TagSort) -> [LibraryTag] {
    tags.values.sorted { left, right in
      if order == .usage && left.count != right.count { return left.count > right.count }
      if order == .color && (left.tint != nil) != (right.tint != nil) { return left.tint != nil }
      let comparison = left.name.localizedStandardCompare(right.name)
      return comparison == .orderedSame ? left.id < right.id : comparison == .orderedAscending
    }
  }
}

enum TagEdit {
  case add([String])
  case remove(String)

  func apply(to tags: [String]) -> [String] {
    switch self {
    case let .add(names):
      let existing = Set(tags.map(SnippetTags.key))
      return tags + SnippetTags.unique(names).filter { !existing.contains(SnippetTags.key($0)) }
    case let .remove(key):
      return tags.filter { SnippetTags.key($0) != key }
    }
  }
}

struct TagChip: View {
  let tag: LibraryTag
  var close: (() -> Void)?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let palette = WorkspacePalette(scheme: scheme)
    HStack(spacing: 5) {
      if let tint = tag.tint {
        Circle().fill(tint.color).frame(width: 6, height: 6).accessibilityHidden(true)
      }
      Text(tag.name).lineLimit(1)
      if let close {
        Button(action: close) {
          Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
            .frame(width: 15, height: 17)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("移除标签 \(tag.name)")
      }
    }
    .font(.caption2.weight(.medium))
    .foregroundStyle(palette.ink)
    .padding(.horizontal, 6)
    .frame(height: 21)
    .background(tag.tint?.color.opacity(0.16) ?? palette.line.opacity(0.65), in: Capsule())
  }
}

struct TagEditor: View {
  let names: [String]
  let catalog: TagCatalog
  var title = "编辑标签"
  let edit: (TagEdit) -> Bool
  @Environment(\.colorScheme) private var scheme
  @FocusState private var inputFocused: Bool
  @State private var query = ""
  @State private var highlighted = 0

  private var choices: [Choice] {
    let search = SnippetTags.key(query)
    let selected = Set(names.map(SnippetTags.key))
    let matching = catalog.sorted(by: .usage)
      .filter { !selected.contains($0.id) && (search.isEmpty || $0.id.contains(search)) }
    let prefixes = matching.filter { $0.id.hasPrefix(search) }
    let other = matching.filter { !$0.id.hasPrefix(search) }
    var rows = (prefixes + other).prefix(7).map { Choice(name: $0.name, count: $0.count, creates: false) }
    let entered = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if !search.isEmpty && !selected.contains(search) && !matching.contains(where: { $0.id == search }) {
      rows.append(Choice(name: entered, count: 0, creates: true))
    }
    return rows
  }

  var body: some View {
    let palette = WorkspacePalette(scheme: scheme)
    let options = choices
    VStack(alignment: .leading, spacing: 11) {
      Text(title).font(.headline)
      if !names.isEmpty {
        ScrollView {
          TagFlow {
            ForEach(SnippetTags.unique(names), id: \.self) { name in
              TagChip(tag: catalog.tag(name), close: { _ = edit(.remove(SnippetTags.key(name))) })
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 78)
        .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 8) {
        Image(systemName: "tag").foregroundStyle(palette.muted).accessibilityHidden(true)
        TextField("查找或新建标签", text: $query)
          .textFieldStyle(.plain)
          .focused($inputFocused)
          .onSubmit { if options.indices.contains(highlighted) { apply(options[highlighted]) } }
          .onKeyPress(.downArrow) { move(1); return .handled }
          .onKeyPress(.upArrow) { move(-1); return .handled }
      }
      .padding(8)
      .background(palette.canvas, in: RoundedRectangle(cornerRadius: 7))
      .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(palette.line) }
      if !options.isEmpty {
        Text(query.isEmpty ? "常用标签" : "匹配标签").font(.caption).foregroundStyle(palette.muted)
        VStack(spacing: 2) {
          ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
            Button { apply(option) } label: {
              HStack {
                Image(systemName: option.creates ? "plus" : "tag")
                  .foregroundStyle(catalog.tag(option.name).tint?.color ?? palette.muted)
                  .accessibilityHidden(true)
                Text(option.creates ? "新建“\(option.name)”" : option.name).lineLimit(1)
                Spacer()
                if !option.creates {
                  Text(option.count.formatted()).monospacedDigit().foregroundStyle(palette.muted)
                }
              }
              .font(.callout)
              .padding(.horizontal, 7)
              .frame(height: 26)
              .background(index == highlighted ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 5))
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
    .padding(13)
    .frame(width: 300)
    .background(palette.panel)
    .task { inputFocused = true }
    .onChange(of: query) { highlighted = 0 }
    .onChange(of: options.count) { highlighted = min(highlighted, max(options.count - 1, 0)) }
  }

  private func move(_ direction: Int) {
    highlighted = min(max(highlighted + direction, 0), max(choices.count - 1, 0))
  }

  private func apply(_ option: Choice) {
    let names = option.creates
      ? option.name.split(whereSeparator: { ",、，\n".contains($0) })
        .map { catalog.tag(String($0).trimmingCharacters(in: .whitespacesAndNewlines)).name }
      : [option.name]
    if edit(.add(names)) { query = ""; highlighted = 0; inputFocused = true }
  }

  private struct Choice: Identifiable {
    let name: String
    let count: Int
    let creates: Bool
    var id: String { name }
  }
}

struct TagFlow: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrangement(width: proposal.width, subviews: subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let layout = arrangement(width: bounds.width, subviews: subviews)
    for (view, origin) in zip(subviews, layout.origins) {
      view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), anchor: .topLeading,
                 proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
  }

  private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
    let limit = width ?? .infinity
    var origins: [CGPoint] = []
    var x: CGFloat = 0
    var y: CGFloat = 0
    var lineHeight: CGFloat = 0
    var widest: CGFloat = 0
    for view in subviews {
      let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
      if x > 0 && x + size.width > limit {
        x = 0
        y += lineHeight + 4
        lineHeight = 0
      }
      origins.append(CGPoint(x: x, y: y))
      widest = max(widest, x + size.width)
      x += size.width + 4
      lineHeight = max(lineHeight, size.height)
    }
    return (CGSize(width: width ?? widest, height: y + lineHeight), origins)
  }
}

import AppKit
import CodefolioData
import SwiftUI

struct FragmentTabs: View {
  let fragments: [Fragment]
  @Binding var selection: String?
  @Binding var renaming: String?
  var change: (([Fragment]) -> Bool)?
  var openWindow: ((String) -> Void)? = nil
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @Namespace private var viewport
  @State private var hoveredTab: String?
  @State private var removing: Fragment?
  @State private var deletePresented = false
  @GestureState private var trackingDrag = false
  @State private var drag: TabDrag?
  @State private var tabFrames: [String: CGRect] = [:]
  @State private var viewportWidth: CGFloat = 0

  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }
  private let stripHeight: CGFloat = 28
  private var activeFill: Color { palette.color(.tabActiveBackground, fallback: palette.ink.opacity(scheme == .dark ? 0.085 : 0.065)) }
  private var separator: Color { palette.color(.tabDivider, fallback: palette.ink.opacity(0.10)) }
  private var edits: FragmentTabEdits? {
    change.map { FragmentTabEdits(fragments: fragments, selection: $selection, change: $0) }
  }
  private var activeID: String? {
    fragments.first(where: { $0.id == selection })?.id ?? fragments.first?.id
  }

  var body: some View {
    VStack(spacing: 0) {
      if fragments.count > 1 || renaming != nil {
        HStack(spacing: 0) {
          tabViewport
          if let edits { addButton(edits) }
        }
        .frame(height: stripHeight)
        .background(palette.color(.tabBackground, fallback: palette.canvas))
        .overlay(alignment: .bottom) { separator.frame(height: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("子片段页签")
      } else if let edits {
        // Keep the shortcut available when the single-tab strip is collapsed.
        Button(action: edits.add) { Color.clear.frame(width: 0, height: 0) }
          .buttonStyle(.plain)
          .keyboardShortcut("t")
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .onChange(of: fragments.map(\.id)) { _, ids in
      if let renaming, !ids.contains(renaming) { self.renaming = nil }
    }
    .onChange(of: change != nil) { _, editable in
      if !editable { renaming = nil }
    }
    .onChange(of: trackingDrag) { _, tracking in
      if !tracking { drag = nil }
    }
    .alert("删除此子片段？", isPresented: $deletePresented, presenting: removing) { fragment in
      Button("取消", role: .cancel) {}
      Button("删除", role: .destructive) {
        guard fragments.count > 1, let index = fragments.firstIndex(where: { $0.id == fragment.id }) else { return }
        var updated = fragments
        updated.remove(at: index)
        if change?(updated) == true && fragment.id == activeID {
          selection = updated[min(index, updated.count - 1)].id
        }
      }
    } message: { fragment in
      Text("将删除“\(fragment.label)”及其内容、备注和附件。")
    }
  }

  private var tabViewport: some View {
    GeometryReader { geometry in
      let minimum: CGFloat = fragments.count > 2 ? 128 : 0
      let width = max(minimum, geometry.size.width / CGFloat(max(1, fragments.count)))
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: 0) {
            ForEach(Array(fragments.enumerated()), id: \.element.id) { index, fragment in
              tab(fragment, at: index, width: width)
                .overlay(alignment: .trailing) {
                  if index + 1 < fragments.count, fragment.id != activeID, fragments[index + 1].id != activeID {
                    separator.frame(width: 1, height: 10).allowsHitTesting(false)
                  }
                }
                .id(fragment.id)
                .background {
                  GeometryReader { geometry in
                    Color.clear.preference(key: TabFrames.self,
                                           value: [fragment.id: geometry.frame(in: .named(viewport))])
                  }
                }
            }
          }
        }
        .coordinateSpace(name: viewport)
        .scrollIndicators(.hidden)
        .onPreferenceChange(TabFrames.self) { tabFrames = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
        .onChange(of: activeID, initial: true) {
          if drag == nil, let activeID { proxy.scrollTo(activeID) }
        }
        .onChange(of: geometry.size.width) {
          if drag == nil, let activeID { proxy.scrollTo(activeID) }
        }
        .task(id: scrollEdge) {
          guard let edge = scrollEdge else { return }
          while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let next = nextOffscreenTab(at: edge) else { return }
            proxy.scrollTo(next, anchor: edge == .left ? .leading : .trailing)
          }
        }
      }
    }
  }

  private func addButton(_ edits: FragmentTabEdits) -> some View {
    Button(action: edits.add) {
      Image(systemName: "plus")
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(palette.muted)
        .frame(width: 28, height: stripHeight)
        .background(activeFill.opacity(0.45))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .overlay(alignment: .leading) { separator.frame(width: 1).allowsHitTesting(false) }
    .help("新建子片段（⌘ T）")
    .accessibilityLabel("新建子片段")
    .keyboardShortcut("t")
  }

  @ViewBuilder
  private func tab(_ fragment: Fragment, at index: Int, width: CGFloat) -> some View {
    if renaming == fragment.id {
      InlineNameField(value: fragment.label, placeholder: fragment.language, style: .tab,
                      submit: { saveName($0, for: fragment.id) },
                      cancel: { if renaming == fragment.id { renaming = nil } })
        .padding(.horizontal, 7)
        .frame(width: width, height: stripHeight)
        .background(activeFill)
        .overlay(alignment: .bottom) { palette.accent.frame(height: 2).allowsHitTesting(false) }
    } else {
      let button = interactiveTab(fragment, width: width)
        .contextMenu {
          if let openWindow {
            Button("在新窗口中打开") { openWindow(fragment.id) }
          }
          if let edits {
            Button("重命名") { beginRename(fragment) }
            Button("复制子片段") { edits.duplicate(fragment) }
          }
          Button("复制内容") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(fragment.content, forType: .string)
          }
          if change != nil {
            Divider()
            Button("向左移动") { move(fragment, by: -1) }.disabled(index == 0)
            Button("向右移动") { move(fragment, by: 1) }.disabled(index == fragments.count - 1)
            Divider()
            Button("删除…", role: .destructive) {
              removing = fragment
              deletePresented = true
            }.disabled(fragments.count < 2)
          }
        }
        .overlay(alignment: .leading) {
          if insertion?.neighbor == fragment.id && insertion?.after == false {
            insertionMarker.offset(x: -3)
          }
        }
        .overlay(alignment: .trailing) {
          if insertion?.neighbor == fragment.id && insertion?.after == true {
            insertionMarker.offset(x: 3)
          }
        }
      if index < 9 {
        button.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
      } else {
        button
      }
    }
  }

  @ViewBuilder
  private func interactiveTab(_ fragment: Fragment, width: CGFloat) -> some View {
    let button = tabButton(fragment, width: width)
      .simultaneousGesture(TapGesture(count: 2).onEnded {
        if let openWindow { openWindow(fragment.id) }
        else if change != nil { beginRename(fragment) }
      })
    if change != nil {
      button
        .simultaneousGesture(
          DragGesture(minimumDistance: 5, coordinateSpace: .named(viewport))
            .updating($trackingDrag) { _, tracking, _ in tracking = true }
            .onChanged { value in
              guard fragments.count > 1, renaming == nil else { return }
              drag = TabDrag(id: fragment.id, x: value.location.x)
            }
            .onEnded { value in
              guard drag?.id == fragment.id else { return }
              let target = dropTarget(for: fragment.id, x: value.location.x)
              drag = nil
              if let target { reorder(fragment, at: target) }
            }
        )
    } else {
      button
    }
  }

  private func beginRename(_ fragment: Fragment) {
    guard renaming == nil else { return }
    selection = fragment.id
    renaming = fragment.id
  }

  private func saveName(_ name: String, for id: String) {
    guard renaming == id else { return }
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    renaming = nil
    guard let index = fragments.firstIndex(where: { $0.id == id }),
          fragments[index].label != title, fragments[index].title != title else { return }
    var updated = fragments
    updated[index].title = title
    _ = change?(updated)
  }

  private var insertion: TabInsertion? {
    drag.flatMap { dropTarget(for: $0.id, x: $0.x) }
  }

  private var insertionMarker: some View {
    Capsule().fill(palette.accent).frame(width: 2, height: 24)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private func dropTarget(for id: String, x: CGFloat) -> TabInsertion? {
    let otherTabs = fragments.filter { $0.id != id && tabFrames[$0.id] != nil }
    if let next = otherTabs.first(where: { x < (tabFrames[$0.id]?.midX ?? 0) }) {
      return TabInsertion(neighbor: next.id, after: false)
    }
    return otherTabs.last.map { TabInsertion(neighbor: $0.id, after: true) }
  }

  private func reorder(_ fragment: Fragment, at target: TabInsertion) {
    var updated = fragments.filter { $0.id != fragment.id }
    guard let source = fragments.first(where: { $0.id == fragment.id }),
          let neighbor = updated.firstIndex(where: { $0.id == target.neighbor }) else { return }
    updated.insert(source, at: target.after ? neighbor + 1 : neighbor)
    let selected = activeID
    guard updated != fragments, change?(updated) == true else { return }
    selection = selected
  }

  private var scrollEdge: ScrollEdge? {
    guard let drag, viewportWidth > 64 else { return nil }
    if drag.x < 24 { return .left }
    if drag.x > viewportWidth - 24 { return .right }
    return nil
  }

  private func nextOffscreenTab(at edge: ScrollEdge) -> String? {
    switch edge {
    case .left:
      fragments.last(where: { (tabFrames[$0.id]?.minX ?? 0) < -1 })?.id
    case .right:
      fragments.first(where: { (tabFrames[$0.id]?.maxX ?? 0) > viewportWidth + 1 })?.id
    }
  }

  private struct TabDrag {
    let id: String
    let x: CGFloat
  }

  private struct TabInsertion {
    let neighbor: String
    let after: Bool
  }

  private enum ScrollEdge { case left, right }

  private struct TabFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
      value.merge(nextValue()) { _, next in next }
    }
  }

  private func tabButton(_ fragment: Fragment, width: CGFloat) -> some View {
    let isActive = fragment.id == activeID
    let hovered = hoveredTab == fragment.id
    let foreground = isActive ? palette.color(.tabActiveTitle, fallback: palette.ink)
      : hovered ? palette.color(.tabHoverTitle, fallback: palette.color(.tabTitle, fallback: palette.muted))
      : palette.color(.tabTitle, fallback: palette.muted)
    let background = isActive ? activeFill : hovered ? palette.color(.tabHoverBackground, fallback: .clear) : .clear
    return Button {
      if drag == nil { selection = fragment.id }
    } label: {
      Text(fragment.label)
        .font(.system(size: 11, weight: isActive ? .medium : .regular))
        .lineLimit(1)
        .padding(.horizontal, 9)
        .frame(width: width, height: stripHeight)
        .foregroundStyle(foreground)
        .background(background)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { over in
      if over { hoveredTab = fragment.id }
      else if hoveredTab == fragment.id { hoveredTab = nil }
    }
    .opacity(drag?.id == fragment.id ? 0.5 : 1)
    .help(openWindow == nil ? fragment.label : fragment.label + " · 双击在新窗口中打开")
    .accessibilityAddTraits(isActive ? .isSelected : [])
  }

  private func move(_ fragment: Fragment, by offset: Int) {
    guard let index = fragments.firstIndex(where: { $0.id == fragment.id }),
          fragments.indices.contains(index + offset) else { return }
    var updated = fragments
    updated.swapAt(index, index + offset)
    if change?(updated) == true { selection = activeID }
  }
}

struct SingleFragmentMenu: View {
  let fragments: [Fragment]
  @Binding var selection: String?
  @Binding var renaming: String?
  var change: (([Fragment]) -> Bool)?

  var body: some View {
    if fragments.count < 2, renaming == nil, let change {
      let edits = FragmentTabEdits(fragments: fragments, selection: $selection, change: change)
      Button("新建子片段", action: edits.add)
      if let fragment = fragments.first {
        Button("重命名子片段") {
          selection = fragment.id
          renaming = fragment.id
        }
        Button("复制子片段") { edits.duplicate(fragment) }
      }
      Divider()
    }
  }
}

private struct FragmentTabEdits {
  let fragments: [Fragment]
  @Binding var selection: String?
  let change: ([Fragment]) -> Bool

  func add() {
    let fragment = Fragment()
    if change(fragments + [fragment]) { selection = fragment.id }
  }

  func duplicate(_ fragment: Fragment) {
    guard let index = fragments.firstIndex(where: { $0.id == fragment.id }) else { return }
    var copy = fragments[index]
    copy.id = identifier()
    copy.title = "\(copy.label) 副本"
    var updated = fragments
    updated.insert(copy, at: index + 1)
    if change(updated) { selection = copy.id }
  }
}

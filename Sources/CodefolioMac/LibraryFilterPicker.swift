import CodefolioData
import SwiftUI

struct LibraryFilterChoice: Identifiable {
  let kind: LibrarySearch.FilterKind
  let value: String
  var id: String { LibrarySearch.filterToken(kind, value: value) }
}

struct LibraryFilterPicker: View {
  let choices: [LibraryFilterChoice]
  let insert: (LibraryFilterChoice) -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool
  @State private var text = ""
  @State private var highlighted = 0

  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme) }
  private var matches: [LibraryFilterChoice] {
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return choices.filter { query.isEmpty || $0.value.localizedCaseInsensitiveContains(query) }
  }

  var body: some View {
    let visible = matches
    VStack(alignment: .leading, spacing: 9) {
      Text("插入过滤条件").font(.headline)
      TextField("搜索文件夹、标签或语言", text: $text)
        .textFieldStyle(.roundedBorder)
        .focused($focused)
        .onSubmit { if visible.indices.contains(highlighted) { insert(visible[highlighted]) } }
        .onKeyPress(.upArrow) {
          highlighted = max(highlighted - 1, 0)
          return .handled
        }
        .onKeyPress(.downArrow) {
          highlighted = min(highlighted + 1, max(visible.count - 1, 0))
          return .handled
        }
        .onKeyPress(.escape) { dismiss(); return .handled }
      if visible.isEmpty {
        Text("无匹配条件")
          .font(.callout).foregroundStyle(palette.muted)
          .frame(maxWidth: .infinity, minHeight: 50)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
              ForEach(Array(visible.enumerated()), id: \.element.id) { index, choice in
                if index == 0 || visible[index - 1].kind != choice.kind {
                  Text(title(choice.kind)).font(.caption.weight(.medium))
                    .foregroundStyle(palette.muted).padding(.top, 4)
                }
                Button { insert(choice) } label: {
                  Label(choice.value, systemImage: symbol(choice.kind))
                    .font(.callout)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .background(index == highlighted ? palette.selection : .clear,
                                in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id(choice.id)
              }
            }.padding(.trailing, 3)
          }
          .frame(height: 220)
          .onChange(of: highlighted) {
            if visible.indices.contains(highlighted) { proxy.scrollTo(visible[highlighted].id) }
          }
        }
      }
    }
    .padding(12)
    .frame(width: 266)
    .background(palette.panel)
    .task { focused = true }
    .onChange(of: text) { highlighted = 0 }
  }

  private func title(_ kind: LibrarySearch.FilterKind) -> String {
    switch kind {
    case .folder: "文件夹"
    case .tag: "标签"
    case .language: "语言"
    }
  }

  private func symbol(_ kind: LibrarySearch.FilterKind) -> String {
    switch kind {
    case .folder: "folder"
    case .tag: "tag"
    case .language: "chevron.left.forwardslash.chevron.right"
    }
  }
}

struct LibrarySearchHelp: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      Text("搜索语法").font(.headline)
      LabeledContent("过滤条件", value: #"in:tag:"HTTP" in:language:"Swift""#)
      LabeledContent("连续短语", value: #""health check""#)
      Text("模糊搜索开启时，关键词可以匹配词的一部分。关闭后按整词匹配，可用以下语法。")
        .foregroundStyle(.secondary)
      LabeledContent("组合条件", value: "(foo OR bar) NOT baz")
      LabeledContent("匹配词的一部分", value: "foo*   *bar   *baz*")
      HStack {
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(18).frame(width: 435)
  }
}

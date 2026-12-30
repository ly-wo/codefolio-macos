import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CodefolioData

private enum Destination: Hashable {
  case all, starred, trash, conflicts, collection(String), tag(String)
}

private let snippetTagDragType = UTType(exportedAs: "app.codefolio.snippet-identifiers", conformingTo: .data)

private enum TagManagement: Identifiable {
  case rename(LibraryTag)
  case delete(LibraryTag)

  var id: String {
    switch self {
    case let .rename(tag): "rename-\(tag.id)"
    case let .delete(tag): "delete-\(tag.id)"
    }
  }
}

extension LibraryModel {
  var collections: [Entry] { listing.collections }
}

struct LibraryWorkspace: View {
  @ObservedObject var model: LibraryModel
  @ObservedObject var navigation: WorkspaceNavigation
  let commandRouter: LibraryCommandRouter
  let openQuick: () -> Void
  var snippetID: String? = nil
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @Environment(\.workspaceThemeOverrides) private var rawThemeOverrides
  @Environment(\.controlActiveState) private var windowActivity
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @State private var columns = NavigationSplitViewVisibility.all
  @AppStorage("showLibrarySidebar") private var showLibrarySidebar = true
  @AppStorage("defaultSnippetLanguage") private var defaultSnippetLanguage = "Plain text"
  @AppStorage("disabledLanguages") private var disabledLanguages = Data()
  private var sidebarVisible: Bool { columns != .doubleColumn }
  @AppStorage("snippetSortByTitle") private var sortByTitle = false
  @AppStorage("snippetListCompact") private var compactList = false
  @AppStorage("snippetListIncludesSubfolders") private var includeSubfolders = true
  @AppStorage("snippetEditingLocks") private var lockedSnippetData = Data()
  @AppStorage("snippetGistLinks") private var gistLinkData = Data()
  @State private var publishingGist: GistPublication?
  @AppStorage("librarySearchCurrentCategory") private var currentCategoryOnly = false
  @AppStorage("librarySearchIgnoreCase") private var ignoreCase = true
  @AppStorage("librarySearchFuzzy") private var fuzzy = true
  @AppStorage("librarySearchRelevance") private var sortByRelevance = true
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }
  private var usesWindowTint: Bool {
    !reduceTransparency && palette.interface.option(.wallpaper, fallback: false)
  }
  private var sidebarIconColor: Bool { palette.interface.option(.accentIcons, fallback: accentSidebarIcons) }
  @AppStorage("tagColors") private var tagColorsData = Data()
  @AppStorage("tagSort") private var tagSort = TagSort.name
  @AppStorage("autoSortCollections") private var autoSortCollections = true
  @AppStorage("showSnippetListPreview") private var showListPreview = false
  @AppStorage("snippetListPreview") private var listPreview = SnippetListPreview.note
  @AppStorage("showSnippetListTags") private var showListTags = true
  @AppStorage("showSnippetListCategory") private var showListCategory = true
  @AppStorage("snippetListCategory") private var listCategory = SnippetListCategory.folder
  @AppStorage("translucentSidebar") private var translucentSidebar = true
  @AppStorage("accentSidebarIcons") private var accentSidebarIcons = false
  @AppStorage("languageDetection") private var languageDetection = LanguageDetection.unlessFolder
  @AppStorage("folderDefaultLanguages") private var folderLanguageData = Data()
  private var folderLanguages: [String: String] {
    (try? JSONDecoder().decode([String: String].self, from: folderLanguageData)) ?? [:]
  }
  @AppStorage("tagListDisplay") private var tagListDisplay = TagListDisplay.all
  private var tagColors: [String: TagTint] {
    (try? JSONDecoder().decode([String: TagTint].self, from: tagColorsData)) ?? [:]
  }
  @State private var catalogCache = TagCatalogCache()
  private var tagCatalog: TagCatalog { catalogCache.catalog(for: model.listing, colors: tagColorsData) }
  @State private var tagManagement: TagManagement?
  @State private var tagName = ""
  @State private var listTagEditor: String?
  @State private var listTagTargets = Set<String>()
  @State private var dropTag: String?
  @State private var scope: Destination? = .all
  @State private var selection = Set<String>()
  @State private var heldResults: [Entry]?
  @State private var focusedEntryID: String?
  @State private var selectedFragmentID: String?
  @State private var pendingContent: [String: [String: PendingFragmentContent]] = [:]
  @State private var revealNewSnippetID: String?
  @State private var sidebarFilter = ""
  @State private var search = ""
  @FocusState private var searchFocused: Bool
  @State private var showSearchFilters = false
  @State private var showSearchHelp = false
  @State private var pendingImport: LibraryBackup?
  @State private var loadingBackup = false
  @State private var exportingBackup = false
  @State private var showNewFolder = false
  @State private var smartGroupDraft: SmartGroupDraft?
  @AppStorage("expandedLibraryFolderIDs") private var expandedFolderData = Data()
  @State private var collectionName = ""
  @State private var collectionParent: String?
  @State private var status = ""
  @State private var trashedEntries = Set<String>()

  private var lockedSnippets: Set<String> {
    (try? JSONDecoder().decode(Set<String>.self, from: lockedSnippetData)) ?? []
  }

  private var gistLinks: [String: GistReference] {
    (try? JSONDecoder().decode([String: GistReference].self, from: gistLinkData)) ?? [:]
  }

  private func results(for query: LibrarySearch, in destination: Destination) -> [Entry] {
    if !sortByTitle && (!query.isActive || !sortByRelevance) {
      return model.entries.filter { entry in
        guard entry.kind == "snippet", belongs(entry, to: destination) else { return false }
        return !query.isActive || query.score(entry, folderNames: query.usesFolderFilters ? folderSearchNames(entry.folder) : []) != nil
      }
    }
    return model.entries.compactMap { entry -> (entry: Entry, score: Int)? in
      guard entry.kind == "snippet", belongs(entry, to: destination),
            let score = query.score(entry, folderNames: query.usesFolderFilters ? folderSearchNames(entry.folder) : []) else {
        return nil
      }
      return (entry, score)
    }.sorted { lhs, rhs in
      let left = lhs.entry
      let right = rhs.entry
      if query.isActive && sortByRelevance && lhs.score != rhs.score { return lhs.score > rhs.score }
      if left.isPinned != right.isPinned { return left.isPinned }
      if sortByTitle {
        let order = left.title.localizedStandardCompare(right.title)
        if order != .orderedSame { return order == .orderedAscending }
      }
      if left.modified != right.modified { return left.modified > right.modified }
      return left.id < right.id
    }.map(\.entry)
  }

  private func belongs(_ entry: Entry, to destination: Destination) -> Bool {
    switch destination {
    case .all: return !entry.deleted
    case .starred: return entry.starred && !entry.deleted
    case .trash: return entry.deleted
    case .conflicts: return entry.conflictOf != nil && !entry.deleted
    case let .tag(key): return !entry.deleted && entry.tags.contains { SnippetTags.key($0) == key }
    case let .collection(id):
      guard let collection = model.ledger.entries[id], !collection.deleted, !entry.deleted else { return false }
      if collection.kind == "group" { return model.listing.matchesGroup(entry, groupID: id) }
      return includeSubfolders ? folderLineage(entry.folder).contains { $0.id == id } : entry.folder == id
    }
  }

  private func folderLineage(_ first: String?) -> [Entry] {
    var id = first
    var visited = Set<String>()
    var lineage: [Entry] = []
    while let key = id, visited.insert(key).inserted,
          let folder = model.ledger.entries[key], folder.kind == "folder" {
      lineage.append(folder)
      id = folder.folder
    }
    return lineage.reversed()
  }

  private func folderSearchNames(_ id: String?) -> [String] {
    let lineage = folderLineage(id).map(\.title)
    return lineage + lineage.indices.map { lineage[...$0].joined(separator: " / ") }
  }

  var body: some View {
    let query = LibrarySearch(search, field: .content, ignoreCase: ignoreCase, fuzzy: fuzzy)
    let destination = query.isActive && !currentCategoryOnly ? .all : scope ?? .all
    let current = snippetID == nil ? results(for: query, in: destination) : []
    let catalog = tagCatalog
    let selected = current.first(where: { $0.id == focusedEntryID && selection.contains($0.id) })
      ?? current.first(where: { selection.contains($0.id) })
    return libraryDialogs(Group {
      if let snippetID {
        reader(model.ledger.entries[snippetID], catalog: catalog)
          .navigationTitle((model.ledger.entries[snippetID]?.title ?? "片段") + " — Codefolio")
          .onChange(of: navigation.detachedFragments[snippetID], initial: true) { _, target in
            guard let target else { return }
            navigation.detachedFragments[snippetID] = nil
            if model.ledger.entries[snippetID]?.fragments.contains(where: { $0.id == target }) == true {
              selectedFragmentID = target
            }
          }
      } else {
        library(selected: selected, current: current, catalog: catalog, destination: destination, searching: query.isActive)
      }
    }
    .ignoresSafeArea(.container, edges: .top)
    .tint(palette.accent)
    .foregroundStyle(palette.ink)
    .background {
      if usesWindowTint { WorkspaceBackdrop().ignoresSafeArea().accessibilityHidden(true) }
    }
    .background(LibraryWindowChrome(router: commandRouter, actions: LibraryCommandActions(
      newSnippet: { createSnippet() },
      focusSearch: { searchFocused = true },
      insertSearchFilter: { showSearchFilters = true },
      toggleSidebar: toggleSidebar))
      .allowsHitTesting(false)
      .accessibilityHidden(true))
    .overlay(alignment: .bottomTrailing) {
      let deleted = trashedEntries.filter { model.ledger.entries[$0]?.deleted == true }
      if !deleted.isEmpty {
        HStack {
          Label(deleted.count == 1 ? "已移至回收站" : "已移至回收站：\(deleted.count) 个片段", systemImage: "trash")
            .font(.callout)
          Button("撤销") {
            if model.updateSnippets(in: deleted, change: { $0.deleted = false }) { trashedEntries = [] }
          }
          Button { trashedEntries = [] } label: { Image(systemName: "xmark").font(.caption) }
            .buttonStyle(.plain).accessibilityLabel("关闭提示")
        }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding()
      } else if !status.isEmpty {
        HStack(spacing: 10) {
          Text(status).font(.callout)
          Button { status = "" } label: { Image(systemName: "xmark").font(.caption) }
            .buttonStyle(.plain).accessibilityLabel("关闭提示")
        }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding()
      }
    }
    .onChange(of: navigation.entryID, initial: true) {
      guard snippetID == nil, let id = navigation.entryID, let matching = model.ledger.entries[id] else { return }
      scope = matching.deleted ? .trash : .all
      search = ""
      selection = [id]
      focusedEntryID = id
      navigation.entryID = nil
    }
    .onChange(of: navigation.tagID, initial: true) {
      guard snippetID == nil, let tag = navigation.tagID else { return }
      scope = .tag(tag)
      search = ""
      navigation.tagID = nil
    }
    .onChange(of: showLibrarySidebar, initial: true) {
      columns = showLibrarySidebar ? .all : .doubleColumn
    }
    .onChange(of: current.map(\.id), initial: true) { _, ids in
      let visible = selection.intersection(ids)
      selection = visible.isEmpty ? Set(ids.prefix(1)) : visible
    }
    .onChange(of: catalog.sorted(by: .name).map(\.id)) { _, tagIDs in
      if case let .tag(key) = scope, !tagIDs.contains(key) { scope = .all }
    }
    .onChange(of: selection) {
      if focusedEntryID.map(selection.contains) != true {
        focusedEntryID = current.first(where: { selection.contains($0.id) })?.id
      }
    }
    .sheet(isPresented: $showSearchHelp) { LibrarySearchHelp() }
    .sheet(item: $publishingGist) { publication in
      GistPublicationSheet(publication: publication) { reference in
        setGist(reference, for: publication.entry.id)
      }
    }
    .sheet(item: $tagManagement) { action in
      tagManagementSheet(action, catalog: catalog)
    }
    )
  }

  private func library(selected: Entry?, current: [Entry], catalog: TagCatalog,
                       destination: Destination, searching: Bool) -> some View {
    NavigationSplitView(columnVisibility: $columns) {
      VStack(spacing: 0) {
        LibraryWindowDragArea()
          .frame(height: libraryHeaderHeight)
          .accessibilityHidden(true)
        sidebar(catalog)
          .clipped()
      }
      .background {
        let background = palette.color(.sidebarBackground, fallback: palette.canvas)
        if palette.interface.option(.translucentSidebar, fallback: translucentSidebar) && !reduceTransparency {
          Rectangle().fill(.regularMaterial).overlay { background.opacity(0.60) }
        } else { background.opacity(usesWindowTint ? 0.88 : 1) }
      }
      .ignoresSafeArea(.container, edges: .top)
      .toolbar(removing: .sidebarToggle)
      .navigationSplitViewColumnWidth(min: 185, ideal: 195)
    } content: {
      VStack(spacing: 0) {
        searchHeader(catalog: catalog, results: current, destination: destination, searching: searching)
        Divider()
        resultList(current, catalog: catalog, searching: searching)
          .clipped()
      }
      .background(palette.color(.listBackground, fallback: palette.panel).opacity(usesWindowTint ? 0.88 : 1))
      .ignoresSafeArea(.container, edges: .top)
      .navigationSplitViewColumnWidth(min: 220, ideal: 232)
    } detail: {
      reader(selected, catalog: catalog)
    }
  }

  @ViewBuilder
  private func reader(_ selected: Entry?, catalog: TagCatalog) -> some View {
    Group {
        if let entry = selected, entry.kind == "snippet" {
          SnippetReader(
            model: model, entry: entry,
            folderName: entry.folder.flatMap { model.ledger.entries[$0]?.title },
            conflictOriginal: entry.conflictOf.flatMap { model.ledger.entries[$0] },
            tagCatalog: catalog,
            locked: lockedSnippets.contains(entry.id),
            detached: snippetID != nil,
            selectedFragment: $selectedFragmentID,
            openFragmentWindow: snippetID == nil ? { openDetached(entry, fragmentID: $0) } : nil,
            changeLanguage: { fragmentID, name in
              guard !lockedSnippets.contains(entry.id), let current = model.ledger.entries[entry.id],
                    !current.deleted, current.fragments.contains(where: { $0.id == fragmentID }) else { return }
              setLanguage(name, for: [entry.id], fragmentID: fragmentID)
            },
            showLanguages: {
              navigation.settingsPage = "languages"
              openSettings()
            },
            editTags: { change in model.updateTags(in: [entry.id], change: change.apply) },
            showTag: showTag,
            rename: { name in
              guard var current = model.ledger.entries[entry.id],
                    !current.deleted, !lockedSnippets.contains(entry.id), current.title != name else { return }
              current.title = name
              model.save(current)
            },
            update: { draft in
              var updated = draft
              if let current = model.ledger.entries[entry.id] {
                for index in updated.fragments.indices {
                  let fragment = updated.fragments[index]
                  if let previous = entry.fragments.first(where: { $0.id == fragment.id }),
                     let latest = current.fragments.first(where: { $0.id == fragment.id }),
                     fragment.content == previous.content {
                    updated.fragments[index].content = latest.content
                  }
                }
              }
              let success = model.save(updated)
              if success && draft.deleted && !entry.deleted { trashedEntries = [draft.id] }
              return success
            },
            updateNote: { fragmentID, original, text in
              saveNote(text, replacing: original, in: entry.id, fragmentID: fragmentID)
            },
            pendingContent: pendingContent[entry.id] ?? [:],
            updateContent: { fragmentID, original, text in
              saveContent(text, replacing: original, in: entry.id, fragmentID: fragmentID)
            },
            addAttachments: { fragmentID, attachments in
              guard !lockedSnippets.contains(entry.id),
                    var current = model.ledger.entries[entry.id] else { throw AttachmentImportError.unavailable }
              try current.appendAttachments(attachments, to: fragmentID)
              guard model.save(current) else { throw AttachmentImportError.saveFailed(model.error) }
            },
            editAttachment: { fragmentID, target, change in
              guard !lockedSnippets.contains(entry.id), var current = model.ledger.entries[entry.id], !current.deleted,
                    let index = current.fragments.firstIndex(where: { $0.id == fragmentID }) else {
                throw AttachmentImportError.unavailable
              }
              try change.apply(to: &current.fragments[index], target: target)
              guard model.save(current) else {
                let message = model.error
                model.error = nil
                throw AttachmentImportError.saveFailed(message)
              }
            },
            togglePin: {
              model.updateSnippets(in: [entry.id]) { if !$0.deleted { $0.pinned = !$0.isPinned } }
            })
          .id(entry.id)
        } else {
          VStack(spacing: 0) {
            LibraryWindowDragArea()
              .frame(height: libraryHeaderHeight)
              .accessibilityHidden(true)
            Divider()
            ContentUnavailableView("选择片段", systemImage: "chevron.left.forwardslash.chevron.right")
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
          .background(palette.canvas)
        }
      }
    .ignoresSafeArea(.container, edges: .top)
  }

  private func saveNote(_ text: String, replacing original: String, in entryID: String, fragmentID: String) -> Bool {
    guard !lockedSnippets.contains(entryID),
          var entry = model.ledger.entries[entryID], !entry.deleted,
          let index = entry.fragments.firstIndex(where: { $0.id == fragmentID }) else {
      model.error = "当前子片段不可编辑。"
      return false
    }
    let saved = entry.fragments[index].note
    if saved == text { return true }
    guard saved == original else {
      model.error = "这条备注已在别处更新。请按 Esc 退出后查看最新内容。"
      return false
    }
    entry.fragments[index].note = text
    return model.save(entry)
  }

  private func saveContent(_ text: String, replacing original: String, in entryID: String, fragmentID: String) -> Bool {
    guard !lockedSnippets.contains(entryID),
          var entry = model.ledger.entries[entryID], !entry.deleted,
          let index = entry.fragments.firstIndex(where: { $0.id == fragmentID }) else {
      pendingContent[entryID, default: [:]][fragmentID] = PendingFragmentContent(original: original, text: text)
      model.error = "当前子片段不可编辑。"
      return false
    }
    let current = entry.fragments[index].content
    let concurrent = current != original && current != text
    entry.fragments[index].content = text
    let preferred = entry.folder.flatMap { folderLanguages[$0] }
    if current.isEmpty, entry.fragments[index].language == defaultSnippetLanguage || entry.fragments[index].language == preferred {
      entry.fragments[index].language = languageDetection.resolve(text, folder: preferred,
        fallback: defaultSnippetLanguage, available: availableLanguages(disabledLanguages))
    }
    guard current == text || model.save(entry, keepAsConflict: concurrent) else {
      pendingContent[entryID, default: [:]][fragmentID] = PendingFragmentContent(original: original, text: text)
      return false
    }
    pendingContent[entryID]?[fragmentID] = nil
    if concurrent { model.error = "该子片段已在别处更新。本次编辑已保存到「冲突副本」。" }
    return true
  }

  private func showTag(_ tag: String) {
    if snippetID == nil {
      scope = .tag(tag)
      search = ""
    } else {
      navigation.tagID = tag
      presentLibrary(using: openWindow)
    }
  }

  private func libraryDialogs<Content: View>(_ content: Content) -> some View {
    content
    .sheet(isPresented: $showNewFolder) {
      VStack(alignment: .leading, spacing: 14) {
        Text("新建文件夹").font(.title2.weight(.semibold))
        TextField("名称", text: $collectionName)
        Picker("上级文件夹", selection: $collectionParent) {
          Text("顶层").tag(String?.none)
          ForEach(model.collections.filter { $0.kind == "folder" }) { folder in
            Text(folderLineage(folder.id).map(\.title).joined(separator: " / ")).tag(Optional(folder.id))
          }
        }
        HStack {
          Spacer()
          Button("取消") { showNewFolder = false }.keyboardShortcut(.cancelAction)
          Button("保存") {
            let entry = Entry(title: collectionName.trimmingCharacters(in: .whitespacesAndNewlines),
                              kind: "folder", folder: collectionParent, fragments: [])
            if model.save(entry) {
              setExpandedFolders(expandedFolders.union(folderLineage(collectionParent).map(\.id)))
              sidebarFilter = ""
              search = ""
              scope = .collection(entry.id)
              showNewFolder = false
            }
          }.keyboardShortcut(.defaultAction).disabled(collectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }.padding(22).frame(width: 380)
    }
    .sheet(item: $smartGroupDraft) { draft in
      SmartGroupEditor(draft: draft) { name, rule in
        if let original = draft.original, model.ledger.entries[original.id] != original {
          model.error = "智能群组已更改，请重新打开后编辑。"
          return false
        }
        var group = draft.original ?? Entry(title: name, kind: "group", fragments: [])
        group.title = name
        if draft.original == nil || rule != draft.rule {
          do { group.rule = try rule.stored() }
          catch { model.error = error.localizedDescription; return false }
        }
        guard model.save(group) else { return false }
        sidebarFilter = ""
        search = ""
        scope = .collection(group.id)
        return true
      }
    }
    .onChange(of: navigation.openBackupURL, initial: true) {
      guard snippetID == nil, let url = navigation.openBackupURL else { return }
      navigation.openBackupURL = nil
      importBackupFile(url)
    }
    .sheet(isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } })) {
      if let backup = pendingImport {
        VStack(alignment: .leading, spacing: 10) {
          Text("导入资料库备份").font(.headline)
          BackupInspector(backup: backup).frame(minHeight: 295)
          HStack {
            Text("含 \(backup.attachmentCount) 个附件。将添加 \(model.ledger.previewBackup(backup)) 个新条目。")
              .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("取消") { pendingImport = nil }.keyboardShortcut(.cancelAction)
            Button("导入") {
              run { status = "已导入 \(try model.importBackup(backup)) 个条目，同 ID 的条目已保留。" }
              pendingImport = nil
            }.keyboardShortcut(.defaultAction).disabled(model.ledger.previewBackup(backup) == 0)
          }
        }.padding(18).frame(width: 665, height: 420)
      }
    }
    .alert("Codefolio", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
      Button("知道了") { model.error = nil }
    } message: { Text(model.error ?? "") }
  }

  private func sidebar(_ catalog: TagCatalog) -> some View {
    let term = sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines)
    func matches(_ title: String) -> Bool {
      term.isEmpty || title.localizedStandardContains(term)
    }
    let libraryScopes: [(title: String, symbol: String, destination: Destination)] = [
      ("全部片段", "tray", .all),
      ("收藏", "star", .starred),
      ("冲突副本", "arrow.triangle.branch", .conflicts),
      ("回收站", "trash", .trash),
    ]
    let visibleScopes = libraryScopes.filter { matches($0.title) }
    let collections = model.collections
    let folders = FolderOutline.rows(in: collections.filter { $0.kind == "folder" },
                                    expanded: expandedFolders, filter: term, sortedByTitle: autoSortCollections)
    let visibleGroups = collections.filter { $0.kind == "group" && matches($0.title) }
    let groups = autoSortCollections ? visibleGroups.sorted {
      $0.title.localizedStandardCompare($1.title) == .orderedAscending
    } : visibleGroups
    let tags = catalog.sorted(by: tagSort).filter { matches($0.name) }
    return List {
      if !visibleScopes.isEmpty {
        Section {
          ForEach(visibleScopes, id: \.destination) { item in
            let row = scopeRow(item.title, symbol: item.symbol, destination: item.destination)
            if item.destination == .all { row.contextMenu { addActions(parent: nil) } }
            else { row }
          }
        } header: {
          sidebarSectionHeader("资料库")
        }
      }
      if term.isEmpty || !folders.isEmpty {
        Section {
          ForEach(folders) { row in folderRow(row, filtering: !term.isEmpty) }
        } header: {
          sidebarSectionHeader("文件夹")
            .contextMenu { newCollectionActions(parent: nil) }
        }
      }
      if term.isEmpty || !groups.isEmpty {
        Section {
          ForEach(groups) { item in
            scopeRow(item.title, symbol: "folder.badge.gearshape", destination: .collection(item.id))
              .contextMenu {
                Button("编辑智能群组…") { editGroup(item) }
                Divider()
                addActions(parent: nil)
              }
          }
        } header: {
          sidebarSectionHeader("智能群组")
            .contextMenu { newCollectionActions(parent: nil) }
        }
      }
      if !tags.isEmpty {
        Section {
          ForEach(tags) { tagRow($0) }
        } header: {
          sidebarSectionHeader("标签")
        }
      }
      if !term.isEmpty && visibleScopes.isEmpty && folders.isEmpty && groups.isEmpty && tags.isEmpty {
        Text("无匹配项目")
          .font(.caption)
          .foregroundStyle(palette.muted)
      }
    }
    .listStyle(.sidebar)
    .environment(\.defaultMinListRowHeight, 28)
    .scrollContentBackground(.hidden)
    .contextMenu { addActions(parent: selectedFolder) }
    .safeAreaInset(edge: .bottom, spacing: 0) { sidebarFooter }
  }

  private func sidebarSectionHeader(_ title: String) -> some View {
    Text(title)
      .font(.caption2.weight(.medium))
      .foregroundStyle(palette.muted)
      .textCase(nil)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
  }

  private func tagRow(_ tag: LibraryTag) -> some View {
    scopeRow(tag.name, symbol: "tag", destination: .tag(tag.id), count: tag.count,
             color: tag.tint?.color, targeting: dropTag == tag.id)
      .onDrop(of: [snippetTagDragType], isTargeted: Binding(get: { dropTag == tag.id }, set: { targeting in
        if targeting { dropTag = tag.id }
        else if dropTag == tag.id { dropTag = nil }
      })) { providers in
        let type = snippetTagDragType.identifier
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type) }) else {
          return false
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
          guard let data, let ids = try? JSONDecoder().decode([String].self, from: data) else { return }
          Task { @MainActor in
            let change = TagEdit.add([tag.name])
            model.updateTags(in: Set(ids), change: change.apply)
          }
        }
        return true
      }
      .contextMenu {
        Button("重命名…") {
          tagName = tag.name
          tagManagement = .rename(tag)
        }
        Menu("标签颜色") {
          ForEach(TagTint.allCases) { tint in
            Button {
              setTagColor(tag.tint == tint ? nil : tint, key: tag.id)
            } label: {
              Label(tint.title, systemImage: tag.tint == tint ? "checkmark" : "circle.fill")
                .foregroundStyle(tint.color)
            }
          }
          Button("清除颜色") { setTagColor(nil, key: tag.id) }.disabled(tag.tint == nil)
        }
        Menu("标签排序") {
          Picker("标签排序", selection: $tagSort) {
            ForEach(TagSort.allCases) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.inline)
        }
        Divider()
        Button("删除标签…", role: .destructive) { tagManagement = .delete(tag) }
      }
  }

  private func tagManagementSheet(_ mode: TagManagement, catalog: TagCatalog) -> some View {
    VStack(alignment: .leading, spacing: 13) {
      switch mode {
      case let .rename(tag):
        Text("重命名标签").font(.headline)
        TextField("标签名称", text: $tagName)
        let name = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = catalog.tag(name)
        if existing.count > 0 && existing.id != tag.id {
          Text("会合并到现有标签“\(existing.name)”。").font(.caption).foregroundStyle(palette.muted)
        }
        HStack {
          Spacer()
          Button("取消") { tagManagement = nil }.keyboardShortcut(.cancelAction)
          Button("保存") { renameTag(tag, to: existing.id == tag.id ? name : existing.name) }
            .keyboardShortcut(.defaultAction).disabled(name.isEmpty)
        }
      case let .delete(tag):
        Text("删除标签“\(tag.name)”？").font(.headline)
        Text("会从资料库和回收站的片段中移除此标签。片段内容会保留。")
          .foregroundStyle(palette.muted)
        HStack {
          Spacer()
          Button("取消") { tagManagement = nil }.keyboardShortcut(.cancelAction)
          Button("删除标签", role: .destructive) {
            let change = TagEdit.remove(tag.id)
            if model.updateTags(change: change.apply) {
              setTagColor(nil, key: tag.id)
              if scope == .tag(tag.id) { scope = .all }
              tagManagement = nil
            }
          }
        }
      }
    }
    .padding(18).frame(width: 355)
  }

  private func renameTag(_ tag: LibraryTag, to name: String) {
    let newKey = SnippetTags.key(name)
    let updated = model.updateTags { names in
      guard names.contains(where: { SnippetTags.key($0) == tag.id }) else { return names }
      return SnippetTags.unique(names.map { SnippetTags.key($0) == tag.id ? name : $0 })
    }
    guard updated else { return }
    if newKey != tag.id {
      var colors = tagColors
      let prior = colors.removeValue(forKey: tag.id)
      if colors[newKey] == nil { colors[newKey] = prior }
      if let encoded = try? JSONEncoder().encode(colors) { tagColorsData = encoded }
      if scope == .tag(tag.id) { scope = .tag(newKey) }
    }
    tagManagement = nil
  }

  private func setTagColor(_ color: TagTint?, key: String) {
    var colors = tagColors
    colors[key] = color
    if let encoded = try? JSONEncoder().encode(colors) { tagColorsData = encoded }
  }

  private var sidebarFooter: some View {
    VStack(spacing: 0) {
      palette.color(.subsectionDivider, fallback: palette.line).frame(height: 1)
      HStack(spacing: 4) {
        Menu {
          addActions(parent: selectedFolder)
        } label: {
          Image(systemName: "plus").font(.system(size: 13, weight: .medium))
            .foregroundStyle(palette.ink)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 25)
        .help("添加到资料库")
        .accessibilityLabel("添加到资料库")

        HStack(spacing: 5) {
          Image(systemName: "line.3.horizontal.decrease.circle")
            .font(.system(size: 12))
            .foregroundStyle(palette.muted)
            .accessibilityHidden(true)
          TextField("过滤", text: $sidebarFilter)
            .textFieldStyle(.plain)
            .accessibilityLabel("过滤侧栏")
            .onKeyPress(.escape) {
              guard !sidebarFilter.isEmpty else { return .ignored }
              sidebarFilter = ""
              return .handled
            }
          if !sidebarFilter.isEmpty {
            Button { sidebarFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
              .buttonStyle(.plain).help("清空侧栏过滤").accessibilityLabel("清空侧栏过滤")
              .foregroundStyle(palette.muted)
          }
        }
        .font(.caption)
        .padding(.horizontal, 6)
        .frame(height: 24)
        .background(palette.panel, in: RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(palette.line).allowsHitTesting(false) }
      }
      .padding(.horizontal, 11)
      .frame(height: 38)
    }
    .background(palette.canvas)
  }

  private func searchHeader(catalog: TagCatalog, results: [Entry], destination: Destination, searching: Bool) -> some View {
    HStack(spacing: sidebarVisible ? 6 : 2) {
      if !sidebarVisible {
        chromeButton("显示侧栏", symbol: "sidebar.left", action: toggleSidebar)
      }
      HStack(spacing: 5) {
        searchOptions(count: results.count, destination: destination, searching: searching)
        TextField("搜索…", text: $search)
          .textFieldStyle(.plain)
          .focused($searchFocused)
          .accessibilityLabel("搜索片段内容")
          .help("键入 in: 插入过滤条件")
          .onKeyPress(.upArrow) { selectSearchResult(in: results, offset: -1) }
          .onKeyPress(.downArrow) { selectSearchResult(in: results, offset: 1) }
          .onChange(of: search) { _, value in
            if value.split(whereSeparator: \.isWhitespace).last?.lowercased() == "in:" {
              showSearchFilters = true
            }
          }
        if !search.isEmpty {
          Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.plain).help("清空搜索")
        }
      }
      .padding(.trailing, 4)
      .frame(height: 28)
      .popover(isPresented: $showSearchFilters, arrowEdge: .top) {
        LibraryFilterPicker(choices: filterChoices(catalog: catalog), insert: insertFilter)
      }
      Button { createSnippet() } label: {
        Image(systemName: "plus")
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(palette.muted)
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("新建片段（⌘ N）")
      .accessibilityLabel("新建片段")
    }
    .padding(.trailing, 8)
    .padding(.leading, sidebarVisible ? 7 : 84)
    .frame(height: libraryHeaderHeight)
  }

  private func searchOptions(count: Int, destination: Destination, searching: Bool) -> some View {
    let countLabel = "\(scopeTitle(destination)) · \(count.formatted()) 项"
    return Menu {
      Button("插入过滤条件…") { showSearchFilters = true }
      Section("搜索选项") {
        Toggle("仅搜索选定边栏类别", isOn: $currentCategoryOnly)
        Toggle("忽略大小写", isOn: $ignoreCase)
        Toggle("模糊搜索", isOn: $fuzzy)
        Toggle("按相关度排序", isOn: $sortByRelevance)
      }
      Button("搜索语法帮助") { showSearchHelp = true }
      Divider()
      Section(countLabel) {
        Menu("排序方式") { sortActions(searching: searching) }
        Menu("资料库操作") { libraryActions }
      }
    } label: {
      Label("搜索选项", systemImage: "magnifyingglass")
        .labelStyle(.iconOnly)
        .font(.system(size: 12))
        .frame(height: 25)
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.visible)
    .tint(palette.muted)
    .fixedSize()
    .help("搜索选项、排序与资料库操作 · \(countLabel)")
    .accessibilityLabel("搜索选项")
    .accessibilityHint("包含排序和资料库操作")
    .accessibilityValue(countLabel)
  }

  private func filterChoices(catalog: TagCatalog) -> [LibraryFilterChoice] {
    let folders = model.collections.filter { $0.kind == "folder" }
      .map { folderLineage($0.id).map(\.title).joined(separator: " / ") }
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    let tags = catalog.sorted(by: .name).map(\.name)
    let usedLanguages = SnippetTags.unique(model.entries.filter { !$0.deleted && $0.kind == "snippet" }
      .flatMap { $0.fragments.map(\.language) })
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    return SnippetTags.unique(folders).map { LibraryFilterChoice(kind: .folder, value: $0) }
      + tags.map { LibraryFilterChoice(kind: .tag, value: $0) }
      + usedLanguages.map { LibraryFilterChoice(kind: .language, value: $0) }
  }

  private func insertFilter(_ filter: LibraryFilterChoice) {
    var existing = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if existing.split(whereSeparator: \.isWhitespace).last?.lowercased() == "in:" {
      existing = String(existing.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    search = [existing, filter.id].filter { !$0.isEmpty }.joined(separator: " ") + " "
    showSearchFilters = false
    searchFocused = true
  }

  private func selectSearchResult(in entries: [Entry], offset: Int) -> KeyPress.Result {
    guard !showSearchFilters, !entries.isEmpty else { return .ignored }
    let index = entries.firstIndex { $0.id == focusedEntryID } ?? (offset > 0 ? -1 : entries.count)
    let id = entries[min(max(index + offset, 0), entries.count - 1)].id
    selection = [id]
    focusedEntryID = id
    return .handled
  }

  private func openDetached(_ entry: Entry, fragmentID: String? = nil) {
    guard entry.kind == "snippet", NSApp.keyWindow?.makeFirstResponder(nil) != false else { return }
    let target = fragmentID ?? selectedFragmentID
    navigation.detachedFragments[entry.id] = entry.fragments.first { $0.id == target }?.id ?? entry.fragments.first?.id
    openWindow(id: SnippetLink.windowID, value: entry.id)
  }

  private func rowHighlight(at index: Int, in rows: [Entry]) -> SnippetHighlight? {
    guard selection.contains(rows[index].id) else { return nil }
    let colors = rawThemeOverrides.colors
    let inactive = windowActivity == .inactive ? colors[ThemeRole.listInactive.rawValue] : nil
    var highlight = SnippetHighlight(custom: inactive ?? colors[ThemeRole.selected.rawValue])
    // AppKit outlines each contiguous selection as a single group when its menu opens.
    if index > 0 && selection.contains(rows[index - 1].id) { highlight.topRadius = 0 }
    if index + 1 < rows.count && selection.contains(rows[index + 1].id) { highlight.bottomRadius = 0 }
    return highlight
  }

  private func resultList(_ entries: [Entry], catalog: TagCatalog, searching: Bool) -> some View {
    let reveal = revealNewSnippetID.flatMap { id in entries.contains { $0.id == id } ? id : nil }
    let revision = model.listing
    let rows = heldResults ?? entries
    let indexedRows = rows.indices.lazy.map { (index: $0, entry: rows[$0]) }
    return ScrollViewReader { proxy in
      List(indexedRows, id: \.entry.id, selection: $selection) { item in
        let entry = item.entry
        resultRow(entry, catalog: catalog, highlight: rowHighlight(at: item.index, in: rows))
          .listRowSeparator(.hidden)
          // Extend the fill through the inset list's inner padding to meet its native menu ring.
          .listRowInsets(EdgeInsets(top: 0, leading: -6, bottom: 0, trailing: -6))
          .listRowBackground(Color.clear)
          .tag(entry.id)
          .popover(isPresented: Binding(get: { listTagEditor == entry.id },
                                        set: { if !$0 && listTagEditor == entry.id { listTagEditor = nil } })) {
            TagEditor(names: commonTags(in: listTagTargets, using: entry.tags), catalog: catalog,
                      title: listTagTargets.count > 1 ? "编辑 \(listTagTargets.count) 个片段的标签" : "编辑标签") { change in
              model.updateTags(in: listTagTargets, change: change.apply)
            }
          }
      }
      .listStyle(.inset)
      // A new snippet can replace filtered results and select its row in the same update.
      // Keep those two table lifetimes separate without rebuilding on each keystroke.
      .id(searching)
      .scrollContentBackground(.hidden)
      .background {
        ResultListPress(rowCount: entries.count) { index in
          guard let index else {
            if heldResults != nil { heldResults = nil }
            return
          }
          let id = entries[index].id
          // Resigning the editor can save and re-sort the list. Keep the clicked
          // row under the pointer until AppKit finishes handling this click.
          if revision !== model.listing { heldResults = entries }
          // A drag starting on a selected row must preserve the whole selection.
          guard !selection.contains(id) else { return }
          selection = [id]
          focusedEntryID = id
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
      .onChange(of: windowActivity) { if windowActivity == .inactive { heldResults = nil } }
      .contextMenu(forSelectionType: String.self) { ids in
        snippetMenu(entries.filter { ids.contains($0.id) }, searching: searching)
      } primaryAction: { ids in
        guard ids.count == 1, let id = ids.first, let entry = model.ledger.entries[id] else { return }
        openDetached(entry)
      }
      .task(id: reveal) {
        guard let id = reveal else { return }
        // Wait until the unfiltered list is mounted, including when sorting by title.
        await Task.yield()
        guard !Task.isCancelled, revealNewSnippetID == id else { return }
        revealNewSnippetID = nil
        if selection.contains(id) { proxy.scrollTo(id, anchor: .center) }
      }
      .overlay {
        if entries.isEmpty {
          ContentUnavailableView {
            Label(search.isEmpty ? "暂无片段" : "无搜索结果", systemImage: search.isEmpty ? "tray" : "magnifyingglass")
          } actions: {
            if search.isEmpty && scope == .all { Button("新建片段") { createSnippet() } }
            if !search.isEmpty { Button("清空搜索") { search = "" } }
          }
          .contextMenu { snippetMenu([], searching: searching) }
        }
      }
    }
  }

  @ViewBuilder
  private func snippetMenu(_ targets: [Entry], searching: Bool) -> some View {
    let ids = Set(targets.map(\.id))
    let live = targets.filter { !$0.deleted }
    let liveIDs = Set(live.map(\.id))
    let locks = lockedSnippets
    let editable = live.filter { !locks.contains($0.id) }
    Button("新建片段") { createSnippet() }
    Button("从剪贴板新建片段", action: createFromClipboard)
      .disabled(!NSPasteboard.general.canReadObject(forClasses: [NSString.self], options: nil))
    Divider()
    if !targets.isEmpty {
      if live.isEmpty {
        Button("恢复") { model.updateSnippets(in: ids) { $0.deleted = false } }
      } else {
        Button("移到回收站", role: .destructive) {
          let active = liveIDs.filter { model.ledger.entries[$0]?.deleted == false }
          if model.updateSnippets(in: active, change: { $0.deleted = true }) { trashedEntries = active }
        }
      }
      Button("复制") {
        copyText(targets.flatMap(\.fragments).map(\.content).joined(separator: "\n\n"))
      }
      .disabled(targets.allSatisfy { $0.fragments.isEmpty })
      if !live.isEmpty {
        let allPinned = live.allSatisfy(\.isPinned)
        Button(allPinned ? "取消置顶" : "置顶") {
          model.updateSnippets(in: liveIDs) { if !$0.deleted { $0.pinned = !allPinned } }
        }
        let allLocked = liveIDs.isSubset(of: locks)
        Button(allLocked ? "解锁编辑" : "锁定编辑") {
          setEditingLock(!allLocked, for: liveIDs)
        }
        Menu("移到") {
          Button("未分类") { moveSnippets(liveIDs, to: nil) }
          let folders = model.collections.filter { $0.kind == "folder" }.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
          }
          if !folders.isEmpty { Divider() }
          ForEach(folders) { folder in
            Button(folderLineage(folder.id).map(\.title).joined(separator: " / ")) {
              moveSnippets(liveIDs, to: folder.id)
            }
          }
        }
        Menu("语法高亮") {
          let useSelectedFragment = editable.count == 1 && selection.contains(editable[0].id) &&
            (focusedEntryID == editable[0].id || selection.count == 1)
          let fragmentID = useSelectedFragment ? selectedFragmentID : nil
          let first = editable.first.flatMap { item in
            item.fragments.first(where: { $0.id == fragmentID }) ?? item.fragments.first
          }
          ForEach(availableLanguages(disabledLanguages), id: \.self) { language in
            Button {
              setLanguage(language, for: Set(editable.map(\.id)), fragmentID: fragmentID)
            } label: {
              if editable.count == 1 && first?.language == language { Label(language, systemImage: "checkmark") }
              else { Text(language) }
            }
          }
        }
        .disabled(editable.allSatisfy { $0.fragments.isEmpty })
        if let entry = live.first {
          Button(live.count == 1 ? "编辑标签…" : "编辑所选片段的标签…") {
            openListTagEditor(entry, targets: liveIDs)
          }
        }
        if live.count == 1, let entry = live.first {
          gistMenu(entry)
        }
      }

      if targets.count == 1, let entry = targets.first {
        Divider()
        Button("拷贝片段链接") { copyText(SnippetLink.url(for: entry.id).absoluteString) }
        Button("在新窗口中打开") { openDetached(entry) }
      }
      Divider()
    }
    Menu("排序方式") { sortActions(searching: searching) }
    Menu("显示选项") {
      Toggle("紧凑模式", isOn: $compactList)
      Toggle("包含子文件夹中的片段", isOn: $includeSubfolders)
    }
  }

  private func moveSnippets(_ ids: Set<String>, to folderID: String?) {
    if let folderID {
      guard let folder = model.ledger.entries[folderID], folder.kind == "folder", !folder.deleted else { return }
    }
    model.updateSnippets(in: ids) { if !$0.deleted { $0.folder = folderID } }
  }

  private func setEditingLock(_ locked: Bool, for ids: Set<String>) {
    let next = locked ? lockedSnippets.union(ids) : lockedSnippets.subtracting(ids)
    if let bytes = try? JSONEncoder().encode(next) { lockedSnippetData = bytes }
  }

  private func setLanguage(_ language: String, for ids: Set<String>, fragmentID: String?) {
    let editable = ids.subtracting(lockedSnippets)
    model.updateSnippets(in: editable) { entry in
      guard !entry.deleted, !entry.fragments.isEmpty else { return }
      let index = entry.fragments.firstIndex { $0.id == fragmentID } ?? 0
      entry.fragments[index].language = language
    }
  }

  private func createFromClipboard() {
    guard let text = NSPasteboard.general.string(forType: .string) else { return }
    createSnippet(content: text)
  }

  private func copyText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  private func gistMenu(_ entry: Entry) -> some View {
    Menu("GitHub") {
      Button("新建 Gist…") { publishingGist = GistPublication(entry: entry, reference: nil) }
        .disabled(!entry.fragments.contains { !$0.content.isEmpty })
      if let reference = gistLinks[entry.id] {
        Button("更新已关联的 Gist…") { publishingGist = GistPublication(entry: entry, reference: reference) }
          .disabled(!entry.fragments.contains { !$0.content.isEmpty })
        Divider()
        Button("在 GitHub 打开") { NSWorkspace.shared.open(reference.url) }
        Button("拷贝 Gist 链接") { copyText(reference.url.absoluteString) }
        Button("取消关联") { setGist(nil, for: entry.id) }
      }
    }
  }

  private func setGist(_ reference: GistReference?, for id: String) {
    var links = gistLinks
    links[id] = reference
    if let bytes = try? JSONEncoder().encode(links) { gistLinkData = bytes }
  }

  @ViewBuilder
  private func resultRow(_ entry: Entry, catalog: TagCatalog, highlight: SnippetHighlight?) -> some View {
    let tags = !compactList && showListTags ? SnippetTags.unique(entry.tags).map(catalog.tag).filter {
      tagListDisplay == .all || (tagListDisplay == .colored && $0.tint != nil)
    } : []
    let category: String? = showListCategory && !compactList ? (listCategory == .folder
      ? entry.folder.flatMap { model.ledger.entries[$0]?.title } ?? "未分类"
      : entry.fragments.first?.language ?? "Plain text") : nil
    let row = SnippetListRow(entry: entry, tags: tags, category: category, categoryType: listCategory,
                             preview: resultPreview(entry.fragments), compact: compactList,
                             locked: lockedSnippets.contains(entry.id), highlight: highlight,
                             palette: palette)
    if entry.deleted { row }
    else {
      row.onDrag {
        let provider = NSItemProvider()
        let data = try? JSONEncoder().encode(tagTargets(for: entry).sorted())
        provider.registerDataRepresentation(forTypeIdentifier: snippetTagDragType.identifier, visibility: .ownProcess) { done in
          done(data, nil)
          return nil
        }
        return provider
      }
    }
  }

  private func resultPreview(_ fragments: [Fragment]) -> String? {
    guard showListPreview, !compactList else { return nil }
    // Only two lines are visible. Avoid splitting an entire document on each selection change.
    let note = listPreview == .code ? nil : fragments.first { fragment in
      fragment.note.contains { !$0.isWhitespace }
    }?.note
    let body = listPreview == .note ? nil : fragments.first { !$0.content.isEmpty }?.content
    return [note, body].compactMap { $0?.drop(while: \.isWhitespace).prefix(512) }.joined(separator: " · ")
  }

  private func tagTargets(for entry: Entry) -> Set<String> {
    selection.contains(entry.id) ? selection : [entry.id]
  }

  private func openListTagEditor(_ entry: Entry, targets: Set<String>) {
    listTagTargets = targets
    listTagEditor = entry.id
  }

  private func commonTags(in targets: Set<String>, using names: [String]) -> [String] {
    var common = Set(names.map(SnippetTags.key))
    for id in targets {
      common.formIntersection((model.ledger.entries[id]?.tags ?? []).map(SnippetTags.key))
    }
    return names.filter { common.contains(SnippetTags.key($0)) }
  }

  @ViewBuilder
  private func sortActions(searching: Bool) -> some View {
    if searching {
      Toggle("按相关度排序", isOn: $sortByRelevance)
      Divider()
    }
    let showsRelevance = searching && sortByRelevance
    Button {
      sortByTitle = false
      if searching { sortByRelevance = false }
    } label: {
      if !showsRelevance && !sortByTitle { Label("最近修改", systemImage: "checkmark") }
      else { Text("最近修改") }
    }
    Button {
      sortByTitle = true
      if searching { sortByRelevance = false }
    } label: {
      if !showsRelevance && sortByTitle { Label("按标题", systemImage: "checkmark") }
      else { Text("按标题") }
    }
  }

  @ViewBuilder
  private var libraryActions: some View {
    Button("聚焦资料库搜索") { searchFocused = true }
    if !sidebarVisible {
      Button("快速查找（⌘ K）", action: openQuick)
    }
    Button(sidebarVisible ? "隐藏侧栏" : "显示侧栏", action: toggleSidebar)
    Divider()
    Button("从剪贴板新建", action: createFromClipboard)
    Divider()
    Button("导入资料库备份…") { BackupFile.openPanel(completion: importBackupFile) }.disabled(loadingBackup)
    Button("导出资料库备份…", action: exportBackup).disabled(exportingBackup)
    Divider()
    Button("立即同步") { Task { await model.sync(force: true) } }
      .disabled(model.busy || !model.hasSyncConnection)
    Button("同步与备份 · \(model.status)") {
      navigation.settingsPage = "data"
      openSettings()
    }
  }

  private func toggleSidebar() {
    columns = sidebarVisible ? .doubleColumn : .all
  }

  private func chromeButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(palette.muted)
        .frame(width: 26, height: 27)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(title)
    .accessibilityLabel(title)
  }

  private func scopeTitle(_ destination: Destination) -> String {
    switch destination {
    case .all: "全部片段"
    case .starred: "收藏"
    case .conflicts: "冲突副本"
    case .trash: "回收站"
    case let .collection(id): model.ledger.entries[id]?.title ?? "资料库"
    case let .tag(key):
      tagCatalog.tag(key).name
    }
  }

  private func scopeRow(_ title: String, symbol: String, destination: Destination,
                        count: Int? = nil, color: Color? = nil, targeting: Bool = false) -> some View {
    let active = scope == destination
    let inactiveColor = windowActivity == .inactive && active && !targeting
      ? rawThemeOverrides.colors[ThemeRole.sidebarInactive.rawValue].map { SnippetHighlight(custom: $0) } : nil
    let sidebarFill: Color = {
      if targeting { return palette.accent.opacity(0.26) }
      guard active else { return .clear }
      if let inactiveColor { return inactiveColor.fill }
      return palette.ink.opacity(scheme == .dark ? 0.13 : 0.10)
    }()
    return Button {
      scope = destination
    } label: {
      HStack(spacing: 9) {
        Image(systemName: symbol)
          .font(.system(size: 16, weight: .medium))
          .frame(width: 20)
          .foregroundStyle(inactiveColor?.text ?? color ?? (sidebarIconColor ? palette.accent : palette.ink.opacity(0.8)))
        Text(title)
          .font(.system(size: 13, weight: active ? .semibold : .regular))
          .lineLimit(1)
          .foregroundStyle(inactiveColor?.text ?? (active ? palette.ink : palette.ink.opacity(0.92)))
        Spacer(minLength: 0)
        if let count {
          Text(count.formatted()).font(.caption2.monospacedDigit()).foregroundStyle(inactiveColor?.text ?? palette.muted)
        }
      }
      .frame(minHeight: 28)
      .padding(.horizontal, 8)
      .background {
        RoundedRectangle(cornerRadius: 8).fill(sidebarFill).padding(.horizontal, -6)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(active ? .isSelected : [])
    .listRowInsets(EdgeInsets())
  }

  private var expandedFolders: Set<String> {
    (try? JSONDecoder().decode(Set<String>.self, from: expandedFolderData)) ?? []
  }

  private func setExpandedFolders(_ folders: Set<String>) {
    if let encoded = try? JSONEncoder().encode(folders) { expandedFolderData = encoded }
  }

  private func folderRow(_ row: FolderOutline.Row, filtering: Bool) -> some View {
    let item = row.folder
    return HStack(spacing: 0) {
      if row.hasChildren {
        Button {
          var updated = expandedFolders
          if row.expanded { updated.remove(item.id) } else { updated.insert(item.id) }
          setExpandedFolders(updated)
        } label: {
          Image(systemName: row.expanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            .frame(width: 13, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(filtering)
        .accessibilityLabel((row.expanded ? "收起" : "展开") + item.title)
      } else {
        Color.clear.frame(width: 13, height: 1).accessibilityHidden(true)
      }
      scopeRow(item.title, symbol: "folder", destination: .collection(item.id),
               color: sidebarIconColor ? Color(nsColor: .systemBlue) : palette.muted)
    }
    .padding(.leading, CGFloat(row.depth) * 16)
    .listRowInsets(EdgeInsets())
    .contextMenu {
      addActions(parent: item.id)
      Menu("默认语言") {
        Picker("文件夹默认语言", selection: Binding(
          get: { folderLanguages[item.id] ?? "" },
          set: { language in
            var saved = folderLanguages
            saved[item.id] = language.isEmpty ? nil : language
            if let bytes = try? JSONEncoder().encode(saved) { folderLanguageData = bytes }
          }
        )) {
          Text("跟随通用设置").tag("")
          ForEach(availableLanguages(disabledLanguages), id: \.self) { Text($0).tag($0) }
        }.pickerStyle(.inline)
      }
    }
  }

  private var selectedFolder: String? {
    if case let .collection(id) = scope, model.ledger.entries[id]?.kind == "folder" { return id }
    return nil
  }

  @ViewBuilder
  private func addActions(parent: String?) -> some View {
    Button("新建片段") { createSnippet(in: parent) }
    Divider()
    newCollectionActions(parent: parent)
  }

  @ViewBuilder
  private func newCollectionActions(parent: String?) -> some View {
    Button(parent == nil ? "新建文件夹…" : "新建子文件夹…") {
      collectionName = ""
      collectionParent = parent
      showNewFolder = true
    }
    Button("新建智能群组…") { smartGroupDraft = SmartGroupDraft() }
  }

  private func editGroup(_ entry: Entry) {
    guard let rule = SmartGroupRule(stored: entry.rule) else {
      model.error = "此智能群组的规则格式不受支持。"
      return
    }
    smartGroupDraft = SmartGroupDraft(original: entry, rule: rule)
  }

  private func createSnippet(in folderID: String? = nil, content: String = "") {
    let destination = folderID.map(Destination.collection) ?? scope ?? .all
    let folderLanguage: String?
    if case let .collection(id) = destination { folderLanguage = folderLanguages[id] }
    else { folderLanguage = nil }
    let language = languageDetection.resolve(content, folder: folderLanguage, fallback: defaultSnippetLanguage,
                                             available: availableLanguages(disabledLanguages))
    var entry = Entry(title: "未命名", fragments: [Fragment(language: language, content: content)])
    if case let .collection(id) = destination,
       let folder = model.ledger.entries[id], folder.kind == "folder", !folder.deleted {
      entry.folder = id
    } else if folderID != nil {
      model.error = "此文件夹已不可用。"
      return
    } else if case let .tag(key) = destination {
      entry.tags = [tagCatalog.tag(key).name]
    }
    guard model.save(entry) else { return }
    if snippetID != nil {
      openWindow(id: SnippetLink.windowID, value: entry.id)
      return
    }

    scope = belongs(entry, to: destination) ? destination : .all
    search = ""
    searchFocused = false
    selectedFragmentID = nil
    selection = [entry.id]
    focusedEntryID = entry.id
    revealNewSnippetID = entry.id
  }

  private func importBackupFile(_ url: URL) {
    guard !loadingBackup else { return }
    loadingBackup = true
    Task {
      defer { loadingBackup = false }
      do { pendingImport = try await BackupFile.read(url) }
      catch { model.error = error.localizedDescription }
    }
  }

  private func exportBackup() {
    guard !exportingBackup else { return }
    exportingBackup = true
    Task {
      defer { exportingBackup = false }
      do {
        if let count = try await BackupFile.export(from: model) {
          status = "备份已导出，包含 \(count) 个附件。"
        }
      } catch { model.error = error.localizedDescription }
    }
  }

  private func run(_ action: () throws -> Void) {
    do { try action() } catch { model.error = error.localizedDescription }
  }
}


@MainActor
final class WorkspaceNavigation: ObservableObject {
  // A window is identified by its snippet. Consume each tab request on first render or reuse.
  @Published var detachedFragments: [String: String] = [:]
  @Published var entryID: String?
  @Published var tagID: String?
  @Published var settingsPage = "general"
  @Published var openBackupURL: URL?
}

// SwiftUI's multi-select List can defer its binding update until mouse-up.
// Observe plain presses without consuming the event or competing with native drag selection.
private struct ResultListPress: NSViewRepresentable {
  let rowCount: Int
  let select: (Int?) -> Void

  func makeNSView(context: Context) -> PressView { PressView() }

  func updateNSView(_ view: PressView, context: Context) {
    view.list = self
  }

  final class PressView: NSView {
    var list: ResultListPress?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      guard window != nil else { return }
      let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .leftMouseDragged]
      monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
        if let self, event.window === self.window {
          self.list?.select(event.type == .leftMouseDown ? self.pressedRow(event) : nil)
        }
        return event
      }
    }

    private func pressedRow(_ event: NSEvent) -> Int? {
      guard let list, let window, window.attachedSheet == nil,
            event.clickCount == 1,
            event.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option]) else { return nil }
      let point = event.locationInWindow
      guard visibleRect.contains(convert(point, from: nil)),
            let root = window.contentView,
            let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point),
            let table = hit.enclosingScrollView?.documentView as? NSTableView,
            hit.isDescendant(of: table), table.numberOfRows == list.rowCount else { return nil }
      let row = table.row(at: table.convert(point, from: nil))
      guard (0..<list.rowCount).contains(row), window.makeFirstResponder(table) else { return nil }
      return row
    }
  }
}

// Keep native context rings and use the theme for the selected row fill.
// Resolve the owning table from inside the row, never from sibling lists in the window.
private struct SnippetSelectionStyle: NSViewRepresentable {
  final class Anchor: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil, let table = enclosingScrollView?.documentView as? NSTableView,
            isDescendant(of: table), table.selectionHighlightStyle != .none else { return }
      // Do not mutate the table while AppKit is installing or recycling a cell.
      DispatchQueue.main.async { [weak self, weak table] in
        guard let self, let table, self.isDescendant(of: table),
              table.selectionHighlightStyle != .none else { return }
        table.selectionHighlightStyle = .none
      }
    }
  }

  func makeNSView(context: Context) -> Anchor { Anchor() }
  func updateNSView(_ view: Anchor, context: Context) {}
}

private struct SnippetHighlight {
  let fill: Color
  let text: Color
  var topRadius: CGFloat = 9
  var bottomRadius: CGFloat = 9

  init(custom: UInt32?) {
    guard let rgb = custom else {
      fill = Color(nsColor: .selectedContentBackgroundColor)
      text = Color(nsColor: .alternateSelectedControlTextColor)
      return
    }
    fill = Color(themeRGB: rgb)
    text = Color.contrastingText(on: rgb)
  }
}

private struct SnippetListRow: View {
  let entry: Entry
  let tags: [LibraryTag]
  let category: String?
  let categoryType: SnippetListCategory
  let preview: String?
  let compact: Bool
  let locked: Bool
  let highlight: SnippetHighlight?
  let palette: WorkspacePalette

  private var secondary: Color { highlight?.text.opacity(0.9) ?? palette.ink.opacity(0.7) }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 5) {
        Text(entry.title)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(highlight?.text ?? palette.ink)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if locked {
          Image(systemName: "lock.fill").foregroundStyle(secondary).accessibilityLabel("已锁定编辑")
        }
        if entry.isPinned || entry.starred {
          Image(systemName: entry.isPinned ? "pin.fill" : "star.fill")
            .foregroundStyle(highlight?.text ?? palette.accent)
            .accessibilityLabel(entry.isPinned ? "已置顶" : "已收藏")
        }
        if compact { dateLabel }
      }
      .font(.caption2)
      if !compact {
        if let preview, !preview.isEmpty {
          Text(preview.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            .font(.system(size: 12)).foregroundStyle(secondary).lineLimit(2)
        }
        if !tags.isEmpty {
          ViewThatFits(in: .horizontal) {
            tagLine(limit: 3).fixedSize()
            tagLine(limit: 2).fixedSize()
            tagLine(limit: 1)
          }
        }
        HStack(spacing: 5) {
          if let category {
            Image(systemName: categoryType == .folder ? "folder" : "chevron.left.forwardslash.chevron.right")
              .accessibilityHidden(true)
            Text(category).lineLimit(1)
          }
          Spacer(minLength: 3)
          dateLabel
        }
        .font(.system(size: 11))
        .foregroundStyle(secondary)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, compact ? 0 : 9)
    .frame(maxWidth: .infinity, minHeight: compact ? 32 : 58, alignment: .leading)
    .background {
      if let highlight {
        UnevenRoundedRectangle(topLeadingRadius: highlight.topRadius,
                               bottomLeadingRadius: highlight.bottomRadius,
                               bottomTrailingRadius: highlight.bottomRadius,
                               topTrailingRadius: highlight.topRadius)
          .fill(highlight.fill)
          .background { SnippetSelectionStyle().allowsHitTesting(false).accessibilityHidden(true) }
      }
    }
    .contentShape(Rectangle())
  }

  @ViewBuilder
  private var dateLabel: some View {
    if let date = entry.localDate {
      Text(date, format: .verbatim("\(year: .defaultDigits)/\(month: .twoDigits)/\(day: .twoDigits)",
                                   timeZone: .autoupdatingCurrent, calendar: Calendar(identifier: .gregorian)))
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(secondary)
        .fixedSize()
    }
  }

  private func tagLine(limit: Int) -> some View {
    HStack(spacing: 4) {
      ForEach(tags.prefix(limit)) { tag in
        HStack(spacing: 4) {
          if let tint = tag.tint { Circle().fill(tint.color).frame(width: 6, height: 6) }
          Text(tag.name).lineLimit(1)
        }
        .foregroundStyle(highlight?.text ?? palette.ink)
        .padding(.horizontal, 5).frame(height: 16)
        .background(highlight?.text.opacity(0.16) ?? (tag.tint?.color ?? palette.ink).opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 4))
      }
      if tags.count > limit {
        Text("+\(tags.count - limit)").foregroundStyle(secondary).fixedSize()
      }
    }
    .font(.system(size: 11))
  }
}

// The menu bar assistant uses a shorter, icon-led row.
struct LibraryResultRow: View {
  let entry: Entry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme

  var body: some View {
    let palette = WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface())
    HStack(spacing: 8) {
      Image(systemName: entry.fragments.first?.language == "Markdown" ? "doc.text" : "chevron.left.forwardslash.chevron.right")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(palette.accent)
        .frame(width: 27, height: 27)
        .background(palette.selection, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(entry.title).font(.callout.weight(.semibold)).lineLimit(1)
        Text(entry.subtitle).font(.caption2).foregroundStyle(palette.muted).lineLimit(1)
      }
      Spacer(minLength: 4)
      if entry.isPinned {
        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(palette.accent)
          .accessibilityLabel("已置顶")
      } else if entry.starred {
        Image(systemName: "star.fill").font(.caption2).foregroundStyle(palette.accent)
          .accessibilityLabel("已收藏")
      }
      if let date = entry.localDate {
        Text(date, format: .dateTime.month(.twoDigits).day(.twoDigits))
          .font(.caption2.monospacedDigit()).foregroundStyle(palette.muted)
      }
    }
    .frame(minHeight: 43)
    .padding(.horizontal, 4)
  }
}

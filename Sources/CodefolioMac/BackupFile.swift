import AppKit
import CodefolioData
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
  static let codefolioLibrary = UTType(exportedAs: "app.codefolio.library-backup", conformingTo: .zip)
}

enum BackupFile {
  @MainActor static func openPanel(standalone: Bool = false, completion: @escaping (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.title = "选择资料库备份"
    panel.message = "支持 Codefolio 备份、SnippetsLab 备份文件夹及其 ZIP 压缩包。"
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.treatsFilePackagesAsDirectories = false
    panel.allowedContentTypes = [.codefolioLibrary, .zip, .json, .folder, .package,
                                 UTType(filenameExtension: "snippetslab-backup") ?? .package]
    let finish: (NSApplication.ModalResponse) -> Void = { response in
      if response == .OK, let url = panel.url { completion(url) }
    }
    if !standalone, let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) }
    else { panel.begin(completionHandler: finish) }
  }

  static func read(_ url: URL) async throws -> LibraryBackup {
    try await Task.detached(priority: .userInitiated) { try LibraryBackup.read(from: url) }.value
  }

  static func write(_ snapshot: LibraryBackup, to url: URL, replacingExisting: Bool = false,
                    priority: TaskPriority = .userInitiated) async throws {
    try await Task.detached(priority: priority) {
      let scope = url.startAccessingSecurityScopedResource()
      defer { if scope { url.stopAccessingSecurityScopedResource() } }
      try snapshot.write(to: url, replacingExisting: replacingExisting)
    }.value
  }

  @MainActor static func export(from model: LibraryModel, standalone: Bool = false) async throws -> Int? {
    let panel = NSSavePanel()
    panel.title = "导出资料库备份"
    panel.allowedContentTypes = [.codefolioLibrary]
    panel.canCreateDirectories = true
    panel.nameFieldStringValue = "Codefolio-\(Date.now.ISO8601Format(.iso8601.year().month().day())).\(LibraryBackup.fileExtension)"
    let response: NSApplication.ModalResponse
    if !standalone, let window = NSApp.keyWindow {
      response = await panel.beginSheetModal(for: window)
    } else {
      response = await panel.begin()
    }
    guard response == .OK, let url = panel.url else { return nil }
    let snapshot = LibraryBackup(ledger: model.ledger)
    try await write(snapshot, to: url, replacingExisting: true)
    return snapshot.attachmentCount
  }
}

struct BackupInspector: View {
  let backup: LibraryBackup
  @State private var selectedEntry: String?
  @State private var selectedFragment: String?
  @State private var query = ""
  @State private var showsNotes = false
  @State private var attachmentURL: URL?
  @State private var error: String?
  private var snippets: [Entry] {
    backup.entries.filter { entry in
      entry.kind == "snippet" && (query.isEmpty || entry.matches(query))
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }
  private var entry: Entry? { snippets.first { $0.id == selectedEntry } ?? snippets.first }
  private var fragment: Fragment? {
    entry?.fragments.first { $0.id == selectedFragment } ?? entry?.fragments.first
  }

  var body: some View {
    HSplitView {
      VStack(spacing: 5) {
        TextField("搜索备份片段", text: $query).padding(7)
        List(selection: $selectedEntry) {
          ForEach(snippets) { entry in
            Label(entry.title, systemImage: entry.deleted ? "trash" : "doc.text")
              .lineLimit(1).tag(entry.id)
          }
        }.listStyle(.plain)
      }.frame(minWidth: 185, idealWidth: 210)
      if let entry {
        VStack(alignment: .leading, spacing: 9) {
          Text(entry.title).font(.headline).lineLimit(2)
          if !entry.tags.isEmpty { Text(entry.tags.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
          if entry.fragments.count > 1 {
            Picker("子片段", selection: Binding(
              get: { fragment?.id },
              set: { selectedFragment = $0 }
            )) {
              ForEach(entry.fragments) { Text($0.label).tag(Optional($0.id)) }
            }.fixedSize()
          }
          if let fragment {
            if !fragment.note.isEmpty {
              Text(fragment.note).lineLimit(4).textSelection(.enabled)
            }
            if !fragment.attachments.isEmpty {
              ScrollView(.horizontal) {
                HStack(spacing: 5) {
                  ForEach(Array(fragment.attachments.enumerated()), id: \.offset) { _, attachment in
                    Button {
                      do { attachmentURL = try AttachmentFiles.temporaryCopy(attachment) }
                      catch { self.error = error.localizedDescription }
                    } label: { Label(attachment.name, systemImage: "paperclip").lineLimit(1) }
                      .controlSize(.small)
                  }
                }
              }
            }
            Divider()
            ScrollView {
              ReadableCode(fragment: fragment)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
              Text(fragment.language).foregroundStyle(.secondary)
              Spacer()
              Button("复制正文") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(fragment.content, forType: .string)
              }.controlSize(.small)
            }.font(.caption)
          } else {
            Spacer()
          }
        }.padding(10).frame(minWidth: 305, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      } else { ContentUnavailableView("没有匹配的片段", systemImage: "tray") }
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if backup.snippetsLab {
        HStack {
          Label("SnippetsLab 备份", systemImage: "archivebox")
          Spacer()
          if !backup.importNotes.isEmpty {
            Button("查看转换说明") { showsNotes = true }
              .popover(isPresented: $showsNotes) {
                VStack(alignment: .leading, spacing: 8) {
                  Text("转换说明").font(.headline)
                  ForEach(backup.importNotes, id: \.self) { Text($0) }
                }.font(.callout).padding().frame(width: 340, alignment: .leading)
              }
          }
        }.font(.caption).padding(8).background(.bar)
      }
    }
    .quickLookPreview($attachmentURL)
    .onChange(of: attachmentURL) { before, _ in
      if let before { AttachmentFiles.removePreview(before) }
    }
    .onDisappear {
      if let attachmentURL { AttachmentFiles.removePreview(attachmentURL) }
    }
    .alert("无法预览附件", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
      Button("好") { error = nil }
    } message: { Text(error ?? "") }
  }
}

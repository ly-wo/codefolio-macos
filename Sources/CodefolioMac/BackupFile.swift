import AppKit
import CodefolioData
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
  static let codefolioLibrary = UTType(exportedAs: "app.codefolio.library-backup", conformingTo: .zip)
}

enum BackupFile {
  static let readableTypes: [UTType] = [.codefolioLibrary, .json]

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

  @MainActor static func savePanel(completion: @escaping (URL) -> Void) {
    let panel = NSSavePanel()
    panel.title = "导出资料库备份"
    panel.allowedContentTypes = [.codefolioLibrary]
    panel.canCreateDirectories = true
    panel.nameFieldStringValue = "Codefolio-\(Date.now.ISO8601Format(.iso8601.year().month().day())).\(LibraryBackup.fileExtension)"
    let finish: (NSApplication.ModalResponse) -> Void = { response in
      if response == .OK, let url = panel.url { completion(url) }
    }
    if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) }
    else { panel.begin(completionHandler: finish) }
  }
}

struct BackupInspector: View {
  let backup: LibraryBackup
  @State private var selectedEntry: String?
  @State private var selectedFragment: String?
  @State private var query = ""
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

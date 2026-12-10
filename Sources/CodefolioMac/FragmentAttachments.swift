import AppKit
import CodefolioData
import CryptoKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct FragmentAttachments: View {
  let fragment: Fragment
  var edit: ((AttachmentTarget, AttachmentEdit) throws -> Void)?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.editorTheme) private var theme
  @State private var previewURL: URL?
  @State private var inlinePreview: AttachmentInlineItem?
  @State private var renaming: AttachmentTarget?
  @State private var deleting: AttachmentTarget?
  @State private var exportFile = ExportFile()
  @State private var exportName = ""
  @State private var exporting = false
  @State private var failure: String?

  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme, interface: theme?.overrides ?? ThemeInterface()) }

  var body: some View {
    if !fragment.attachments.isEmpty {
      ScrollView(.horizontal) {
        HStack(spacing: 6) {
          ForEach(Array(fragment.attachments.enumerated()), id: \.offset) { index, attachment in
            chip(AttachmentTarget(index: index, attachment: attachment))
          }
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 8)
      }
      .scrollIndicators(.hidden)
      .background(palette.panel)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("附件")
      .quickLookPreview($previewURL)
      .onChange(of: previewURL) { previous, _ in
        if let previous { AttachmentFiles.removePreview(previous) }
      }
      .onDisappear {
        if let previewURL { AttachmentFiles.removePreview(previewURL) }
      }
      .fileExporter(isPresented: $exporting, document: exportFile, contentType: .data,
                    defaultFilename: exportName) { result in
        run { _ = try result.get() }
      }
      .confirmationDialog("删除附件？", isPresented: Binding(
        get: { deleting != nil }, set: { if !$0 { deleting = nil } }
      ), titleVisibility: .visible, presenting: deleting) { target in
        Button("删除", role: .destructive) { apply(.remove, to: target) }
        Button("取消", role: .cancel) {}
      } message: { target in
        Text("将从当前子片段移除「\(target.attachment.name)」。")
      }
      .alert("附件", isPresented: Binding(
        get: { failure != nil }, set: { if !$0 { failure = nil } }
      ), presenting: failure) { _ in
        Button("好", role: .cancel) {}
      } message: { message in Text(message) }
    }
  }

  @ViewBuilder
  private func chip(_ target: AttachmentTarget) -> some View {
    let name = target.attachment.name
    if renaming == target, edit != nil {
      InlineNameField(value: name, placeholder: "附件名称", style: .attachment, submit: { text in
        renaming = nil
        apply(.rename(text), to: target)
      }, cancel: { renaming = nil })
      .frame(width: 190, height: 24)
      .padding(.horizontal, 7)
      .background(palette.canvas, in: RoundedRectangle(cornerRadius: 5))
      .overlay {
        RoundedRectangle(cornerRadius: 5)
          .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor))
          .allowsHitTesting(false)
      }
    } else {
      Button { previewInline(target) } label: {
        Label(name, systemImage: icon(name))
          .font(.caption)
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: 220)
          .padding(.horizontal, 8)
          .frame(height: 24)
          .background(palette.color(.attachmentBackground, fallback: palette.ink.opacity(0.07)), in: RoundedRectangle(cornerRadius: 5))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(palette.color(.attachmentTitle, fallback: palette.muted))
      .help(name)
      .accessibilityHint("就地预览附件")
      .popover(item: Binding(
        get: { inlinePreview?.target == target ? inlinePreview : nil },
        set: { if $0 == nil, inlinePreview?.target == target { inlinePreview = nil } }
      ), arrowEdge: .top) { item in
        AttachmentInlinePreview(item: item, close: { inlinePreview = nil }, expand: {
          inlinePreview = nil
          DispatchQueue.main.async { preview(item.target.attachment) }
        }, open: {
          run { try AttachmentFiles.open(item.target.attachment) }
        })
      }
      .contextMenu {
        Menu("预览方式") {
          Button("就地预览") { previewInline(target) }
          Button("独立窗口预览") { preview(target.attachment) }
        }
        Button("打开") { run { try AttachmentFiles.open(target.attachment) } }
        if edit != nil {
          Button("重新命名") { renaming = target }
          Divider()
          Button("插入为 Markdown 链接") { apply(.insertLink, to: target) }
            .disabled(fragment.language != "Markdown")
          Divider()
        }
        Button("保存为…") {
          exportFile = ExportFile(target.attachment.data)
          exportName = AttachmentFiles.fileName(name)
          exporting = true
        }
        if edit != nil {
          Button("删除…", role: .destructive) { deleting = target }
        }
      }
    }
  }

  private func icon(_ name: String) -> String {
    let pathExtension = (name as NSString).pathExtension
    guard let type = UTType(filenameExtension: pathExtension) else { return "doc" }
    if type.conforms(to: .image) { return "photo" }
    if type.conforms(to: .movie) { return "film" }
    if type.conforms(to: .audio) { return "waveform" }
    return "doc"
  }

  private func preview(_ attachment: Attachment) {
    run { previewURL = try AttachmentFiles.temporaryCopy(attachment) }
  }

  private func previewInline(_ target: AttachmentTarget) {
    run { inlinePreview = try AttachmentInlineItem(target: target) }
  }

  private func apply(_ change: AttachmentEdit, to target: AttachmentTarget) {
    run { try edit?(target, change) }
  }

  private func run(_ action: () throws -> Void) {
    do { try action() } catch { failure = error.localizedDescription }
  }
}

struct AttachmentTarget: Equatable {
  let index: Int
  let attachment: Attachment

  func resolve(in attachments: [Attachment]) throws -> Int {
    if attachments.indices.contains(index), attachments[index] == attachment { return index }
    let matches = attachments.indices.filter { attachments[$0] == attachment }
    guard matches.count == 1, let match = matches.first else { throw AttachmentFileError.changed }
    return match
  }
}

enum AttachmentEdit {
  case rename(String)
  case remove
  case insertLink

  func apply(to fragment: inout Fragment, target: AttachmentTarget) throws {
    let index = try target.resolve(in: fragment.attachments)
    switch self {
    case .rename(let value):
      let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard AttachmentFiles.isFileName(name) else { throw AttachmentFileError.invalidName }
      fragment.attachments[index].name = name
    case .remove:
      fragment.attachments.remove(at: index)
    case .insertLink:
      guard fragment.language == "Markdown" else { throw AttachmentFileError.markdownRequired }
      let link = AttachmentFiles.markdownLink(for: fragment.attachments[index])
      let separator = fragment.content.isEmpty || fragment.content.hasSuffix("\n\n")
        ? "" : fragment.content.hasSuffix("\n") ? "\n" : "\n\n"
      fragment.content += separator + link + "\n"
    }
  }
}

enum AttachmentFileError: LocalizedError {
  case invalidName, changed, markdownRequired, cannotOpen

  var errorDescription: String? {
    switch self {
    case .invalidName: "请输入有效的文件名。"
    case .changed: "这个附件已被修改或移除。"
    case .markdownRequired: "请先把当前子片段的语言设为 Markdown。"
    case .cannotOpen: "macOS 找不到可以打开此附件的应用。"
    }
  }
}

enum AttachmentFiles {
  static let linkScheme = "codefolio-attachment"

  static func isFileName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
      name.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/\\:"))) == nil
  }

  static func fileName(_ proposed: String) -> String {
    if isFileName(proposed) { return proposed }
    let last = (proposed as NSString).lastPathComponent
    return isFileName(last) ? last : "附件"
  }

  static func temporaryCopy(_ attachment: Attachment) throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "codefolio-attachment-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    let url = folder.appending(path: fileName(attachment.name), directoryHint: .notDirectory)
    do {
      try attachment.data.write(to: url, options: .atomic)
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
    return url
  }

  @MainActor
  static func open(_ attachment: Attachment) throws {
    let url = try temporaryCopy(attachment)
    guard NSWorkspace.shared.open(url) else {
      removePreview(url)
      throw AttachmentFileError.cannotOpen
    }
  }

  static func removePreview(_ url: URL) {
    let folder = url.deletingLastPathComponent().standardizedFileURL
    let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
    guard folder.deletingLastPathComponent().path == temporary.path,
          folder.lastPathComponent.hasPrefix("codefolio-attachment-") else { return }
    try? FileManager.default.removeItem(at: folder)
  }

  static func markdownLink(for attachment: Attachment) -> String {
    let name = attachment.name.components(separatedBy: .newlines).joined(separator: " ")
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "[", with: "\\[")
      .replacingOccurrences(of: "]", with: "\\]")
    return "[\(name)](\(linkScheme)://sha256/\(hash(attachment.data)))"
  }

  static func resolve(_ url: URL, in attachments: [Attachment]) -> Attachment? {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme == linkScheme, parts.host == "sha256",
          parts.user == nil, parts.password == nil, parts.port == nil,
          parts.query == nil, parts.fragment == nil, parts.path.hasPrefix("/") else { return nil }
    let identifier = parts.path.dropFirst()
    guard identifier.utf8.count == 64,
          identifier.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
    return attachments.first { hash($0.data) == identifier }
  }

  private static func hash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }
}

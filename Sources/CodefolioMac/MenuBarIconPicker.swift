import SwiftUI
import UniformTypeIdentifiers

struct MenuBarIconPicker: View {
  @ObservedObject var shortcuts: DesktopShortcut
  @State private var choosingFile = false
  @State private var processing = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 9) {
        Picker("菜单栏图标", selection: Binding(get: { shortcuts.menuBarIcon.style }, set: { style in
          error = nil
          shortcuts.setMenuBarIcon(style)
        })) {
          ForEach(MenuBarIcon.Style.allCases.filter { $0 != .custom || shortcuts.menuBarIcon.customPNG != nil }, id: \.self) { style in
            if let image = shortcuts.menuBarIcon.image(for: style) {
              Image(nsImage: image).accessibilityLabel(style.title).help(style.title).tag(style)
            }
          }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        Button("选择图片…") { error = nil; choosingFile = true }
          .help("选择本机图片作为菜单栏图标")
      }
      .disabled(processing)
      if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
    }
    .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.png, .jpeg, .heic, .tiff, .icns]) { result in
      switch result {
      case .success(let url):
        processing = true
        Task {
          defer { processing = false }
          do {
            let data = try await Task.detached(priority: .userInitiated) { try MenuBarIcon.importPNG(from: url) }.value
            shortcuts.setMenuBarIcon(.custom, png: data)
          } catch {
            self.error = "无法使用这张图片，请选择可读取且有可见内容的图片。"
          }
        }
      case .failure(let failure):
        if (failure as? CocoaError)?.code != .userCancelled { error = failure.localizedDescription }
      }
    }
  }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CodefolioData

struct SnippetShareButton: View {
  let entry: Entry
  let tint: Color
  @State private var exportFile = ExportFile()
  @State private var exportType: UTType = .plainText
  @State private var exportName = ""
  @State private var isExporting = false
  @State private var exportError: String?

  var body: some View {
    SharePickerButton(entry: entry, tint: tint) { entry, format in
      let snippet = SnippetExport(entry: entry)
      exportFile = ExportFile(Data(snippet.contents(for: format).utf8))
      exportType = format.contentType
      exportName = snippet.filename(for: format)
      isExporting = true
    }
    .fileExporter(isPresented: $isExporting, document: exportFile,
                  contentType: exportType, defaultFilename: exportName) { result in
      if case let .failure(error) = result { exportError = error.localizedDescription }
    }
    .alert("导出失败", isPresented: Binding(
      get: { exportError != nil }, set: { if !$0 { exportError = nil } }
    )) {
      Button("好", role: .cancel) { exportError = nil }
    } message: {
      Text(exportError ?? "")
    }
  }
}

private struct SharePickerButton: NSViewRepresentable {
  let entry: Entry
  let tint: Color
  let onExport: (Entry, SnippetExport.Format) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSButton {
    let button = NSButton()
    let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    let image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "分享")
    button.image = image?.withSymbolConfiguration(configuration)
    button.imagePosition = .imageOnly
    button.isBordered = false
    button.toolTip = "分享"
    button.setAccessibilityLabel("分享")
    button.target = context.coordinator
    button.action = #selector(Coordinator.show(_:))
    return button
  }

  func updateNSView(_ button: NSButton, context: Context) {
    context.coordinator.source = self
    button.contentTintColor = NSColor(tint)
  }

  @MainActor final class Coordinator: NSObject, @preconcurrency NSSharingServicePickerDelegate {
    var source: SharePickerButton
    private var picker: NSSharingServicePicker?
    private var snapshot: Entry?

    init(_ source: SharePickerButton) { self.source = source }

    @objc func show(_ sender: NSButton) {
      let entry = source.entry
      snapshot = entry
      let picker = NSSharingServicePicker(items: [SnippetExport(entry: entry).plainText])
      picker.delegate = self
      self.picker = picker
      picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker, sharingServicesForItems items: [Any],
                              proposedSharingServices services: [NSSharingService]) -> [NSSharingService] {
      guard let entry = snapshot else { return services }
      return [
        service("导出为纯文本文件…", symbol: "doc.text") { [weak self] in
          self?.source.onExport(entry, .plainText)
        },
        service("导出为 HTML…", symbol: "chevron.left.forwardslash.chevron.right") { [weak self] in
          self?.source.onExport(entry, .html)
        },
        service("拷贝片段链接", symbol: "link") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(SnippetLink.url(for: entry.id).absoluteString, forType: .string)
        },
      ] + services
    }

    private func service(_ title: String, symbol: String, action: @escaping () -> Void) -> NSSharingService {
      let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
      return NSSharingService(title: title, image: image, alternateImage: nil) {
        DispatchQueue.main.async(execute: action)
      }
    }
  }
}

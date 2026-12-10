import AppKit
import QuickLookUI
import SwiftUI

final class AttachmentInlineItem: Identifiable {
  let target: AttachmentTarget
  let url: URL

  init(target: AttachmentTarget) throws {
    self.target = target
    url = try AttachmentFiles.temporaryCopy(target.attachment)
  }

  deinit { AttachmentFiles.removePreview(url) }
}

struct AttachmentInlinePreview: View {
  let item: AttachmentInlineItem
  let close: () -> Void
  let expand: () -> Void
  let open: () -> Void

  private var applicationName: String? {
    guard let application = NSWorkspace.shared.urlForApplication(toOpen: item.url) else { return nil }
    let name = try? application.resourceValues(forKeys: [.localizedNameKey]).localizedName
    return ((name ?? application.lastPathComponent) as NSString).deletingPathExtension
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 7) {
        Button(action: close) { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.borderless).help("关闭预览").accessibilityLabel("关闭预览")
        Button(action: expand) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
          .buttonStyle(.borderless).help("独立窗口预览").accessibilityLabel("独立窗口预览")
        Text(item.url.lastPathComponent)
          .font(.callout.weight(.semibold))
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 6)
        ShareLink(item: item.url) { Image(systemName: "square.and.arrow.up") }
          .buttonStyle(.borderless)
          .help("分享附件").accessibilityLabel("分享附件")
        if let name = applicationName {
          Button("用“\(name)”打开", action: open)
            .controlSize(.small)
        }
      }
      .frame(height: 36)
      .padding(.horizontal, 11)
      Divider()
      EmbeddedQuickLook(item: item)
        .accessibilityLabel("附件预览")
    }
    .frame(width: 380, height: 280)
  }
}

private struct EmbeddedQuickLook: NSViewRepresentable {
  let item: AttachmentInlineItem

  func makeNSView(context: Context) -> QLPreviewView {
    let view = QLPreviewView(frame: .zero, style: .compact)!
    view.shouldCloseWithWindow = false
    view.autostarts = false
    view.previewItem = item.url as NSURL
    return view
  }

  func updateNSView(_ view: QLPreviewView, context: Context) {
    if view.previewItem?.previewItemURL != item.url { view.previewItem = item.url as NSURL }
  }

  static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
    view.close()
  }
}

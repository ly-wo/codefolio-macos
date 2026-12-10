import CodefolioData
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct AttachmentImporter: ViewModifier {
  @Binding var fragmentID: String?
  let add: (String, [Attachment]) throws -> Void
  @AppStorage("optimizeImageAttachments") private var optimizeImages = false
  @State private var isPresented = false
  @State private var failure: String?

  func body(content: Content) -> some View {
    content
      .onChange(of: fragmentID) { _, target in
        if target != nil { isPresented = true }
      }
      .fileImporter(isPresented: $isPresented, allowedContentTypes: [.data], allowsMultipleSelection: true,
                    onCompletion: complete, onCancellation: { fragmentID = nil })
      .alert("无法添加附件", isPresented: Binding(
        get: { failure != nil }, set: { if !$0 { failure = nil } }
      ), presenting: failure) { _ in
        Button("好", role: .cancel) { failure = nil }
      } message: { message in
        Text(message)
      }
  }

  private func complete(_ result: Result<[URL], Error>) {
    guard let target = fragmentID else { return }
    fragmentID = nil
    do {
      let attachments = try Self.readAttachments(from: result.get(), optimizeImages: optimizeImages)
      if !attachments.isEmpty { try add(target, attachments) }
    } catch {
      failure = error.localizedDescription
    }
  }

  static func readAttachments(from urls: [URL], optimizeImages: Bool = false) throws -> [Attachment] {
    var totalBytes = 0
    return try urls.map { url in
      let name = url.lastPathComponent
      let limit = Ledger.maximumAttachmentBytes
      let type = UTType(filenameExtension: url.pathExtension)
      let optimize = optimizeImages && (type == .png || type == .jpeg)
      let bytes: Data
      do {
        let original = try readScoped(url, maximum: optimize ? 32 * 1024 * 1024 : limit)
        if original.count > limit {
          guard let type, optimize, let reduced = optimized(original, type: type, limit: limit) else {
            throw LibraryError.oversized
          }
          bytes = reduced
        } else { bytes = original }
      } catch LibraryError.oversized {
        throw AttachmentImportError.fileTooLarge(name)
      } catch {
        throw AttachmentImportError.unreadable(name)
      }
      totalBytes += bytes.count
      guard totalBytes <= Ledger.maximumEntryBytes else { throw LibraryError.oversized }
      return Attachment(name: name, data: bytes)
    }
  }
  private static func optimized(_ data: Data, type: UTType, limit: Int) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1
    else { return nil }
    for edge in [2048, 1536, 1024, 768, 512, 384, 256] {
      let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: edge]
      guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
      let output = NSMutableData()
      guard let encoder = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
      let properties = [kCGImageDestinationLossyCompressionQuality: 0.83] as CFDictionary
      CGImageDestinationAddImage(encoder, image, type == .jpeg ? properties : nil)
      if CGImageDestinationFinalize(encoder), output.length <= limit { return output as Data }
    }
    return nil
  }

}

enum AttachmentImportError: LocalizedError {
  case unavailable
  case unreadable(String)
  case fileTooLarge(String)
  case saveFailed(String?)

  var errorDescription: String? {
    switch self {
    case .unavailable: "目标子片段已不存在或已移至回收站。"
    case .unreadable(let name): "无法读取「\(name)」。请确认文件仍可访问。"
    case .fileTooLarge(let name): "「\(name)」超过单个附件的 1 MiB 上限。"
    case .saveFailed(let message): message ?? "保存附件失败。"
    }
  }
}

extension Entry {
  mutating func appendAttachments(_ attachments: [Attachment], to fragmentID: String) throws {
    guard !deleted, let index = fragments.firstIndex(where: { $0.id == fragmentID }) else {
      throw AttachmentImportError.unavailable
    }
    fragments[index].attachments.append(contentsOf: attachments)
  }
}

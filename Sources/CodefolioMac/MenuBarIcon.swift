import AppKit
import ImageIO
import UniformTypeIdentifiers

struct MenuBarIcon {
  enum Style: String, CaseIterable {
    case braces, terminal, layers, bookmark, bolt, custom

    var title: String {
      switch self {
      case .braces: "代码"
      case .terminal: "终端"
      case .layers: "叠层"
      case .bookmark: "书签"
      case .bolt: "闪电"
      case .custom: "自选图片"
      }
    }

    var symbol: String {
      switch self {
      case .braces: "curlybraces"
      case .terminal: "terminal"
      case .layers: "square.3.layers.3d"
      case .bookmark: "bookmark.fill"
      case .bolt: "bolt.fill"
      case .custom: "photo"
      }
    }
  }

  static let preferenceKey = "assistantMenuBarIcon"
  var style: Style
  var customPNG: Data?

  init(defaults: UserDefaults = .standard) {
    let saved = defaults.dictionary(forKey: Self.preferenceKey)
    customPNG = saved?["png"] as? Data
    if let data = customPNG, NSImage(data: data) == nil { customPNG = nil }
    style = (saved?["style"] as? String).flatMap(Style.init(rawValue:)) ?? .braces
    if style == .custom && customPNG == nil { style = .braces }
  }

  func save(to defaults: UserDefaults = .standard) {
    var value: [String: Any] = ["style": style.rawValue]
    value["png"] = customPNG
    defaults.set(value, forKey: Self.preferenceKey)
  }

  func image(for choice: Style) -> NSImage? {
    if choice == .custom, let customPNG, let image = NSImage(data: customPNG) {
      let side = max(image.size.width, image.size.height)
      if side > 0 {
        image.size = NSSize(width: 16 * image.size.width / side, height: 16 * image.size.height / side)
        image.isTemplate = false
        return image
      }
    }
    let preset = choice == .custom ? Style.braces : choice
    let symbol = NSImage(systemSymbolName: preset.symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
    symbol?.isTemplate = true
    return symbol
  }

  /// Save a small, oriented PNG in preferences so the original file can be moved or removed.
  static func importPNG(from url: URL) throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 64,
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          let context = CGContext(data: nil, width: thumbnail.width, height: thumbnail.height,
                                  bitsPerComponent: 8, bytesPerRow: thumbnail.width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    else { throw CocoaError(.fileReadCorruptFile) }
    context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: thumbnail.width, height: thumbnail.height))
    guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self),
          stride(from: 3, to: context.bytesPerRow * context.height, by: 4).contains(where: { pixels[$0] > 0 }),
          let image = context.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
    let data = NSMutableData()
    guard let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
  }
}

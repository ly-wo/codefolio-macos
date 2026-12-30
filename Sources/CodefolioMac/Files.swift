import Foundation
import SwiftUI
import UniformTypeIdentifiers
import CodefolioData

struct ExportFile: FileDocument {
  static var readableContentTypes: [UTType] = [.data]
  var data: Data
  init(_ data: Data = Data()) { self.data = data }
  init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

func readScoped(_ url: URL, maximum: Int) throws -> Data {
  let access = url.startAccessingSecurityScopedResource()
  defer { if access { url.stopAccessingSecurityScopedResource() } }
  let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
  guard length <= maximum else { throw LibraryError.oversized }
  let data = try Data(contentsOf: url)
  guard data.count <= maximum else { throw LibraryError.oversized }
  return data
}

extension Entry {
  var subtitle: String {
    [fragments.first?.language ?? "Plain text", tags.first].compactMap { $0 }.joined(separator: " · ")
  }
}

struct WorkspacePalette {
  let scheme: ColorScheme
  var interface = ThemeInterface()
  private var isDark: Bool { scheme == .dark }
  var accent: Color { interface.color(.accent, fallback: color(isDark ? 0xF4BA76 : 0x894906)) }
  var ink: Color { interface.color(.foreground, fallback: color(isDark ? 0xF1EEE8 : 0x242118)) }
  var muted: Color {
    interface.color(.foreground, fallback: ink).opacity(isDark ? 0.62 : 0.58)
  }
  var canvas: Color { interface.color(.background, fallback: color(isDark ? 0x151519 : 0xFFFCF7)) }
  var panel: Color {
    interface.color(.listBackground, fallback: color(isDark ? 0x19191D : 0xF8F5EF))
  }
  var line: Color { interface.color(.sectionDivider, fallback: color(isDark ? 0x333137 : 0xD8D0C4)) }
  var selection: Color { interface.color(.selected, fallback: color(isDark ? 0x34291F : 0xF3E4D0)) }
  var onAccent: Color { interface.color(.onAccent, fallback: color(isDark ? 0x29190B : 0xFFF7E9)) }
  var syntaxString: Color { color(isDark ? 0xA9C6A1 : 0x3E6942) }
  var syntaxKeyword: Color { color(isDark ? 0xBDB3EE : 0x594991) }
  var success: Color { color(isDark ? 0x93C6A9 : 0x36674A) }
  var warning: Color { color(isDark ? 0xF1AA8E : 0x93452C) }

  func color(_ role: ThemeRole, fallback: Color) -> Color { interface.color(role, fallback: fallback) }

  private func color(_ hex: UInt32) -> Color {
    Color(red: Double(hex >> 16) / 255,
          green: Double((hex >> 8) & 255) / 255,
          blue: Double(hex & 255) / 255)
  }
}

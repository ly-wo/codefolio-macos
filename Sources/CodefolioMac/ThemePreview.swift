import AppKit
import SwiftUI

@MainActor
final class WorkspaceThemePreview: ObservableObject {
  static let shared = WorkspaceThemePreview()

  struct Engaged: Equatable {
    var draft: EditorTheme
    var mode: ThemeMode
    var singleID: String
    var lightID: String
    var darkID: String
    var legacy: String

    func forcedScheme() -> ColorScheme? {
      if mode == .system { return nil }
      switch draft.style ?? .automatic {
      case .automatic: return draft.dark ? .dark : .light
      case .light: return .light
      case .dark: return .dark
      }
    }

    func activationDiffers(from store: StoredWorkspaceTheme) -> Bool {
      mode != store.mode || singleID != store.single || lightID != store.light || darkID != store.dark
        || legacy != store.legacy
    }
  }

  @Published private(set) var engaged: Engaged?
  @Published private(set) var systemScheme: ColorScheme
  /// Bumped on every `disengage()` so settings UI can realign draft with persisted state.
  @Published private(set) var sessionGeneration = 0

  private var effectiveAppearanceObservation: NSKeyValueObservation?

  private init() {
    systemScheme = Self.systemColorScheme()
    effectiveAppearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
      DispatchQueue.main.async {
        guard let self else { return }
        let next = Self.systemColorScheme()
        guard self.systemScheme != next else { return }
        self.systemScheme = next
      }
    }
  }

  func engage(draft: EditorTheme, mode: ThemeMode, singleID: String, lightID: String, darkID: String,
              legacy: String, store: StoredWorkspaceTheme) {
    let candidate = Engaged(draft: draft, mode: mode, singleID: singleID, lightID: lightID, darkID: darkID,
                            legacy: legacy)
    let saved = store.themes.first { $0.id == draft.id }
    let contentDirty = saved.map { draft != $0 } ?? true
    if contentDirty || candidate.activationDiffers(from: store) {
      engaged = candidate
      return
    }
    let activeScheme: ColorScheme = candidate.mode == .single
      ? (candidate.draft.dark ? .dark : .light)
      : systemScheme
    engaged = draft.id != store.activeID(for: activeScheme) ? candidate : nil
  }

  func disengage() {
    guard engaged != nil else { return }
    engaged = nil
    sessionGeneration += 1
  }

  static func systemColorScheme() -> ColorScheme {
    NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
  }
}

extension StoredWorkspaceTheme {
  func activeID(for scheme: ColorScheme) -> String {
    mode == .single ? single : scheme == .dark ? dark : light
  }
}
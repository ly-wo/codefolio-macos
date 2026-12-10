import CodefolioData
import SwiftUI

func availableLanguages(_ disabledData: Data, including current: String? = nil) -> [String] {
  let disabled = (try? JSONDecoder().decode(Set<String>.self, from: disabledData)) ?? []
  let available = languages.filter { !disabled.contains($0) || $0 == "Plain text" }
  if let current, !available.contains(current) { return available + [current] }
  return available
}

struct LanguagePreferences: View {
  @AppStorage("disabledLanguages") private var disabledData = Data()
  @AppStorage("defaultSnippetLanguage") private var defaultLanguage = "Plain text"
  @AppStorage("languageDetection") private var detection = LanguageDetection.unlessFolder
  @State private var filter = ""
  @State private var enabledOnly = false
  @Environment(\.colorScheme) private var scheme
  private var palette: WorkspacePalette { WorkspacePalette(scheme: scheme) }
  private var enabled: Set<String> { Set(availableLanguages(disabledData)) }
  private var rows: [String] {
    languages.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.filter {
      (!enabledOnly || enabled.contains($0)) && (filter.isEmpty || $0.localizedStandardContains(filter))
    }
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Text("自动检测语言").foregroundStyle(.secondary)
        Picker("自动检测语言", selection: $detection) {
          ForEach(LanguageDetection.allCases) { Text($0.rawValue).tag($0) }
        }.labelsHidden().frame(width: 225)
      }.frame(maxWidth: .infinity)
      VStack(spacing: 0) {
        HStack {
          Picker("语言列表", selection: $enabledOnly) {
            Text("全部").tag(false)
            Text("已启用").tag(true)
          }.labelsHidden().pickerStyle(.segmented).fixedSize()
          Spacer()
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("过滤语言", text: $filter).frame(width: 164)
        }.padding(7)
        Divider()
        ScrollView {
          LazyVStack(spacing: 0) {
            if rows.isEmpty { Text("无匹配语言").foregroundStyle(.secondary).padding(16) }
            ForEach(Array(rows.enumerated()), id: \.element) { index, language in
              HStack {
                Text(language)
                Spacer()
                Toggle("启用 \(language)", isOn: Binding(get: { enabled.contains(language) },
                                                           set: { setLanguage(language, enabled: $0) }))
                  .labelsHidden().disabled(language == "Plain text").frame(width: 65)
              }.padding(.horizontal, 12).frame(height: 23)
                .background(index.isMultiple(of: 2) ? palette.canvas : palette.panel)
            }
          }
        }.frame(height: 323)
      }.overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(palette.line).allowsHitTesting(false) }
        .clipShape(.rect(cornerRadius: 6))
    }
  }

  private func setLanguage(_ language: String, enabled: Bool) {
    var values = (try? JSONDecoder().decode(Set<String>.self, from: disabledData)) ?? []
    if enabled { values.remove(language) }
    else {
      values.insert(language)
      if defaultLanguage == language { defaultLanguage = "Plain text" }
    }
    if let data = try? JSONEncoder().encode(values) { disabledData = data }
  }
}

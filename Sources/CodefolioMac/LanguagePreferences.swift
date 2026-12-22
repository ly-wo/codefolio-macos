import CodefolioData
import SwiftUI

func availableLanguages(_ disabledData: Data, including current: String? = nil) -> [String] {
  LanguageCatalog.available(disabledData, including: current)
}

struct LanguagePreferences: View {
  @AppStorage("disabledLanguages") private var disabledData = Data()
  @AppStorage("defaultSnippetLanguage") private var defaultLanguage = LanguageCatalog.plain
  @AppStorage("languageDetection") private var detection = LanguageDetection.unlessFolder
  @State private var filter = ""
  @State private var enabledOnly = false

  var body: some View {
    let disabled = LanguageCatalog.disabled(disabledData)
    let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
    let rows = LanguageCatalog.all.filter {
      (!enabledOnly || !disabled.contains($0)) && (query.isEmpty || $0.localizedStandardContains(query))
    }
    VStack(spacing: 12) {
      HStack(spacing: 9) {
        Text("自动检测语言")
        Menu {
          Picker("自动检测语言", selection: $detection) {
            ForEach(LanguageDetection.allCases) { value in
              Text(detectionTitle(value)).tag(value)
            }
          }.labelsHidden()
        } label: {
          HStack {
            Text(detectionTitle(detection))
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
          }
          .padding(.horizontal, 9).frame(width: 204, height: 24)
          .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel("自动检测语言").accessibilityValue(detectionTitle(detection))
      }.frame(maxWidth: .infinity).frame(height: 24)
      VStack(spacing: 0) {
        HStack {
          HStack(spacing: 4) {
            scopeButton("全部", enabled: false)
            scopeButton("已启用", enabled: true)
          }
          Spacer()
          HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(.secondary)
            TextField("过滤语言", text: $filter).textFieldStyle(.plain)
            if !filter.isEmpty {
              Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除过滤")
            }
          }
          .padding(.horizontal, 5).frame(width: 200, height: 23)
          .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.separator).allowsHitTesting(false) }
        }
        .padding(.horizontal, 10).frame(height: 30)
        Divider()
        ScrollView {
          LazyVStack(spacing: 0) {
            if rows.isEmpty { Text("无匹配语言").foregroundStyle(.secondary).padding(16) }
            ForEach(Array(rows.enumerated()), id: \.element) { index, language in
              HStack {
                Text(LanguageCatalog.label(language)).lineLimit(1)
                Spacer()
                Toggle("启用 \(language)", isOn: Binding(get: { !disabled.contains(language) },
                                                      set: { setLanguage(language, enabled: $0) }))
                  .labelsHidden().toggleStyle(.checkbox).disabled(language == LanguageCatalog.plain)
                  .frame(width: 65)
              }
              .padding(.leading, 17).padding(.trailing, 90).frame(height: 23)
              .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.045))
            }
          }
        }.frame(height: 345).id(enabledOnly)
      }
      .background(Color(nsColor: .textBackgroundColor))
      .overlay { Rectangle().strokeBorder(.separator).allowsHitTesting(false) }
    }
    .tint(Color(nsColor: .controlAccentColor))
  }

  private func detectionTitle(_ value: LanguageDetection) -> String {
    value == .unlessFolder ? "除非设置了文件夹默认语言" : value.rawValue
  }

  private func scopeButton(_ label: String, enabled: Bool) -> some View {
    let selected = enabledOnly == enabled
    return Button { enabledOnly = enabled } label: {
      Text(label).font(.system(size: 11, weight: .medium))
        .foregroundStyle(selected ? .primary : .secondary)
        .padding(.horizontal, 8).frame(height: 20)
        .background(.primary.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func setLanguage(_ language: String, enabled: Bool) {
    var values = LanguageCatalog.disabled(disabledData)
    if enabled { values.remove(language) }
    else {
      values.insert(language)
      if defaultLanguage == language { defaultLanguage = LanguageCatalog.plain }
    }
    if let data = try? JSONEncoder().encode(values) { disabledData = data }
  }
}

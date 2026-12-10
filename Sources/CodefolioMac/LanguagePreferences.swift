import CodefolioData
import SwiftUI

enum LanguageDetection: String, CaseIterable, Identifiable {
  case unlessFolder = "除非文件夹指定默认语言", always = "始终尝试检测", off = "关闭"
  var id: Self { self }

  func resolve(_ source: String, folder: String? = nil, fallback: String, available: [String]) -> String {
    if self != .always, let folder, available.contains(folder) { return folder }
    if self != .off, let detected = Self.detect(source), available.contains(detected) { return detected }
    return [folder, fallback].compactMap { $0 }.first { available.contains($0) } ?? "Plain text"
  }

  private static func detect(_ source: String) -> String? {
    let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if text.hasPrefix("#!"), let first = text.split(separator: "\n").first {
      if first.contains("python") { return "Python" }
      if first.contains("bash") || first.contains("zsh") || first.contains("/sh") { return "Shell" }
    }
    if let first = text.first, first == "{" || first == "[", text.utf8.count < 256_000,
       (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil { return "JSON" }
    let candidates: [(String, String)] = [
      ("HTML", #"(?i)^(<!doctype html|<html|<div\b|<section\b)"#),
      ("SQL", #"(?is)^(SELECT\s.+?\sFROM\s|INSERT\s+INTO|UPDATE\s+\w+\s+SET|CREATE\s+TABLE)"#),
      ("Swift", #"(?m)^\s*(import (SwiftUI|Foundation|AppKit|UIKit)\b|func \w+\s*\(.*\)\s*(->|\{))"#),
      ("Python", #"(?m)^\s*(def \w+\(.*\):|from \w+ import )"#),
      ("Go", #"(?m)^\s*(package \w+|func \w+\(.*\)\s+(?:\w+\s+)?\{)"#),
      ("Rust", #"(?m)^\s*(fn \w+\s*\(|use std::)"#),
      ("TypeScript", #"(?m)^\s*(?:export\s+)?(interface \w+\s*\{|type \w+\s*=)"#),
      ("JavaScript", #"(?m)(=>\s*\{|^\s*function \w+\(|\bconsole\.log\()"#),
      ("CSS", #"(?m)^[.#]?[a-zA-Z][\w .#:-]*\s*\{\s*[\w-]+\s*:"#),
      ("Markdown", #"(?m)^ {0,3}(#{1,6}\s+\S|[-*] \[[ x]\] )"#),
      ("YAML", #"(?ms)^---\s*\n[\w-]+:\s+"#),
    ]
    let prefix = String(text.prefix(16_000))
    return candidates.first { prefix.range(of: $0.1, options: .regularExpression) != nil }?.0
  }
}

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

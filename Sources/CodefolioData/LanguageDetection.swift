import Foundation

package enum LanguageDetection: String, CaseIterable, Identifiable {
  case unlessFolder = "除非文件夹指定默认语言", always = "始终尝试检测", off = "关闭"
  package var id: Self { self }

  package func resolve(_ source: String, folder: String? = nil, fallback: String, available: [String]) -> String {
    if self != .always, let folder, available.contains(folder) { return folder }
    if self != .off, let detected = Self.detect(source), available.contains(detected) { return detected }
    return [folder, fallback].compactMap { $0 }.first { available.contains($0) } ?? "Plain text"
  }

  private static func detect(_ source: String) -> String? {
    let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if text.hasPrefix("#!"), let first = text.split(separator: "\n").first {
      if first.contains("ruby") { return "Ruby" }
      if first.contains("python") { return "Python" }
      if first.contains("bash") || first.contains("zsh") || first.contains("/sh") { return "Shell" }
    }
    if let first = text.first, first == "{" || first == "[", text.utf8.count < 256_000,
       (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil { return "JSON" }
    let candidates: [(String, String)] = [
      ("HTML", #"(?i)^(<!doctype html|<html|<div\b|<section\b)"#),
      ("SQL", #"(?is)^(SELECT\s.+?\sFROM\s|INSERT\s+INTO|UPDATE\s+\w+\s+SET|CREATE\s+TABLE)"#),
      ("PHP", #"(?m)^\s*<\?php\b"#),
      ("Kotlin", #"(?m)^\s*(?:(?:private|public|suspend|internal|override|inline)\s+)*fun\s+\w+\s*\(|^\s*data\s+class\s+\w+"#),
      ("Dart", #"(?m)^\s*(?:import\s+['"](?:dart:|package:)|(?:void|Future<void>)\s+main\s*\([^)]*\)\s*(?:async\s*)?\{)"#),
      ("C#", #"(?m)^\s*(?:using\s+(?:static\s+)?System\b|namespace\s+[\w.]+[\s;{])|\b(?:Console\.Write(?:Line)?|static\s+void\s+Main)\s*\("#),
      ("Java", #"(?m)^\s*(?:package\s+[\w.]+\s*;|import\s+java[x]?\.|public\s+(?:final\s+|abstract\s+)?class\s+\w+)|\bpublic\s+static\s+void\s+main\s*\("#),
      ("C++", #"(?m)#\s*include\s*<(?:iostream|vector|string|memory|algorithm)>|\bstd::\w+|^\s*template\s*<"#),
      ("C", #"(?m)^\s*#\s*include\s*[<"][\w./]+\.h[>"]|\b(?:int\s+main\s*\(\s*void\s*\)|printf\s*\()"#),
      ("Ruby", #"(?m)^\s*(?:puts\b|require(?:_relative)?\s+['"]|(?:def\s+\w+[!?=]?(?:\s*\([^)\n]*\))?\s*$))"#),
      ("Swift", #"(?m)^\s*import (SwiftUI|Foundation|AppKit|UIKit)\b"#),
      ("Go", #"(?m)^\s*package\s+\w+[ \t]*(?://.*)?$|^\s*func\s+(?:main|init)\s*\(\s*\)\s*\{|^\s*func\s+(?:\([^)]+\)\s*\w+|\w+)\s*\([^\n)]*\)\s+(?:\w+\s*|\([^)]*\)\s*)\{"#),
      ("Swift", #"(?m)^\s*(func \w+\s*\(.*\)\s*(->|\{))"#),
      ("Python", #"(?m)^\s*(def \w+\(.*\):|from \w+ import )"#),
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

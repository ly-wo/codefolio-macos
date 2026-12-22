import Foundation

package enum LanguageCatalog {
  package static let plain = "Plain text"
  package static func label(_ name: String) -> String { name == plain ? "Plain Text" : name }

  // Keep syntax choices separate from the smaller set of automatically identifiable languages.
  private static let optional: Set<String> = [
    "ABAP", "ABNF", "ActionScript", "ActionScript 3", "Ada", "ADL", "Agda", "Aheui", "Alloy",
    "AmbientTalk", "AMDGPU", "Ampl", "Angular2", "ANSYS parametric design language", "ANTLR",
    "ApacheConf", "AppleScript", "Assembly", "Astro", "Awk", "Batch", "Clojure", "CMake",
    "CoffeeScript", "CSV", "D", "Diff", "Dockerfile", "Elixir", "Erlang", "F#", "Fish", "Fortran",
    "GLSL", "GraphQL", "Groovy", "Haskell", "HCL", "INI", "Julia", "LaTeX", "Less", "Lisp", "Lua",
    "Makefile", "MATLAB", "Nginx", "Nix", "OCaml", "Pascal", "Perl", "PostgreSQL", "PowerShell",
    "Protobuf", "R", "Racket", "Redis", "reStructuredText", "Sass", "Scala", "Scheme", "SCSS",
    "Solidity", "SQLite", "Svelte", "TOML", "Unix configuration", "VimL", "Visual Basic", "XML",
    "Zig", "Zsh",
  ]
  package static let all = (languages + [
    "Bash", "CSS+PHP", "Docker", "HTML+PHP", "JavaScript+PHP", "MySQL",
    "Node.js REPL console session", "Objective-C", "Vue", "XML+PHP",
  ] + optional.sorted()).sorted { $0.localizedStandardCompare($1) == .orderedAscending }

  package static func disabled(_ data: Data) -> Set<String> {
    let values = (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? optional
    return values.subtracting([plain])
  }

  // The original preference only covered the shorter legacy list. Preserve those choices
  // while keeping additional optional languages out of the quick picker until enabled.
  package static func migratePreferences(_ defaults: UserDefaults) {
    guard defaults.integer(forKey: "languageCatalogVersion") == 0 else { return }
    if let data = defaults.data(forKey: "disabledLanguages") {
      guard let previous = try? JSONDecoder().decode(Set<String>.self, from: data),
            let expanded = try? JSONEncoder().encode(previous.union(optional)) else { return }
      defaults.set(expanded, forKey: "disabledLanguages")
    }
    defaults.set(1, forKey: "languageCatalogVersion")
  }

  package static func available(_ data: Data, including current: String? = nil) -> [String] {
    let excluded = disabled(data)
    var names = [plain] + all.filter { $0 != plain && !excluded.contains($0) }
    if let current, !names.contains(current) { names.append(current) }
    return names
  }

  package static func menu(_ data: Data, current: String, query: String) -> [String] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var names = term.isEmpty ? available(data) : all
    if !names.contains(current) { names.append(current) }
    return names.filter { $0 != plain && (term.isEmpty || $0.localizedStandardContains(term)) }
  }
}

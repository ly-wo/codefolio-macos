import CodefolioData
import XCTest

final class LanguageDetectionTests: XCTestCase {
  func testLanguageMenuShowsEnabledChoicesAndPreservesExistingFragmentLanguage() throws {
    let fresh = Data()
    let quick = LanguageCatalog.menu(fresh, current: "Plain text", query: "")
    XCTAssertEqual(Set(LanguageCatalog.all).count, LanguageCatalog.all.count)
    XCTAssertFalse(quick.contains("Plain text"))
    XCTAssertFalse(quick.contains("ABAP"))
    XCTAssertTrue(quick.contains("Objective-C"))
    XCTAssertEqual(LanguageCatalog.menu(fresh, current: "Plain text", query: " aBaP "), ["ABAP"])
    let prefs = try JSONEncoder().encode(["Python", "Plain text"])
    XCTAssertTrue(LanguageCatalog.available(prefs).contains("Plain text"))
    XCTAssertFalse(LanguageCatalog.available(prefs).contains("Python"))
    XCTAssertTrue(LanguageCatalog.menu(prefs, current: "Python", query: "").contains("Python"))
    XCTAssertEqual(LanguageCatalog.menu(prefs, current: "Imported", query: "impor"), ["Imported"])
    XCTAssertEqual(LanguageCatalog.label("Plain text"), "Plain Text")
  }

  func testManualDetectionDoesNotGuessWhenUncertain() {
    XCTAssertNil(LanguageDetection.detect(""))
    XCTAssertNil(LanguageDetection.detect("team meeting"))
    XCTAssertEqual(LanguageDetection.detect("# Notes"), "Markdown")
  }

  func testLegacyDisabledLanguagesMigrateOnlyOnce() throws {
    let suite = "LanguagePreferencesTests-" + UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set(try JSONEncoder().encode(["Ruby"]), forKey: "disabledLanguages")
    LanguageCatalog.migratePreferences(prefs)
    var excluded = LanguageCatalog.disabled(try XCTUnwrap(prefs.data(forKey: "disabledLanguages")))
    XCTAssertTrue(excluded.isSuperset(of: ["Ruby", "ABAP", "ABNF"]))
    excluded.remove("ABAP")
    prefs.set(try JSONEncoder().encode(excluded), forKey: "disabledLanguages")
    LanguageCatalog.migratePreferences(prefs)
    XCTAssertEqual(LanguageCatalog.disabled(try XCTUnwrap(prefs.data(forKey: "disabledLanguages"))), excluded)
  }

  func testRepresentativeSnippetsForEveryEnabledLanguage() {
    let examples = [
      "Plain text": "meeting notes", "Markdown": "# Notes", "Shell": "#!/bin/sh\necho hi",
      "Swift": "import Foundation\nfunc hello() {}", "Kotlin": "package example\nfun main() { println(1) }",
      "Python": "def hello():\n    pass", "JavaScript": "console.log('hi')",
      "TypeScript": "export interface Row { id: number }", "HTML": "<div>Hello</div>",
      "CSS": ".row { display: block; }", "JSON": #"{"id":1}"#, "YAML": "---\nenabled: true",
      "Go": "package main\nfunc main() {}", "Rust": "fn main() {}", "SQL": "SELECT id FROM t",
      "Java": "public class Main { public static void main(String[] args) {} }",
      "C": "#include <stdio.h>\nint main(void) {}", "C++": "#include <iostream>\nint main() {}",
      "C#": "using System;\npublic class Program { }", "PHP": "<?php echo 1;",
      "Ruby": "puts 'hello'", "Dart": "void main() { print(123); }"
    ]
    XCTAssertEqual(Set(languages), Set(examples.keys))
    for (language, text) in examples {
      XCTAssertEqual(LanguageDetection.always.resolve(text, fallback: "Plain text", available: languages), language, text)
    }
  }

  func testDetectionRespectsFolderModeDisabledLanguagesAndFallback() {
    let go = "package main\nfunc main() {}"
    XCTAssertEqual(LanguageDetection.always.resolve(go, folder: "Java", fallback: "Plain text", available: languages), "Go")
    XCTAssertEqual(LanguageDetection.unlessFolder.resolve(go, folder: "Java", fallback: "Plain text", available: languages), "Java")
    XCTAssertEqual(LanguageDetection.off.resolve(go, fallback: "Markdown", available: languages), "Markdown")
    XCTAssertEqual(LanguageDetection.always.resolve(go, fallback: "Plain text", available: ["Plain text"]), "Plain text")
  }
}

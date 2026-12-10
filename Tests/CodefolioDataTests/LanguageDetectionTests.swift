import CodefolioData
import XCTest

final class LanguageDetectionTests: XCTestCase {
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

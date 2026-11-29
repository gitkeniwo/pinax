import Foundation
import Testing

@testable import CatalogCore

/// Each row is a pattern, the keys it has to cover and the keys it must not.
@Suite struct KeyGlobTests {
  private func check(
    _ pattern: String, matches: [String] = [], rejects: [String] = [],
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    let glob = try KeyGlob(pattern)
    for key in matches {
      #expect(glob.matches(key), "\(pattern) should match \(key)", sourceLocation: sourceLocation)
    }
    for key in rejects {
      #expect(
        !glob.matches(key), "\(pattern) should not match \(key)", sourceLocation: sourceLocation)
    }
  }

  @Test("Literal text covers the whole key, case included")
  func literals() throws {
    try check(
      "p/full.jpg", matches: ["p/full.jpg"],
      rejects: [
        "p/Full.jpg", "P/full.jpg", "p/full.JPG", "p/full.jpgx", "xp/full.jpg", "q/p/full.jpg",
        "p/full.jpg/x", "p/fullxjpg", "p/full", "",
      ])
  }

  @Test("Regex and brace characters stand for themselves")
  func noOtherSyntax() throws {
    try check("a.+(b)|^$.jpg", matches: ["a.+(b)|^$.jpg"], rejects: ["aXXb.jpg"])
    try check("a.{jpg,png}", matches: ["a.{jpg,png}"], rejects: ["a.jpg", "a.png"])
    try check("a]b", matches: ["a]b"], rejects: ["ab"])
  }

  @Test("One star stays within a segment")
  func star() throws {
    try check(
      "p/*.jpg", matches: ["p/a.jpg", "p/.jpg", "p/a.b.jpg"],
      rejects: ["p/a/b.jpg", "p//a.jpg", "q/a.jpg", "a.jpg", "p/a.jpeg"])
    try check("*", matches: ["a", ""], rejects: ["a/b", "a/", "/a"])
    try check("a/*/c", matches: ["a/b/c", "a//c"], rejects: ["a/c", "a/b/b/c"])
    try check("p/a*", matches: ["p/a", "p/abc"], rejects: ["p/a/c"])
  }

  @Test("Two stars cross segments")
  func globstar() throws {
    try check(
      "p/**", matches: ["p/a", "p/a/b/c.jpg", "p/"], rejects: ["p", "pa/b", "q/p/a"])
    try check(
      "p/**.jpg", matches: ["p/a.jpg", "p/a/b.jpg", "p/.jpg"], rejects: ["p.jpg", "p/a.png"])
    try check("**", matches: ["", "a", "a/b/c"])
    try check("a**b", matches: ["ab", "axb", "a/x/b"], rejects: ["a/x/c"])
    // A longer run of stars is the same as two.
    try check("p/***.jpg", matches: ["p/a/b.jpg"], rejects: ["q/b.jpg"])
  }

  @Test("**/ may be no directory, and otherwise ends at a slash")
  func directories() throws {
    try check(
      "a/**/b.jpg", matches: ["a/b.jpg", "a/x/b.jpg", "a/x/y/z/b.jpg"],
      rejects: ["a/xb.jpg", "ab.jpg", "a/b.jpg/c", "a/x/ab.jpg", "x/a/b.jpg", "a/bb.jpg"])
    try check(
      "**/b.jpg", matches: ["b.jpg", "x/b.jpg", "x/y/b.jpg"],
      rejects: ["xb.jpg", "x/yb.jpg", "b.jpg/x"])
    try check("a/**/**/b", matches: ["a/b", "a/x/b", "a/x/y/b"], rejects: ["a/xb"])
    try check("a/**/*", matches: ["a/b", "a/x/y"], rejects: ["a", "ab"])
    try check(
      "status/originals/**/*.jpg",
      matches: ["status/originals/1.jpg", "status/originals/2024/03/1.jpg"],
      rejects: [
        "pix/originals/1.jpg", "status/originals.jpg", "status/originals-old/1.jpg",
        "old/status/originals/1.jpg", "status/originals/1.png", "status/originals/1.JPG",
      ])
  }

  @Test("Stars that don't start a segment keep the slash after them")
  func directoriesOnlyAtSegmentStart() throws {
    try check("a**/b", matches: ["a/b", "ax/b", "a/x/b"], rejects: ["ab", "axb"])
    // An escaped slash after the stars is only a slash.
    try check("a/**\\/b", matches: ["a/x/b", "a//b"], rejects: ["a/b"])
    // An escaped slash before them still starts a segment.
    try check("a\\/**/b", matches: ["a/b", "a/x/b"], rejects: ["a/xb"])
  }

  @Test("A question mark is one character, never a slash")
  func question() throws {
    try check("a?c", matches: ["abc", "a?c", "a.c"], rejects: ["ac", "abbc", "a/c"])
    try check("??.jpg", matches: ["12.jpg"], rejects: ["1.jpg", "123.jpg", "/1.jpg"])
    try check("?.jpg", matches: ["é.jpg", "图.jpg", "🙂.jpg"], rejects: ["e\u{301}.jpg"])
  }

  @Test("Classes list characters and ranges, and ! negates them")
  func classes() throws {
    try check("[abc].jpg", matches: ["a.jpg", "c.jpg"], rejects: ["d.jpg", "A.jpg", "ab.jpg", ".jpg"])
    try check("[a-z]", matches: ["a", "m", "z"], rejects: ["A", "0", "{", "`"])
    try check("[a-cx0-9]", matches: ["b", "x", "5"], rejects: ["d", "-"])
    try check("[!abc]", matches: ["d", "A", "!", "-"], rejects: ["a", "b", "", "dd"])
    try check("[!a-z]", matches: ["A", "0"], rejects: ["q"])
    try check("[a!]", matches: ["a", "!"], rejects: ["b"])
    try check("[-a]", matches: ["-", "a"], rejects: ["b"])
    try check("[a-]", matches: ["-", "a"], rejects: ["b"])
    try check("[*?[]", matches: ["*", "?", "["], rejects: ["a"])
    try check("[a^]", matches: ["a", "^"], rejects: ["b"])
    try check("[é图]", matches: ["é", "图"], rejects: ["e", "e\u{301}"])
  }

  @Test("No class covers a slash")
  func classesAndSlash() throws {
    try check("a[!x]b", matches: ["ayb"], rejects: ["a/b", "axb"])
    try check("a[/]b", rejects: ["a/b"])
    try check("a[.-0]b", matches: ["a.b", "a0b"], rejects: ["a/b"])
  }

  @Test("A backslash makes the next character literal, in and out of a class")
  func escapes() throws {
    try check("a\\*b", matches: ["a*b"], rejects: ["axb", "ab", "a\\*b"])
    try check("a\\?b", matches: ["a?b"], rejects: ["axb"])
    try check("\\[a]", matches: ["[a]"], rejects: ["a"])
    try check("a\\\\b", matches: ["a\\b"], rejects: ["ab", "a\\\\b"])
    try check("\\a", matches: ["a"])
    try check("\\**", matches: ["*", "*abc"], rejects: ["abc", "*/a"])
    try check("[\\]a]", matches: ["]", "a"], rejects: ["\\"])
    try check("[a\\-z]", matches: ["a", "-", "z"], rejects: ["m"])
    try check("[\\!a]", matches: ["!", "a"], rejects: ["b"])
    try check("[\\^a]", matches: ["^", "a"], rejects: ["b"])
    try check("[\\\\]", matches: ["\\"], rejects: ["a"])
  }

  @Test("Text matches byte for byte: composed and decomposed forms differ")
  func bytes() throws {
    let composed = "p/caf\u{E9}.jpg"
    let decomposed = "p/cafe\u{301}.jpg"
    try check(composed, matches: [composed], rejects: [decomposed])
    try check(decomposed, matches: [decomposed], rejects: [composed])
    // A combining mark or a CR LF pair doesn't join its neighbour.
    try check("a/*", rejects: ["a/b/\u{301}"])
    try check("a??b", matches: ["a\r\nb"])
  }

  @Test("A bad pattern says what is wrong with it")
  func badPatterns() {
    let cases: [(String, KeyGlobError.Reason)] = [
      ("", .empty),
      ("[", .unclosedClass), ("a[bc", .unclosedClass), ("[!", .unclosedClass),
      ("[a-", .unclosedClass), ("[\\]", .unclosedClass),
      ("a\\", .trailingEscape), ("\\", .trailingEscape), ("[a\\", .trailingEscape),
      ("[]", .emptyClass), ("[!]", .emptyClass), ("[]a]", .emptyClass),
      ("[z-a]", .reversedRange),
      ("[^a]", .caretClass),
    ]
    for (pattern, reason) in cases {
      #expect(throws: KeyGlobError.badPattern(pattern, reason), "\(pattern)") {
        _ = try KeyGlob(pattern)
      }
    }
  }

  @Test("Many stars against a long key that fails still finish")
  func manyStars() throws {
    let key = String(repeating: "a", count: 1024)
    try check(String(repeating: "*a", count: 30) + "b", rejects: [key])
    try check(String(repeating: "**a", count: 30) + "b", rejects: [key])
  }
}

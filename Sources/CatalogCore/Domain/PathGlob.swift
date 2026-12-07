import Foundation

/// Glob matching over relative POSIX paths, for a project
/// source's include and exclude patterns. Case-sensitive.
///
/// - `*` matches any run of characters within one path segment.
/// - `**` as a whole segment matches zero or more segments, so `**/x`
///   also matches `x`; anywhere else it is a `*`.
/// - `?` matches one character other than `/`.
/// - `{a,b}` matches either alternative; braces do not nest. A `{` without
///   a closing `}` is a literal.
public enum PathGlob {
  public static func matches(_ pattern: String, _ path: String) -> Bool {
    expandBraces(pattern).contains { alternative in
      CompiledPattern(alternative).matches(path)
    }
  }

  /// True when `path` matches any of `patterns`.
  public static func matchesAny(_ patterns: [String], _ path: String) -> Bool {
    patterns.contains { matches($0, path) }
  }

  static func expandBraces(_ pattern: String) -> [String] {
    guard let open = pattern.firstIndex(of: "{"),
      let close = pattern[open...].firstIndex(of: "}")
    else { return [pattern] }
    let head = pattern[..<open]
    let body = pattern[pattern.index(after: open)..<close]
    let tail = String(pattern[pattern.index(after: close)...])
    let tails = expandBraces(tail)
    return body.split(separator: ",", omittingEmptySubsequences: false).flatMap { choice in
      tails.map { head + choice + $0 }
    }
  }
}

/// Pre-compiled set of POSIX relative path globs with O(1) extension fast path,
/// linear-time segment/globstar matching, and directory-exclusion pruning.
public struct PathGlobSet: Sendable {
  private let extensions: Set<String>
  private let patterns: [CompiledPattern]
  private let directoryExclusions: [CompiledPattern]

  public init(patterns rawPatterns: [String]) {
    var exts = Set<String>()
    var compiled: [CompiledPattern] = []
    var dirExclusions: [CompiledPattern] = []
    for raw in rawPatterns {
      for expanded in PathGlob.expandBraces(raw) {
        if let ext = Self.simpleExtensionPattern(expanded) {
          exts.insert(ext)
        } else {
          let pattern = CompiledPattern(expanded)
          compiled.append(pattern)
          if pattern.excludesEntireSubtree {
            dirExclusions.append(pattern)
          }
        }
      }
    }
    self.extensions = exts
    self.patterns = compiled
    self.directoryExclusions = dirExclusions
  }

  public func matches(_ path: String) -> Bool {
    if !extensions.isEmpty, let ext = Self.lastExtension(of: path), extensions.contains(ext) {
      return true
    }
    return patterns.contains { $0.matches(path) }
  }

  /// True when every possible file under `relativeDir` (e.g. `"drafts"` for
  /// exclude `"drafts/**"` or `"**/drafts/**"`) is guaranteed to match this set.
  public func definitelyExcludesDirectory(_ relativeDir: String) -> Bool {
    guard !directoryExclusions.isEmpty, !relativeDir.isEmpty else { return false }
    return directoryExclusions.contains { $0.matches(relativeDir) }
  }

  private static func simpleExtensionPattern(_ pattern: String) -> String? {
    guard pattern.hasPrefix("**/*.") else { return nil }
    let ext = pattern.dropFirst(5)
    guard !ext.isEmpty else { return nil }
    for byte in ext.utf8 {
      // Only handle pure-ASCII simple extensions without wildcards or dots in O(1) Set.
      if byte >= 0x80 || byte == UInt8(ascii: "/") || byte == UInt8(ascii: "*")
        || byte == UInt8(ascii: "?") || byte == UInt8(ascii: ".")
      {
        return nil
      }
    }
    return String(ext)
  }

  private static func lastExtension(of path: String) -> String? {
    let utf8 = path.utf8
    var index = utf8.endIndex
    while index > utf8.startIndex {
      let prev = utf8.index(before: index)
      let byte = utf8[prev]
      if byte == UInt8(ascii: "/") { return nil }
      if byte == UInt8(ascii: ".") {
        guard index < utf8.endIndex else { return nil }
        return String(decoding: utf8[index...], as: UTF8.self)
      }
      index = prev
    }
    return nil
  }
}

private struct CompiledPattern: Sendable {
  enum WildcardToken<Element: Equatable & Sendable>: Equatable, Sendable {
    case literal(Element)
    case anyOne
    case star
  }

  enum SegmentMatcher: Sendable {
    case globstar
    case literal(String, ascii: [UInt8]?)
    case wildcard(chars: [WildcardToken<Character>], ascii: [WildcardToken<UInt8>]?)

    var isGlobstar: Bool {
      if case .globstar = self { return true }
      return false
    }
  }

  private let parts: [SegmentMatcher]
  private let hasGlobstar: Bool
  private let isASCII: Bool
  let excludesEntireSubtree: Bool

  init(_ pattern: String) {
    let rawParts = pattern.split(separator: "/", omittingEmptySubsequences: false)
    var compiled: [SegmentMatcher] = []
    compiled.reserveCapacity(rawParts.count)
    var sawGlobstar = false
    var patternASCII = true

    for part in rawParts {
      if part == "**" {
        if compiled.last?.isGlobstar == true { continue }
        compiled.append(.globstar)
        sawGlobstar = true
        continue
      }
      let partASCII = part.utf8.allSatisfy { $0 < 0x80 }
      if !partASCII { patternASCII = false }

      var hasWildcard = false
      var charTokens: [WildcardToken<Character>] = []
      charTokens.reserveCapacity(part.count)
      for ch in part {
        switch ch {
        case "*":
          hasWildcard = true
          if charTokens.last != .star { charTokens.append(.star) }
        case "?":
          hasWildcard = true
          charTokens.append(.anyOne)
        default:
          charTokens.append(.literal(ch))
        }
      }

      if !hasWildcard {
        let str = String(part)
        compiled.append(.literal(str, ascii: partASCII ? Array(str.utf8) : nil))
      } else {
        let asciiTokens: [WildcardToken<UInt8>]?
        if partASCII {
          var tokens: [WildcardToken<UInt8>] = []
          tokens.reserveCapacity(part.utf8.count)
          for byte in part.utf8 {
            switch byte {
            case UInt8(ascii: "*"):
              if tokens.last != .star { tokens.append(.star) }
            case UInt8(ascii: "?"):
              tokens.append(.anyOne)
            default:
              tokens.append(.literal(byte))
            }
          }
          asciiTokens = tokens
        } else {
          asciiTokens = nil
        }
        compiled.append(.wildcard(chars: charTokens, ascii: asciiTokens))
      }
    }

    self.parts = compiled
    self.hasGlobstar = sawGlobstar
    self.isASCII = patternASCII
    self.excludesEntireSubtree = compiled.last?.isGlobstar == true
  }

  func matches(_ path: String) -> Bool {
    if isASCII,
      let matched = path.utf8.withContiguousStorageIfAvailable({ buf -> Bool? in
        for byte in buf where byte >= 0x80 { return nil }
        return matchASCII(buf)
      }), let result = matched
    {
      return result
    }
    return matchCharacters(path)
  }

  private func matchASCII(_ buf: UnsafeBufferPointer<UInt8>) -> Bool {
    if !hasGlobstar {
      if parts.count == 1 {
        if buf.contains(UInt8(ascii: "/")) { return false }
        return matchSegmentASCII(parts[0], buf, 0..<buf.count)
      }
      var segStart = 0
      var pi = 0
      for i in 0...buf.count {
        if i == buf.count || buf[i] == UInt8(ascii: "/") {
          if pi >= parts.count { return false }
          if !matchSegmentASCII(parts[pi], buf, segStart..<i) { return false }
          pi += 1
          segStart = i + 1
        }
      }
      return pi == parts.count
    }

    var segStarts: [Int] = []
    var segEnds: [Int] = []
    segStarts.reserveCapacity(8)
    segEnds.reserveCapacity(8)
    var start = 0
    for i in 0...buf.count {
      if i == buf.count || buf[i] == UInt8(ascii: "/") {
        segStarts.append(start)
        segEnds.append(i)
        start = i + 1
      }
    }

    var pi = 0
    var si = 0
    var starP = -1
    var starS = 0
    while si < segStarts.count {
      if pi < parts.count, parts[pi].isGlobstar {
        starP = pi
        starS = si
        pi += 1
      } else if pi < parts.count,
        matchSegmentASCII(parts[pi], buf, segStarts[si]..<segEnds[si])
      {
        pi += 1
        si += 1
      } else if starP != -1 {
        pi = starP + 1
        starS += 1
        si = starS
      } else {
        return false
      }
    }
    while pi < parts.count, parts[pi].isGlobstar {
      pi += 1
    }
    return pi == parts.count
  }

  private func matchSegmentASCII(
    _ part: SegmentMatcher, _ buf: UnsafeBufferPointer<UInt8>, _ range: Range<Int>
  ) -> Bool {
    switch part {
    case .globstar:
      return true
    case let .literal(_, ascii):
      guard let ascii, ascii.count == range.count else { return false }
      for i in 0..<ascii.count {
        if buf[range.lowerBound + i] != ascii[i] { return false }
      }
      return true
    case let .wildcard(_, ascii):
      guard let pat = ascii else { return false }
      return Self.matchWildcard(pat, buf[range])
    }
  }

  private func matchCharacters(_ path: String) -> Bool {
    let segments = path.split(separator: "/", omittingEmptySubsequences: false).map(Array.init)
    var pi = 0
    var si = 0
    var starP = -1
    var starS = 0
    while si < segments.count {
      if pi < parts.count, parts[pi].isGlobstar {
        starP = pi
        starS = si
        pi += 1
      } else if pi < parts.count, matchSegmentCharacters(parts[pi], segments[si]) {
        pi += 1
        si += 1
      } else if starP != -1 {
        pi = starP + 1
        starS += 1
        si = starS
      } else {
        return false
      }
    }
    while pi < parts.count, parts[pi].isGlobstar {
      pi += 1
    }
    return pi == parts.count
  }

  private func matchSegmentCharacters(_ part: SegmentMatcher, _ segment: [Character]) -> Bool {
    switch part {
    case .globstar:
      return true
    case let .literal(str, _):
      return segment.elementsEqual(str)
    case let .wildcard(pat, _):
      return Self.matchWildcard(pat, segment)
    }
  }

  private static func matchWildcard<Element: Equatable, Text: RandomAccessCollection>(
    _ pat: [WildcardToken<Element>],
    _ text: Text
  ) -> Bool where Text.Element == Element {
    var pi = 0
    var ti = text.startIndex
    let tEnd = text.endIndex
    var starP = -1
    var starT = ti
    while ti < tEnd {
      if pi < pat.count {
        switch pat[pi] {
        case .anyOne:
          pi += 1
          ti = text.index(after: ti)
          continue
        case let .literal(expected) where expected == text[ti]:
          pi += 1
          ti = text.index(after: ti)
          continue
        case .star:
          starP = pi
          starT = ti
          pi += 1
          continue
        default:
          break
        }
      }
      if starP != -1 {
        pi = starP + 1
        starT = text.index(after: starT)
        ti = starT
      } else {
        return false
      }
    }
    while pi < pat.count, pat[pi] == .star {
      pi += 1
    }
    return pi == pat.count
  }
}

import Foundation
import GRDB

/// What a rewrite would change, worked out without
/// writing anything. `RewriteApplier` writes exactly this.
public struct RewritePlan: Sendable {
  public let project: String
  public let rules: [RewriteRule]
  public let sources: [RewriteSourceState]
  /// Files with at least one edit or one skipped site, in source then path
  /// order.
  public let files: [RewriteFilePlan]
  /// The distinct new URLs, sorted.
  public let targets: [RewriteTarget]
  /// `//host/` occurrences for the rules' hosts not preceded by `:`.
  public let protocolRelative: [ProtocolRelativeHit]
  public let summary: RewriteSummary
}

public struct RewriteSourceState: Equatable, Sendable {
  public let label: String
  public let path: String
  public let git: SourceGitStatus

  public init(label: String, path: String, git: SourceGitStatus) {
    self.label = label
    self.path = path
    self.git = git
  }
}

public struct RewriteFilePlan: Sendable {
  public let sourceLabel: String
  /// Relative to the source folder.
  public let path: String
  public let absolutePath: String
  /// sha256 of the bytes the plan was made from.
  public let originalSHA256: String
  public let edits: [RewriteEdit]
  public let skips: [RewriteSkip]
  /// The file with every edit spliced in; nil when the file has no edits.
  public let newContent: Data?
  /// The file as read; kept for the diff.
  public let originalContent: Data
}

/// One change, located by 1-based line and column (column counted in
/// characters).
public struct RewriteEdit: Equatable, Sendable {
  public let line: Int
  public let column: Int
  public let oldText: String
  public let newText: String
  public let ruleIndex: Int
  /// Byte range of `oldText` in the original file.
  public let byteRange: Range<Int>
}

public enum RewriteSkipReason: String, Equatable, Hashable, Sendable, CaseIterable {
  /// The file is not strict UTF-8; it is never written.
  case notUTF8 = "not_utf8"
  /// The new URL would not read back as one URL in this spot.
  case unsafeTarget = "unsafe_target"
}

/// A site a rule matched but that is left as it is.
public struct RewriteSkip: Equatable, Sendable {
  public let line: Int
  public let column: Int
  public let oldText: String
  public let newURL: String
  public let ruleIndex: Int
  public let reason: RewriteSkipReason
}

public struct RewriteTarget: Equatable, Sendable {
  public let url: String
  /// The catalog asset the old URL resolves to, when one does.
  public let expectedSHA256: String?
  /// The old URLs rewritten to this one, sorted.
  public let oldURLs: [String]

  public init(url: String, expectedSHA256: String?, oldURLs: [String] = []) {
    self.url = url
    self.expectedSHA256 = expectedSHA256
    self.oldURLs = oldURLs
  }
}

public struct ProtocolRelativeHit: Equatable, Sendable {
  public let sourceLabel: String
  public let path: String
  public let line: Int
  public let host: String

  public init(sourceLabel: String, path: String, line: Int, host: String) {
    self.sourceLabel = sourceLabel
    self.path = path
    self.line = line
    self.host = host
  }
}

public struct RewriteSummary: Equatable, Sendable {
  public let files: Int
  public let edits: Int
  /// Edits per rule, indexed like the rules.
  public let editsByRule: [Int]
  public let skippedByReason: [RewriteSkipReason: Int]
  public let protocolRelative: Int
}

public enum RewritePlanError: Error, Equatable, CustomStringConvertible {
  case invalidRules([RewriteRuleProblem])

  public var description: String {
    switch self {
    case let .invalidRules(problems):
      return problems.map(\.description).joined(separator: "\n")
    }
  }
}

public enum RewritePlanner {
  /// Plans against the project's sources, resolving old URLs to catalog
  /// assets through every backend's current and retired prefixes.
  public static func plan(
    project slug: String,
    rules: [RewriteRule],
    database: CatalogDatabasePool,
    git: GitStatusProviding = GitStatusProvider()
  ) throws -> RewritePlan {
    let problems = RewriteRules.validate(rules)
    guard problems.isEmpty else { throw RewritePlanError.invalidRules(problems) }
    let (sources, backends) = try database.read { db in
      guard let project = try Project.filter(Column("slug") == slug).fetchOne(db) else {
        throw CatalogConfigurationError.projectNotFound(slug)
      }
      let backends = try Backend.order(Column("id")).fetchAll(db).map { backend in
        UsageScanBackend(
          backend: backend,
          retiredPrefixes: try CatalogDomains.oldPrefixes(backendID: backend.id ?? -1, in: db))
      }
      return (ProjectSettings(meta: project.meta).sources, backends)
    }
    var compiledList: [(backendID: Int64, urlPrefix: String, matchKeyLength: Int)] = []
    for scanBackend in backends {
      let backendID = scanBackend.backend.id ?? -1
      compiledList.append((backendID, scanBackend.backend.urlPrefix, 0))
      for retired in scanBackend.retiredPrefixes {
        compiledList.append((backendID, retired, 0))
      }
    }
    let compiledDomains = URLResolver.CompiledDomains(prefixes: compiledList)
    return try planValidated(project: slug, sources: sources, rules: rules, git: git) { oldURLs in
      guard !oldURLs.isEmpty, !backends.isEmpty else { return [:] }
      var keysByBackend: [Int64: Set<String>] = [:]
      var matchesByURL: [String: [(backendID: Int64, key: String)]] = [:]
      for url in oldURLs {
        let matches = compiledDomains.matches(url)
        if !matches.isEmpty {
          matchesByURL[url] = matches
          for match in matches {
            keysByBackend[match.backendID, default: []].insert(match.key)
          }
        }
      }
      guard !keysByBackend.isEmpty else { return [:] }
      var shaByBackendKey: [Int64: [String: String]] = [:]
      try database.read { db in
        for (backendID, keys) in keysByBackend {
          var map: [String: String] = [:]
          try CatalogAssets.forEachChunk(Array(keys)) { chunk, placeholders in
            let rows = try Row.fetchAll(
              db,
              sql: """
                SELECT key, sha256 FROM asset
                WHERE backend_id = ? AND key IN (\(placeholders))
                """,
              arguments: StatementArguments([backendID] + chunk))
            for row in rows {
              let key: String = row["key"]
              if map[key] == nil {
                map[key] = row["sha256"]
              }
            }
          }
          if !map.isEmpty {
            shaByBackendKey[backendID] = map
          }
        }
      }
      var result: [String: String] = [:]
      result.reserveCapacity(matchesByURL.count)
      for (url, matches) in matchesByURL {
        for match in matches {
          if let sha = shaByBackendKey[match.backendID]?[match.key] {
            result[url] = sha
            break
          }
        }
      }
      return result
    }
  }

  /// Plans against `sources`. `assetSHA256` maps an old URL to the sha256
  /// of the catalog asset it names.
  public static func plan(
    project slug: String,
    sources: [ProjectSource],
    rules: [RewriteRule],
    git: GitStatusProviding,
    assetSHA256: (String) -> String? = { _ in nil }
  ) throws -> RewritePlan {
    let problems = RewriteRules.validate(rules)
    guard problems.isEmpty else { throw RewritePlanError.invalidRules(problems) }
    return try planValidated(project: slug, sources: sources, rules: rules, git: git) { oldURLs in
      var resolved: [String: String] = [:]
      for url in oldURLs {
        if let sha = assetSHA256(url) {
          resolved[url] = sha
        }
      }
      return resolved
    }
  }

  private static func planValidated(
    project slug: String,
    sources: [ProjectSource],
    rules: [RewriteRule],
    git: GitStatusProviding,
    resolveSHA256: ([String]) throws -> [String: String]
  ) throws -> RewritePlan {
    guard !sources.isEmpty else { throw UsageScanError.noSources(slug) }
    let compiledRules = CompiledRewriteRules(rules)
    let hosts = Set(rules.compactMap { URLComponents(string: $0.from)?.host?.lowercased() }).sorted()
    let hostMatchers = hosts.map(HostMatcher.init)
    var states: [RewriteSourceState] = []
    var files: [RewriteFilePlan] = []
    var protocolRelative: [ProtocolRelativeHit] = []
    var targetURLs = Set<String>()
    var targetCandidateOldURLs: [String: [String]] = [:]
    var targetSeenOldURLs: [String: Set<String>] = [:]
    var targetOldURLs: [String: Set<String>] = [:]
    var orderedUniqueOldURLs: [String] = []
    var seenAllOldURLs = Set<String>()
    // A command source's content is not on this Mac: there is nothing to
    // rewrite.
    for source in sources where source.kind == .folder {
      let root = URL(fileURLWithPath: source.path, isDirectory: true)
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        throw UsageScanError.sourceNotFound(label: source.label, path: source.path)
      }
      states.append(RewriteSourceState(label: source.label, path: source.path, git: git.status(of: root)))
      for walked in try UsageScanner.walkFiles(root, source: source) {
        guard let data = try UsageScanner.readData(walked.url, knownSize: walked.fileSize) else {
          continue
        }
        let planned = planFile(data, rules: compiledRules, hostMatchers: hostMatchers)
        if !planned.protocolRelative.isEmpty {
          protocolRelative.reserveCapacity(protocolRelative.count + planned.protocolRelative.count)
          for hit in planned.protocolRelative {
            protocolRelative.append(
              ProtocolRelativeHit(
                sourceLabel: source.label, path: walked.relativePath, line: hit.line, host: hit.host))
          }
        }
        guard !planned.edits.isEmpty || !planned.skips.isEmpty else { continue }
        for edit in planned.edits {
          targetURLs.insert(edit.newURL)
          if targetSeenOldURLs[edit.newURL, default: []].insert(edit.decodedOld).inserted {
            targetCandidateOldURLs[edit.newURL, default: []].append(edit.decodedOld)
          }
          if seenAllOldURLs.insert(edit.decodedOld).inserted {
            orderedUniqueOldURLs.append(edit.decodedOld)
          }
          targetOldURLs[edit.newURL, default: []].insert(edit.decodedOld)
        }
        files.append(
          RewriteFilePlan(
            sourceLabel: source.label, path: walked.relativePath, absolutePath: walked.url.path,
            originalSHA256: Hashing.sha256(of: data), edits: planned.edits.map(\.edit),
            skips: planned.skips, newContent: planned.newContent, originalContent: data))
      }
    }
    let resolvedSHA = try resolveSHA256(orderedUniqueOldURLs)
    var targetSHA256: [String: String] = [:]
    for newURL in targetURLs {
      for oldURL in targetCandidateOldURLs[newURL] ?? [] {
        if let sha = resolvedSHA[oldURL] {
          targetSHA256[newURL] = sha
          break
        }
      }
    }
    var editsByRule = Array(repeating: 0, count: rules.count)
    var skipped: [RewriteSkipReason: Int] = [:]
    for file in files {
      for edit in file.edits { editsByRule[edit.ruleIndex] += 1 }
      for skip in file.skips { skipped[skip.reason, default: 0] += 1 }
    }
    return RewritePlan(
      project: slug, rules: rules, sources: states, files: files,
      targets: targetURLs.sorted().map {
        RewriteTarget(
          url: $0, expectedSHA256: targetSHA256[$0], oldURLs: (targetOldURLs[$0] ?? []).sorted())
      },
      protocolRelative: protocolRelative,
      summary: RewriteSummary(
        files: files.filter { !$0.edits.isEmpty }.count,
        edits: editsByRule.reduce(0, +),
        editsByRule: editsByRule,
        skippedByReason: skipped,
        protocolRelative: protocolRelative.count))
  }

  // MARK: - One file

  struct PlannedEdit {
    let edit: RewriteEdit
    let decodedOld: String
    let newURL: String
  }

  struct PlannedFile {
    var edits: [PlannedEdit] = []
    var skips: [RewriteSkip] = []
    var newContent: Data?
    var protocolRelative: [(line: Int, host: String)] = []
  }

  private struct HostMatcher: Sendable {
    let host: String
    let needleLowerASCII: [UInt8]?
    let needleString: String

    init(_ host: String) {
      self.host = host
      let needle = "//" + host + "/"
      self.needleString = needle
      if host.utf8.allSatisfy({ $0 < 0x80 }) {
        self.needleLowerASCII = Array(needle.asciiLowercased.utf8)
      } else {
        self.needleLowerASCII = nil
      }
    }
  }

  /// The edits for one file's bytes. A file that is not strict UTF-8 gets
  /// no edits; the sites a rule would match in its lenient decoding are
  /// reported as `not_utf8` skips.
  static func planFile(_ data: Data, rules: [RewriteRule], hosts: [String]) -> PlannedFile {
    planFile(data, rules: CompiledRewriteRules(rules), hostMatchers: hosts.map(HostMatcher.init))
  }

  private static func planFile(
    _ data: Data, rules: CompiledRewriteRules, hostMatchers: [HostMatcher]
  ) -> PlannedFile {
    guard UsageScanner.containsDoubleSlash(data) else { return PlannedFile() }

    let strict = isStrictUTF8(data)
    var result = PlannedFile()

    if strict {
      data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        let count = raw.count
        var pos = 0
        var lineNumber = 1
        while pos < count - 1,
          let hit = UsageScanner.findDoubleSlash(in: base, count: count, from: pos)
        {
          var lineStart = pos
          var scan = pos
          while scan < hit {
            let remaining = hit - scan
            guard let nlPtr = memchr(base.advanced(by: scan), 0x0A, remaining) else { break }
            let nlOffset = base.distance(to: nlPtr.assumingMemoryBound(to: UInt8.self))
            lineNumber += 1
            lineStart = nlOffset + 1
            scan = lineStart
          }
          let rawLineEnd: Int
          if let nlPtr = memchr(base.advanced(by: hit), 0x0A, count - hit) {
            rawLineEnd = base.distance(to: nlPtr.assumingMemoryBound(to: UInt8.self))
          } else {
            rawLineEnd = count
          }
          let contentEnd =
            (rawLineEnd > lineStart && base[rawLineEnd - 1] == 0x0D) ? rawLineEnd - 1 : rawLineEnd
          let slice = UnsafeBufferPointer(
            start: base.advanced(by: lineStart), count: contentEnd - lineStart)
          let lineString = String(decoding: slice, as: UTF8.self)
          processLine(
            lineString[...], lineNumber: lineNumber, lineStartByte: lineStart, strict: true,
            rules: rules, hostMatchers: hostMatchers, into: &result)
          guard rawLineEnd < count else { break }
          pos = rawLineEnd + 1
          lineNumber += 1
        }
      }
    } else {
      let text = String(decoding: data, as: UTF8.self)
      for (index, line) in UsageScanner.lines(of: text).enumerated() {
        let hasDoubleSlash = line.utf8.withContiguousStorageIfAvailable { buf -> Bool in
          guard let base = buf.baseAddress, buf.count >= 2 else { return false }
          return UsageScanner.findDoubleSlash(in: base, count: buf.count, from: 0) != nil
        } ?? line.contains("//")
        guard hasDoubleSlash else { continue }
        processLine(
          line, lineNumber: index + 1, lineStartByte: 0, strict: false,
          rules: rules, hostMatchers: hostMatchers, into: &result)
      }
    }

    if !result.edits.isEmpty {
      var content = Data()
      content.reserveCapacity(data.count)
      var cursor = 0
      for edit in result.edits.map(\.edit) {
        content.append(data[data.startIndex + cursor..<data.startIndex + edit.byteRange.lowerBound])
        content.append(contentsOf: edit.newText.utf8)
        cursor = edit.byteRange.upperBound
      }
      content.append(data[(data.startIndex + cursor)...])
      result.newContent = content
    }
    return result
  }

  private static func processLine(
    _ line: Substring,
    lineNumber: Int,
    lineStartByte: Int,
    strict: Bool,
    rules: CompiledRewriteRules,
    hostMatchers: [HostMatcher],
    into result: inout PlannedFile
  ) {
    // Where a protocol-relative URL needs no work by hand.
    var handled = Set<Substring.Index>()
    for span in UsageScanner.urlSpans(in: line) {
      guard let match = rules.match(span.url) else { continue }
      // A protocol-relative URL stays one.
      let replacement = span.protocolRelative ? protocolRelative(match.url) : match.url
      // A move between schemes leaves it as it is.
      if span.protocolRelative, replacement == span.url {
        handled.insert(span.range.lowerBound)
        continue
      }
      let column = line.distance(from: line.startIndex, to: span.range.lowerBound) + 1
      func skip(_ reason: RewriteSkipReason) -> RewriteSkip {
        RewriteSkip(
          line: lineNumber, column: column, oldText: span.literal, newURL: match.url,
          ruleIndex: match.index, reason: reason)
      }
      guard strict else {
        result.skips.append(skip(.notUTF8))
        continue
      }
      guard let newText = writtenText(for: replacement, replacing: span, in: line) else {
        result.skips.append(skip(.unsafeTarget))
        continue
      }
      let start = lineStartByte + line.utf8.distance(from: line.startIndex, to: span.range.lowerBound)
      let end = lineStartByte + line.utf8.distance(from: line.startIndex, to: span.range.upperBound)
      result.edits.append(
        PlannedEdit(
          edit: RewriteEdit(
            line: lineNumber, column: column, oldText: span.literal, newText: newText,
            ruleIndex: match.index, byteRange: start..<end),
          decodedOld: span.url, newURL: match.url))
      handled.insert(span.range.lowerBound)
    }
    for matcher in hostMatchers {
      let count = protocolRelativeCount(in: line, matcher: matcher, besides: handled)
      if count > 0 {
        for _ in 0..<count {
          result.protocolRelative.append((lineNumber, matcher.host))
        }
      }
    }
  }

  private static func isStrictUTF8(_ data: Data) -> Bool {
    let isASCII = data.withUnsafeBytes { raw -> Bool in
      guard let ptr = raw.baseAddress else { return true }
      let count = raw.count
      var i = 0
      while i + 8 <= count {
        let word = ptr.loadUnaligned(fromByteOffset: i, as: UInt64.self)
        if (word & 0x8080_8080_8080_8080) != 0 { return false }
        i += 8
      }
      let bytes = ptr.assumingMemoryBound(to: UInt8.self)
      while i < count {
        if bytes[i] >= 0x80 { return false }
        i += 1
      }
      return true
    }
    if isASCII { return true }
    return String(bytes: data, encoding: .utf8) != nil
  }

  /// The text that puts `url` where `span` is, written the way the original
  /// was (`&amp;` kept, `<…>` kept by leaving the brackets alone), or nil
  /// when the line would not read back as `url` in that spot.
  static func writtenText(for url: String, replacing span: URLSpan, in line: Substring) -> String? {
    let text = span.literal.contains("&amp;") ? url.replacingOccurrences(of: "&", with: "&amp;") : url
    let prefix = line[..<span.range.lowerBound]
    let rewritten = String(prefix) + text + String(line[span.range.upperBound...])
    let offset = prefix.utf8.count
    let readBack = UsageScanner.urlSpans(in: rewritten[...]).first {
      rewritten.utf8.distance(from: rewritten.startIndex, to: $0.range.lowerBound) == offset
    }
    guard let readBack, readBack.literal == text, readBack.url == url,
      readBack.angled == span.angled
    else { return nil }
    return text
  }

  /// `url` from its `//` on.
  static func protocolRelative(_ url: String) -> String {
    url.range(of: "//").map { String(url[$0.lowerBound...]) } ?? url
  }

  /// Occurrences of `//host/` (host without regard to case) not preceded
  /// by `:`, leaving out those that start at one of `handled`.
  static func protocolRelativeCount(
    in line: Substring, host: String, besides handled: Set<Substring.Index> = []
  ) -> Int {
    protocolRelativeCount(in: line, matcher: HostMatcher(host), besides: handled)
  }

  private static func protocolRelativeCount(
    in line: Substring, matcher: HostMatcher, besides handled: Set<Substring.Index>
  ) -> Int {
    guard let needle = matcher.needleLowerASCII else {
      var count = 0
      var rest = line[...]
      while let found = rest.range(of: matcher.needleString, options: .caseInsensitive) {
        if !handled.contains(found.lowerBound),
          found.lowerBound == line.startIndex || line[line.index(before: found.lowerBound)] != ":"
        {
          count += 1
        }
        rest = line[found.upperBound...]
      }
      return count
    }

    let utf8 = line.utf8
    let needleLen = needle.count
    guard utf8.count >= needleLen else { return 0 }
    var count = 0
    var idx = utf8.startIndex
    let limitOffset = utf8.count - needleLen
    var offset = 0
    while offset <= limitOffset {
      if utf8[idx] == UInt8(ascii: "/"), utf8[utf8.index(after: idx)] == UInt8(ascii: "/") {
        var matched = true
        var scanIdx = utf8.index(idx, offsetBy: 2)
        for needleByte in needle.dropFirst(2) {
          let b = utf8[scanIdx]
          let lower = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
          if lower != needleByte {
            matched = false
            break
          }
          scanIdx = utf8.index(after: scanIdx)
        }
        if matched {
          let precedingIsColon =
            idx != utf8.startIndex && utf8[utf8.index(before: idx)] == UInt8(ascii: ":")
          if !precedingIsColon, !handled.contains(idx) {
            count += 1
          }
          idx = scanIdx
          offset += needleLen
          continue
        }
      }
      idx = utf8.index(after: idx)
      offset += 1
    }
    return count
  }
}

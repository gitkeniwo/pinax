import Foundation

/// One URL rewrite. `exact` replaces one whole decoded
/// URL, query and fragment included; `prefix` moves everything under one
/// URL prefix to another, carrying the rest of the URL across unchanged.
public enum RewriteRule: Equatable, Hashable, Sendable {
  case exact(from: String, to: String)
  case prefix(from: String, to: String)

  public var from: String {
    switch self {
    case let .exact(from, _), let .prefix(from, _): return from
    }
  }

  public var to: String {
    switch self {
    case let .exact(_, to), let .prefix(_, to): return to
    }
  }

  public var isPrefix: Bool {
    if case .prefix = self { return true }
    return false
  }

  /// `url` rewritten by this rule, or nil when the rule does not match it.
  public func rewrite(_ url: String) -> String? {
    switch self {
    case let .exact(from, to):
      return url == from ? to : nil
    case let .prefix(from, to):
      let base = RewriteRules.trimmingTrailingSlashes(from)
      guard let remainder = RewriteRules.remainder(of: url, under: base) else { return nil }
      return RewriteRules.trimmingTrailingSlashes(to) + remainder
    }
  }
}

/// Why a rule table cannot be planned with.
public enum RewriteRuleProblem: Equatable, Sendable, CustomStringConvertible {
  case empty
  /// Two rules of the same kind with the same `from` (prefixes compared by
  /// `DomainKey`'s rule).
  case duplicateFrom(String)
  case unchanged(index: Int)
  /// `from` or `to` is not an absolute http(s) URL with a host (an exact
  /// rule's `from` may also be `//host/…`); a prefix rule's URLs also may
  /// not carry a query or fragment.
  case notHTTPURL(index: Int, url: String)
  /// What rule `index` writes would be matched again by rule `by`.
  case chained(index: Int, by: Int)

  public var description: String {
    switch self {
    case .empty:
      return "No rewrite rules."
    case let .duplicateFrom(from):
      return "More than one rule rewrites \(from)."
    case let .unchanged(index):
      return "Rule \(index + 1) rewrites a URL to itself."
    case let .notHTTPURL(index, url):
      return "Rule \(index + 1): \(url) is not an absolute http(s) URL."
    case let .chained(index, by):
      return "Rule \(index + 1) writes URLs that rule \(by + 1) would rewrite again."
    }
  }
}

/// Pre-compiled lookup table for `[RewriteRule]` matching in O(1) for exact
/// rules and O(prefixes for host) for prefix rules.
struct CompiledRewriteRules: Sendable {
  private struct PrefixRule: Sendable {
    let index: Int
    let baseOrigin: String
    let baseRestBytes: [UInt8]
    let trimmedTo: String
    let normalizedLength: Int
  }

  private let exactByFrom: [String: (index: Int, to: String)]
  private let prefixesByAuthority: [String: [PrefixRule]]
  private let emptyAuthorityPrefixes: [PrefixRule]
  let hasPrefixRules: Bool

  init(_ rules: [RewriteRule]) {
    var exact: [String: (index: Int, to: String)] = [:]
    var grouped: [String: [PrefixRule]] = [:]
    var emptyAuth: [PrefixRule] = []
    var anyPrefix = false

    for (index, rule) in rules.enumerated() {
      switch rule {
      case let .exact(from, to):
        if exact[from] == nil {
          exact[from] = (index, to)
        }
      case let .prefix(from, to):
        anyPrefix = true
        let base = RewriteRules.trimmingTrailingSlashes(from)
        let parts = DomainKey.split(base)
        let entry = PrefixRule(
          index: index,
          baseOrigin: parts.origin,
          baseRestBytes: Array(parts.rest.utf8),
          trimmedTo: RewriteRules.trimmingTrailingSlashes(to),
          normalizedLength: parts.origin.utf8.count + parts.rest.utf8.count)
        let auth = RewriteRules.authority(ofNormalizedOrigin: parts.origin)
        if auth.isEmpty {
          emptyAuth.append(entry)
        } else {
          grouped[auth, default: []].append(entry)
        }
      }
    }

    for key in grouped.keys {
      grouped[key]?.sort { lhs, rhs in
        if lhs.normalizedLength != rhs.normalizedLength {
          return lhs.normalizedLength > rhs.normalizedLength
        }
        return lhs.index < rhs.index
      }
    }
    emptyAuth.sort { lhs, rhs in
      if lhs.normalizedLength != rhs.normalizedLength {
        return lhs.normalizedLength > rhs.normalizedLength
      }
      return lhs.index < rhs.index
    }

    self.exactByFrom = exact
    self.prefixesByAuthority = grouped
    self.emptyAuthorityPrefixes = emptyAuth
    self.hasPrefixRules = anyPrefix
  }

  func match(_ url: String) -> (index: Int, url: String)? {
    if let hit = exactByFrom[url] {
      return (hit.index, hit.to)
    }
    guard hasPrefixRules else { return nil }

    let link = DomainKey.split(url)
    let auth = RewriteRules.authority(ofNormalizedOrigin: link.origin)
    if let bucket = prefixesByAuthority[auth],
      let found = Self.bestPrefixMatch(link: link, in: bucket)
    {
      return found
    }
    if !emptyAuthorityPrefixes.isEmpty,
      let found = Self.bestPrefixMatch(link: link, in: emptyAuthorityPrefixes)
    {
      return found
    }
    return nil
  }

  private static func bestPrefixMatch(
    link: (origin: String, rest: Substring),
    in entries: [PrefixRule]
  ) -> (index: Int, url: String)? {
    let path = link.rest.utf8
    for entry in entries {
      guard DomainKey.linkOrigin(link.origin, isOn: entry.baseOrigin) else { continue }
      guard path.count > entry.baseRestBytes.count, path.starts(with: entry.baseRestBytes) else {
        continue
      }
      let end = path.index(path.startIndex, offsetBy: entry.baseRestBytes.count)
      guard path[end] == UInt8(ascii: "/") else { continue }
      return (entry.index, entry.trimmedTo + String(link.rest[end...]))
    }
    return nil
  }
}

public enum RewriteRules {
  /// Every problem in `rules`, in rule order; empty means the table is
  /// usable.
  public static func validate(_ rules: [RewriteRule]) -> [RewriteRuleProblem] {
    guard !rules.isEmpty else { return [.empty] }
    var problems: [RewriteRuleProblem] = []
    var seen = Set<String>()
    var reported = Set<String>()

    struct ExactInfo {
      let index: Int
      let from: String
      let to: String
      let fromParts: (origin: String, restBytes: [UInt8])
      let fromAuthority: String
    }
    struct PrefixInfo {
      let index: Int
      let writtenTo: String
      let toParts: (origin: String, restBytes: [UInt8])
      let toAuthority: String
      let caughtFrom: String
      let fromParts: (origin: String, restBytes: [UInt8])
      let fromAuthority: String
    }

    var exactInfos: [ExactInfo] = []
    var prefixInfos: [PrefixInfo] = []
    var exactFirstIndexByFrom: [String: Int] = [:]
    var exactByFromAuthority: [String: [ExactInfo]] = [:]
    var prefixByFromAuthority: [String: [PrefixInfo]] = [:]

    for (index, rule) in rules.enumerated() {
      // An exact rule names one URL as the page writes it, so its `from`
      // may be protocol-relative.
      let from =
        !rule.isPrefix && URLResolver.isProtocolRelative(rule.from) ? "https:" + rule.from : rule.from
      for (url, checked) in [(rule.from, from), (rule.to, rule.to)]
      where !isHTTPURL(checked, bare: rule.isPrefix) {
        problems.append(.notHTTPURL(index: index, url: url))
      }
      let normFrom: String
      let normTo: String
      if rule.isPrefix {
        let trimmedFrom = trimmingTrailingSlashes(rule.from)
        let fromParts = DomainKey.split(trimmedFrom)
        normFrom = fromParts.origin + fromParts.rest

        let trimmedTo = trimmingTrailingSlashes(rule.to)
        let toParts = DomainKey.split(trimmedTo)
        normTo = toParts.origin + toParts.rest

        let info = PrefixInfo(
          index: index,
          writtenTo: trimmedTo,
          toParts: (toParts.origin, Array(toParts.rest.utf8)),
          toAuthority: authority(ofNormalizedOrigin: toParts.origin),
          caughtFrom: trimmedFrom,
          fromParts: (fromParts.origin, Array(fromParts.rest.utf8)),
          fromAuthority: authority(ofNormalizedOrigin: fromParts.origin))
        prefixInfos.append(info)
        prefixByFromAuthority[info.fromAuthority, default: []].append(info)
      } else {
        normFrom = normalized(rule.from, prefix: false)
        normTo = normalized(rule.to, prefix: false)
        let fromParts = DomainKey.split(rule.from)
        let info = ExactInfo(
          index: index,
          from: rule.from,
          to: rule.to,
          fromParts: (fromParts.origin, Array(fromParts.rest.utf8)),
          fromAuthority: authority(ofNormalizedOrigin: fromParts.origin))
        exactInfos.append(info)
        if exactFirstIndexByFrom[rule.from] == nil {
          exactFirstIndexByFrom[rule.from] = index
        }
        exactByFromAuthority[info.fromAuthority, default: []].append(info)
      }

      let identity = (rule.isPrefix ? "p " : "e ") + normFrom
      if !seen.insert(identity).inserted, reported.insert(identity).inserted {
        problems.append(.duplicateFrom(rule.from))
      }
      if normFrom == normTo {
        problems.append(.unchanged(index: index))
      }
    }
    guard problems.isEmpty else { return problems }

    // Find earliest chaining rule in rule order for each rule using host-indexed lookups.
    var chainedBy = [Int?](repeating: nil, count: rules.count)
    for info in exactInfos {
      var best: Int? = exactFirstIndexByFrom[info.to]
      if !prefixInfos.isEmpty {
        let toParts = DomainKey.split(info.to)
        let toAuth = authority(ofNormalizedOrigin: toParts.origin)
        let toRestBytes = Array(toParts.rest.utf8)
        for prefix in prefixByFromAuthority[toAuth] ?? [] {
          if let currentBest = best, prefix.index >= currentBest { break }
          if isUnder(
            linkOrigin: toParts.origin, linkRest: toRestBytes,
            baseOrigin: prefix.fromParts.origin, baseRest: prefix.fromParts.restBytes)
          {
            best = prefix.index
            break
          }
        }
      }
      chainedBy[info.index] = best
    }

    for info in prefixInfos {
      var best: Int?
      for exact in exactByFromAuthority[info.toAuthority] ?? [] {
        if isUnder(
          linkOrigin: exact.fromParts.origin, linkRest: exact.fromParts.restBytes,
          baseOrigin: info.toParts.origin, baseRest: info.toParts.restBytes)
        {
          best = exact.index
          break
        }
      }
      let writtenSlash = Array((info.toParts.restBytes + [UInt8(ascii: "/")]))
      for other in prefixByFromAuthority[info.toAuthority] ?? [] {
        if let currentBest = best, other.index >= currentBest { break }
        let caughtSlash = Array((other.fromParts.restBytes + [UInt8(ascii: "/")]))
        let writtenUnderCaught = isUnder(
          linkOrigin: info.toParts.origin, linkRest: writtenSlash,
          baseOrigin: other.fromParts.origin, baseRest: other.fromParts.restBytes)
        let caughtUnderWritten = isUnder(
          linkOrigin: other.fromParts.origin, linkRest: caughtSlash,
          baseOrigin: info.toParts.origin, baseRest: info.toParts.restBytes)
        if writtenUnderCaught || caughtUnderWritten {
          best = other.index
          break
        }
      }
      chainedBy[info.index] = best
    }

    for index in rules.indices {
      if let by = chainedBy[index] {
        problems.append(.chained(index: index, by: by))
      }
    }
    return problems
  }

  /// The rule that rewrites `url` and what it writes: an exact rule first,
  /// then the prefix rule with the longest `from`.
  public static func match(_ url: String, in rules: [RewriteRule]) -> (index: Int, url: String)? {
    if let index = rules.firstIndex(where: { !$0.isPrefix && $0.from == url }) {
      return (index, rules[index].to)
    }
    var best: (index: Int, url: String, length: Int)?
    for (index, rule) in rules.enumerated() where rule.isPrefix {
      let length = normalized(rule.from, prefix: true).count
      if let rewritten = rule.rewrite(url), length > best?.length ?? -1 {
        best = (index, rewritten, length)
      }
    }
    return best.map { ($0.index, $0.url) }
  }

  // MARK: - Helpers

  private static func isUnder(
    linkOrigin: String, linkRest: [UInt8], baseOrigin: String, baseRest: [UInt8]
  ) -> Bool {
    guard DomainKey.linkOrigin(linkOrigin, isOn: baseOrigin) else { return false }
    guard linkRest.count > baseRest.count, linkRest.starts(with: baseRest) else { return false }
    return linkRest[baseRest.count] == UInt8(ascii: "/")
  }

  static func authority(ofNormalizedOrigin origin: String) -> String {
    if origin.hasPrefix("//") {
      return String(origin.dropFirst(2))
    }
    if let sep = origin.range(of: "://") {
      return String(origin[sep.upperBound...])
    }
    return ""
  }

  /// Whether `url` is under `prefix` + `/`, by `DomainKey`'s rule: the
  /// scheme and host without case, a default port as no port, the path
  /// exactly. `prefix` has no trailing `/`.
  static func isUnder(_ url: String, prefix: String) -> Bool {
    remainder(of: url, under: prefix) != nil
  }

  /// What `url`, as written, has after `prefix`: from the `/` on. Nil when
  /// `url` is not under it.
  static func remainder(of url: String, under prefix: String) -> Substring? {
    let link = DomainKey.split(url)
    let base = DomainKey.split(prefix)
    guard DomainKey.linkOrigin(link.origin, isOn: base.origin) else { return nil }
    let path = link.rest.utf8
    let basePath = base.rest.utf8
    guard path.count > basePath.count, path.starts(with: basePath) else { return nil }
    let end = path.index(path.startIndex, offsetBy: basePath.count)
    guard path[end] == UInt8(ascii: "/") else { return nil }
    return link.rest[end...]
  }

  static func trimmingTrailingSlashes(_ value: String) -> String {
    var result = value
    while result.last == "/" { result.removeLast() }
    return result
  }

  /// The UTF-8 length of `scheme://authority`, or of `//authority`.
  static func originLength(_ value: String) -> Int {
    let separator = URLResolver.isProtocolRelative(value)
      ? value.range(of: "//") : value.range(of: "://")
    guard let separator else { return 0 }
    let end = value[separator.upperBound...].firstIndex(of: "/") ?? value.endIndex
    return value.utf8.distance(from: value.startIndex, to: end)
  }

  /// An exact rule's `from` matches byte for byte, so only its origin's
  /// case is folded; a prefix is compared as the domain it is.
  private static func normalized(_ url: String, prefix: Bool) -> String {
    if prefix {
      let parts = DomainKey.split(trimmingTrailingSlashes(url))
      return parts.origin + parts.rest
    }
    let cut = url.utf8.index(url.startIndex, offsetBy: originLength(url))
    return String(url[..<cut]).asciiLowercased + url[cut...]
  }

  private static func isHTTPURL(_ url: String, bare: Bool) -> Bool {
    let bytes = Array(url.utf8)
    let isHTTPPrefix =
      bytes.count >= 7 && (bytes[0] | 0x20) == UInt8(ascii: "h")
      && (bytes[1] | 0x20) == UInt8(ascii: "t") && (bytes[2] | 0x20) == UInt8(ascii: "t")
      && (bytes[3] | 0x20) == UInt8(ascii: "p")
      && ((bytes[4] == UInt8(ascii: ":") && bytes[5] == UInt8(ascii: "/")
        && bytes[6] == UInt8(ascii: "/"))
        || (bytes.count >= 8 && (bytes[4] | 0x20) == UInt8(ascii: "s")
          && bytes[5] == UInt8(ascii: ":") && bytes[6] == UInt8(ascii: "/")
          && bytes[7] == UInt8(ascii: "/")))
    guard isHTTPPrefix,
      let components = URLComponents(string: url),
      let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = components.host, !host.isEmpty
    else { return false }
    return !bare || (components.query == nil && components.fragment == nil)
  }
}

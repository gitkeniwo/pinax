import Foundation

public enum URLResolver {
  // Asset keys stay decoded in the catalog. Encoding happens only at the URL boundary.
  public static func url(for asset: Asset, backend: Backend) -> String {
    url(forKey: asset.key, backend: backend)
  }

  /// The backend's base URL without a trailing slash.
  public static func baseURL(urlPrefix: String) -> String {
    urlPrefix.trimmingTrailingSlashes()
  }

  /// A folder prefix's URL under `urlPrefix`, ending with `/`.
  public static func folderURL(prefix: String, urlPrefix: String) -> String {
    let base = baseURL(urlPrefix: urlPrefix)
    let trimmed = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard !trimmed.isEmpty else { return base.isEmpty ? "" : "\(base)/" }
    return "\(base)/\(percentEncodedPath(trimmed[...]))/"
  }

  /// A key's URL under the backend's current prefix.
  public static func url(forKey key: String, backend: Backend) -> String {
    let prefix = backend.urlPrefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return "\(prefix)/\(percentEncodedPath(key[...]))"
  }

  /// `rawURL` as something that can be fetched or opened: a
  /// protocol-relative `//host/…` gets `https:`, anything else is read as
  /// written. Every request made for a URL found on a page goes through here.
  public static func fetchURL(_ rawURL: String) -> URL? {
    URL(string: isProtocolRelative(rawURL) ? "https:" + rawURL : rawURL)
  }

  /// Whether `url` is written without a scheme, as `//host/…`.
  static func isProtocolRelative(_ url: some StringProtocol) -> Bool {
    url.hasPrefix("//")
  }

  public static func key(
    from rawURL: String,
    backend: Backend,
    retiredPrefixes: [String] = []
  ) -> String? {
    guard let raw = absoluteURL(rawURL) else { return nil }

    for candidate in [backend.urlPrefix] + retiredPrefixes {
      if let key = key(from: raw, under: candidate) {
        return key
      }
    }
    return nil
  }

  /// The domain `rawURL` is on, whichever backend it belongs to, and the
  /// object key it names there. The domain with the longest `matchKey` wins,
  /// so a prefix with a path is preferred to the bare host above it.
  public static func resolve(
    _ rawURL: String, domains: [CatalogDomain]
  ) -> (backendID: Int64, key: String)? {
    matches(rawURL, domains: domains).first
  }

  /// `resolve`, with every backend that shares the winning domain, in the
  /// order of `domains`.
  static func matches(
    _ rawURL: String, domains: [CatalogDomain]
  ) -> [(backendID: Int64, key: String)] {
    guard let raw = absoluteURL(rawURL) else { return [] }
    var best: [(backendID: Int64, key: String)] = []
    var longest = -1
    for domain in domains {
      let length = domain.matchKey.utf8.count
      guard length >= longest, let key = key(from: raw, under: domain.urlPrefix) else { continue }
      if length > longest {
        best = []
        longest = length
      }
      best.append((domain.backendID, key))
    }
    return best
  }

  /// Pre-parsed domain prefixes grouped by lowercased host for high-throughput
  /// URL matching without per-URL `URLComponents` allocations.
  public struct CompiledDomains: Sendable {
    private struct Entry: Sendable {
      let backendID: Int64
      let schemeLower: String?
      let effectivePort: Int?
      let namedPort: Int?
      let boundaryBytes: [UInt8]
      let matchKeyLength: Int
      let order: Int
    }

    private let byHost: [String: [Entry]]
    public let isEmpty: Bool

    public init(domains: [CatalogDomain]) {
      self.init(prefixes: domains.map { ($0.backendID, $0.urlPrefix, $0.matchKey.utf8.count) })
    }

    public init(backends: [UsageScanBackend]) {
      var list: [(backendID: Int64, urlPrefix: String, matchKeyLength: Int)] = []
      list.reserveCapacity(backends.count * 2)
      for item in backends {
        let backendID = item.backend.id ?? -1
        list.append((backendID, item.backend.urlPrefix, item.backend.urlPrefix.utf8.count))
        for retired in item.retiredPrefixes {
          list.append((backendID, retired, retired.utf8.count))
        }
      }
      self.init(prefixes: list)
    }

    public init(prefixes: [(backendID: Int64, urlPrefix: String, matchKeyLength: Int)]) {
      var grouped: [String: [Entry]] = [:]
      for (index, item) in prefixes.enumerated() {
        guard let parsed = URLComponents(string: item.urlPrefix),
          let host = parsed.host, !host.isEmpty
        else { continue }
        let hostLower = host.lowercased()
        let schemeLower = parsed.scheme?.lowercased()
        let effectivePort = parsed.port ?? schemeLower.flatMap { DomainKey.defaultPort($0) }
        let standard = schemeLower.flatMap { DomainKey.defaultPort($0) }
        let namedPort = parsed.port == standard ? nil : parsed.port
        let prefixPath = parsed.path.trimmingTrailingSlashes()
        let boundary = prefixPath.isEmpty ? "/" : prefixPath + "/"
        grouped[hostLower, default: []].append(
          Entry(
            backendID: item.backendID,
            schemeLower: schemeLower,
            effectivePort: effectivePort,
            namedPort: namedPort,
            boundaryBytes: Array(boundary.utf8),
            matchKeyLength: item.matchKeyLength,
            order: index))
      }
      for key in grouped.keys {
        grouped[key]?.sort {
          if $0.matchKeyLength != $1.matchKeyLength {
            return $0.matchKeyLength > $1.matchKeyLength
          }
          return $0.order < $1.order
        }
      }
      self.byHost = grouped
      self.isEmpty = grouped.isEmpty
    }

    public func contains(_ rawURL: String) -> Bool {
      guard !isEmpty else { return false }
      return matchFast(rawURL, collectAll: false, needKey: false).first != nil
    }

    public func resolve(_ rawURL: String) -> (backendID: Int64, key: String)? {
      guard !isEmpty else { return nil }
      return matchFast(rawURL, collectAll: false, needKey: true).first
    }

    public func matches(_ rawURL: String) -> [(backendID: Int64, key: String)] {
      guard !isEmpty else { return [] }
      return matchFast(rawURL, collectAll: true, needKey: true)
    }

    private func matchFast(
      _ rawURL: String, collectAll: Bool, needKey: Bool
    ) -> [(backendID: Int64, key: String)] {
      let utf8 = rawURL.utf8
      if let fast = utf8.withContiguousStorageIfAvailable({ buf -> [(Int64, String)]? in
        parseAndMatchASCII(buf, rawURL: rawURL, collectAll: collectAll, needKey: needKey)
      }), let resolved = fast {
        return resolved
      }
      return matchWithComponents(rawURL, collectAll: collectAll, needKey: needKey)
    }

    private func parseAndMatchASCII(
      _ buf: UnsafeBufferPointer<UInt8>,
      rawURL: String,
      collectAll: Bool,
      needKey: Bool
    ) -> [(backendID: Int64, key: String)]? {
      let count = buf.count
      guard count >= 4 else { return [] }

      let schemeLower: String?
      var authStart: Int

      if buf[0] == UInt8(ascii: "/"), buf[1] == UInt8(ascii: "/") {
        if buf[2] == UInt8(ascii: "/") { return [] }
        schemeLower = nil
        authStart = 2
      } else {
        // Parse scheme before `://`
        let first = buf[0]
        guard Self.isASCIILetter(first) else { return nil }
        var i = 1
        var hasUpper = first >= 0x41 && first <= 0x5A
        var foundColon = false
        while i < count {
          let b = buf[i]
          if b == UInt8(ascii: ":") {
            foundColon = true
            break
          }
          if b >= 0x41 && b <= 0x5A {
            hasUpper = true
          } else if !((b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
            || b == UInt8(ascii: "+") || b == UInt8(ascii: "-") || b == UInt8(ascii: "."))
          {
            return nil
          }
          i += 1
        }
        guard foundColon, i + 2 < count,
          buf[i + 1] == UInt8(ascii: "/"), buf[i + 2] == UInt8(ascii: "/")
        else { return nil }
        if !hasUpper {
          if i == 5, buf[0] == 0x68, buf[1] == 0x74, buf[2] == 0x74, buf[3] == 0x70, buf[4] == 0x73
          {
            schemeLower = "https"
          } else if i == 4, buf[0] == 0x68, buf[1] == 0x74, buf[2] == 0x74, buf[3] == 0x70 {
            schemeLower = "http"
          } else {
            schemeLower = String(decoding: buf[0..<i], as: UTF8.self)
          }
        } else {
          schemeLower = Self.asciiLowercasedString(buf[0..<i])
        }
        authStart = i + 3
      }

      // Scan authority up to `/`, `?`, `#`, or end.
      var authEnd = authStart
      var portColon: Int?
      var hostHasUpper = false
      while authEnd < count {
        let b = buf[authEnd]
        if b == UInt8(ascii: "/") || b == UInt8(ascii: "?") || b == UInt8(ascii: "#") {
          break
        }
        if b == UInt8(ascii: ":") {
          if portColon != nil { return nil }
          portColon = authEnd
        } else if portColon == nil {
          if b >= 0x41 && b <= 0x5A {
            hostHasUpper = true
          } else if !((b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
            || b == UInt8(ascii: "-") || b == UInt8(ascii: "."))
          {
            return nil
          }
        } else {
          guard b >= 0x30 && b <= 0x39 else { return nil }
        }
        authEnd += 1
      }

      let hostEnd = portColon ?? authEnd
      guard hostEnd > authStart else { return nil }

      var port: Int?
      if let portColon {
        let digitsStart = portColon + 1
        let digitsCount = authEnd - digitsStart
        guard digitsCount > 0, digitsCount <= 5 else { return nil }
        var value = 0
        for idx in digitsStart..<authEnd {
          value = value * 10 + Int(buf[idx] - 0x30)
        }
        guard value > 0, value <= 65535 else { return nil }
        port = value
      }

      let hostLower =
        hostHasUpper
        ? Self.asciiLowercasedString(buf[authStart..<hostEnd])
        : String(decoding: buf[authStart..<hostEnd], as: UTF8.self)
      guard let entries = byHost[hostLower] else {
        // Host does not match any catalog domain; valid scheme/authority guarantees URLResolver returns empty,
        // even if path/query has percent escapes or spaces.
        return []
      }

      // Validate path + query + fragment bytes for fast-path safety (no `%`, spaces, `[`, `]`, non-ASCII).
      var pathEnd = count
      var sawQueryOrFragment = false
      for idx in authEnd..<count {
        let b = buf[idx]
        if !sawQueryOrFragment, b == UInt8(ascii: "?") || b == UInt8(ascii: "#") {
          pathEnd = idx
          sawQueryOrFragment = true
        }
        if !Self.isFastURLBodyByte(b) {
          return nil
        }
      }

      return matchEntries(
        entries,
        schemeLower: schemeLower,
        port: port,
        pathBytes: buf[authEnd..<pathEnd],
        collectAll: collectAll,
        needKey: needKey)
    }

    private func matchWithComponents(
      _ rawURL: String, collectAll: Bool, needKey: Bool
    ) -> [(backendID: Int64, key: String)] {
      guard let raw = URLResolver.absoluteURL(rawURL),
        let hostLower = raw.host?.lowercased(),
        let entries = byHost[hostLower]
      else { return [] }
      let path = raw.path
      return path.utf8.withContiguousStorageIfAvailable { pathBuf in
        matchEntries(
          entries,
          schemeLower: raw.scheme?.lowercased(),
          port: raw.port,
          pathBytes: pathBuf[...],
          collectAll: collectAll,
          needKey: needKey)
      }
        ?? matchEntries(
          entries,
          schemeLower: raw.scheme?.lowercased(),
          port: raw.port,
          pathBytes: Array(path.utf8)[...],
          collectAll: collectAll,
          needKey: needKey)
    }

    private func matchEntries<Bytes: Collection>(
      _ entries: [Entry],
      schemeLower: String?,
      port: Int?,
      pathBytes: Bytes,
      collectAll: Bool,
      needKey: Bool
    ) -> [(backendID: Int64, key: String)] where Bytes.Element == UInt8 {
      var results: [(backendID: Int64, key: String)] = []
      var longest = -1
      let pathCount = pathBytes.count
      for entry in entries {
        if longest >= 0, entry.matchKeyLength < longest { break }
        if let scheme = schemeLower {
          guard scheme == entry.schemeLower else { continue }
          let linkEffectivePort = port ?? DomainKey.defaultPort(scheme)
          guard linkEffectivePort == entry.effectivePort else { continue }
        } else {
          let linkNamedPort = (port == 443) ? nil : port
          guard linkNamedPort == entry.namedPort else { continue }
        }
        let boundaryCount = entry.boundaryBytes.count
        guard pathCount > boundaryCount, pathBytes.starts(with: entry.boundaryBytes) else {
          continue
        }
        if !collectAll {
          let key =
            needKey
            ? String(decoding: pathBytes.dropFirst(boundaryCount), as: UTF8.self)
            : ""
          return [(entry.backendID, key)]
        }
        longest = entry.matchKeyLength
        let key =
          needKey
          ? String(decoding: pathBytes.dropFirst(boundaryCount), as: UTF8.self)
          : ""
        results.append((entry.backendID, key))
      }
      return results
    }

    private static func isASCIILetter(_ b: UInt8) -> Bool {
      (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    private static func isFastURLBodyByte(_ b: UInt8) -> Bool {
      // RFC 3986 unreserved + sub-delims + `:/?@#` (excludes `%`, `[`, `]`, spaces, controls, non-ASCII).
      if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) {
        return true
      }
      switch b {
      case UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"),
        UInt8(ascii: "!"), UInt8(ascii: "$"), UInt8(ascii: "&"), UInt8(ascii: "'"),
        UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"),
        UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "="), UInt8(ascii: ":"),
        UInt8(ascii: "/"), UInt8(ascii: "?"), UInt8(ascii: "@"), UInt8(ascii: "#"):
        return true
      default:
        return false
      }
    }

    private static func asciiLowercasedString(_ slice: Slice<UnsafeBufferPointer<UInt8>>) -> String {
      var bytes = [UInt8]()
      bytes.reserveCapacity(slice.count)
      for b in slice {
        bytes.append((b >= 0x41 && b <= 0x5A) ? (b + 32) : b)
      }
      return String(decoding: bytes, as: UTF8.self)
    }
  }

  private static func absoluteURL(_ rawURL: String) -> URLComponents? {
    guard let raw = URLComponents(string: rawURL),
      raw.scheme != nil || isProtocolRelative(rawURL), raw.host?.isEmpty == false
    else { return nil }
    return raw
  }

  private static func key(from raw: URLComponents, under candidate: String) -> String? {
    guard let prefix = URLComponents(string: candidate), sameOrigin(raw, prefix) else {
      return nil
    }
    let prefixPath = prefix.path.trimmingTrailingSlashes()
    let boundary = prefixPath.isEmpty ? "/" : prefixPath + "/"
    guard raw.path.hasPrefix(boundary) else { return nil }
    let key = raw.path.dropFirst(boundary.count)
    return key.isEmpty ? nil : String(key)
  }

  private static func percentEncodedPath(_ path: Substring) -> String {
    let hexadecimal = Array("0123456789ABCDEF".utf8)
    var encoded: [UInt8] = []
    encoded.reserveCapacity(path.utf8.count)
    for byte in path.utf8 {
      let isUppercaseLetter = byte >= 65 && byte <= 90
      let isLowercaseLetter = byte >= 97 && byte <= 122
      let isDigit = byte >= 48 && byte <= 57
      if isUppercaseLetter || isLowercaseLetter || isDigit
        || byte == 45 || byte == 46 || byte == 95 || byte == 126 || byte == 47
      {
        encoded.append(byte)
      } else {
        encoded.append(37)
        encoded.append(hexadecimal[Int(byte >> 4)])
        encoded.append(hexadecimal[Int(byte & 0x0f)])
      }
    }
    return String(decoding: encoded, as: UTF8.self)
  }

  /// A link without a scheme is on the origin of any scheme: only the host
  /// and the port count, a default port as no port (the link's default being
  /// https's).
  private static func sameOrigin(_ link: URLComponents, _ prefix: URLComponents) -> Bool {
    guard link.host?.lowercased() == prefix.host?.lowercased() else { return false }
    guard let scheme = link.scheme else {
      return namedPort(link, scheme: "https") == namedPort(prefix, scheme: prefix.scheme)
    }
    return scheme.lowercased() == prefix.scheme?.lowercased()
      && effectivePort(link) == effectivePort(prefix)
  }

  /// The port, or nil when it is the default of `scheme`.
  private static func namedPort(_ components: URLComponents, scheme: String?) -> Int? {
    let standard = scheme.flatMap { DomainKey.defaultPort($0.lowercased()) }
    return components.port == standard ? nil : components.port
  }

  private static func effectivePort(_ components: URLComponents) -> Int? {
    components.port ?? components.scheme.flatMap { DomainKey.defaultPort($0.lowercased()) }
  }
}

extension String {
  fileprivate func trimmingTrailingSlashes() -> String {
    var value = self
    while value.last == "/" {
      value.removeLast()
    }
    return value
  }
}

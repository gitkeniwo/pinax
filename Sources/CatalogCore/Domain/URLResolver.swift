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

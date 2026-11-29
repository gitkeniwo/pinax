import Foundation

/// The one rule for comparing public URL prefixes, and the links under them:
/// the scheme and host ignore ASCII case, a scheme's default port is the
/// same as no port, the path is compared exactly, and trailing slashes do
/// not count.
///
/// `RewriteRules.isUnder` and `URLResolver` follow it too.
public enum DomainKey {
  /// The key of `prefix`, or nil when there is nothing to compare.
  public static func make(_ prefix: String) -> String? {
    let value = RewriteRules.trimmingTrailingSlashes(
      prefix.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !value.isEmpty else { return nil }
    let parts = split(value)
    return parts.origin + parts.rest
  }

  /// `url` cut after `scheme://authority`, or `//authority`: the origin as
  /// the rule compares it, and the rest exactly as written. Any other value
  /// is all rest.
  static func split(_ url: String) -> (origin: String, rest: Substring) {
    let cut = url.utf8.index(url.startIndex, offsetBy: RewriteRules.originLength(url))
    var origin = String(url[..<cut]).asciiLowercased
    let relative = URLResolver.isProtocolRelative(origin)
    let separator = relative ? origin.range(of: "//") : origin.range(of: "://")
    if let separator,
      let port = defaultPort(relative ? "https" : String(origin[..<separator.lowerBound])),
      let colon = origin[separator.upperBound...].lastIndex(of: ":")
    {
      let digits = origin[origin.index(after: colon)...]
      if digits.allSatisfy({ ("0"..."9").contains($0) }), Int(digits) == port {
        origin = String(origin[..<colon])
      }
    }
    return (origin, url[cut...])
  }

  /// Whether a link's origin is a domain's: the same origin, or, for a link
  /// without a scheme, the same authority under any scheme. Both are origins
  /// as `split` returns them.
  static func linkOrigin(_ link: String, isOn domain: String) -> Bool {
    if link.utf8.elementsEqual(domain.utf8) { return true }
    guard URLResolver.isProtocolRelative(link), let scheme = domain.range(of: "://") else {
      return false
    }
    return link.utf8.dropFirst(2).elementsEqual(domain[scheme.upperBound...].utf8)
  }

  /// The port a URL of `scheme` (lowercase) has when it names none.
  static func defaultPort(_ scheme: String) -> Int? {
    switch scheme {
    case "http": return 80
    case "https": return 443
    default: return nil
    }
  }
}

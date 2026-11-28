import Foundation

/// The one rule for whether two public URL prefixes are the same domain:
/// the scheme and host ignore ASCII case, the path is compared exactly, and
/// trailing slashes do not count. A port is part of the domain as written —
/// `https://x` and `https://x:443` are two.
///
/// It is `RewriteRules.isUnder`'s rule, as a string that can be compared and
/// indexed. `URLResolver`, which reads object keys out of links, also takes
/// a scheme's default port as no port.
public enum DomainKey {
  /// The key of `prefix`, or nil when there is nothing to compare.
  public static func make(_ prefix: String) -> String? {
    let value = RewriteRules.trimmingTrailingSlashes(
      prefix.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !value.isEmpty else { return nil }
    var bytes = Array(value.utf8)
    for offset in 0..<RewriteRules.originLength(value) where (65...90).contains(bytes[offset]) {
      bytes[offset] += 32
    }
    return String(decoding: bytes, as: UTF8.self)
  }
}

import Foundation
import GRDB

/// Registering an old domain. `set-prefix` retires the
/// current prefix as it replaces it; an old domain can also be added or
/// removed on its own, so `URLResolver` — and with it the next
/// scan, the Usage page's Old Domains and Externals' Your Domains — knows
/// it. The current prefix is never touched.
extension CatalogConfiguration {
  /// The backend's old domains, oldest first, without the current one — `rewriteMap`'s `retired`.
  public static func oldDomains(backendSlug: String, in database: DatabasePool) throws
    -> [String]
  {
    try rewriteMap(backendSlug: backendSlug, in: database).retired
  }

  /// Adds an old domain and returns the prefix as stored (trailing slashes
  /// trimmed, like `set-prefix`). One already there is left as it is.
  @discardableResult
  public static func addOldDomain(
    _ urlPrefix: String,
    backendSlug: String,
    in database: DatabasePool,
    now: Date = Date()
  ) throws -> String {
    let prefix = normalizedOldDomain(urlPrefix)
    guard let url = URL(string: prefix),
      ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
      url.host?.isEmpty == false
    else {
      throw CatalogConfigurationError.invalidOldDomain(urlPrefix)
    }
    try CatalogDomains.add(prefix: prefix, backend: backendSlug, in: database, now: now)
    return prefix
  }

  /// Removes the backend's old domain and returns it as stored.
  @discardableResult
  public static func removeOldDomain(
    _ urlPrefix: String,
    backendSlug: String,
    in database: DatabasePool
  ) throws -> String {
    let prefix = normalizedOldDomain(urlPrefix)
    try CatalogDomains.remove(prefix: prefix, backend: backendSlug, in: database)
    return prefix
  }

  /// The backend's domains with the references under each: the current
  /// prefix, then every old domain oldest first. A reference is a usage row
  /// of a project's latest scan whose raw URL sits under the prefix and
  /// `/`, by `DomainLinks`' rule.
  public static func domainLinkCounts(
    backendSlug: String, in database: DatabasePool
  ) throws -> DomainLinkCounts {
    let map = try rewriteMap(backendSlug: backendSlug, in: database)
    // Scheme and host ignore case, as the rewrite does.
    let links = try DomainLinks.counts(prefixes: [map.current] + map.retired, in: database)
    return DomainLinkCounts(
      current: DomainLinkCount(prefix: map.current, links: links[map.current] ?? 0),
      old: map.retired.map { DomainLinkCount(prefix: $0, links: links[$0] ?? 0) })
  }

  private static func normalizedOldDomain(_ value: String) -> String {
    var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
    while result.last == "/" {
      result.removeLast()
    }
    return result
  }
}

public struct DomainLinkCount: Codable, Equatable, Sendable {
  public let prefix: String
  public let links: Int

  public init(prefix: String, links: Int) {
    self.prefix = prefix
    self.links = links
  }
}

/// `domainLinkCounts`: a backend's current domain and its old domains,
/// each with its number of references.
public struct DomainLinkCounts: Equatable, Sendable {
  public let current: DomainLinkCount
  public let old: [DomainLinkCount]
}

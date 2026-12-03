import Foundation

/// Where a backend is and how its objects are reached, as typed or as saved.
public struct BackendConnection: Equatable, Sendable {
  public var endpoint: String
  public var bucket: String
  public var region: String
  public var urlPrefix: String

  public init(endpoint: String, bucket: String, region: String = "auto", urlPrefix: String) {
    self.endpoint = endpoint
    self.bucket = bucket
    self.region = region
    self.urlPrefix = urlPrefix
  }

  public init(_ backend: Backend) {
    self.init(
      endpoint: backend.endpoint, bucket: backend.bucket, region: backend.region,
      urlPrefix: backend.urlPrefix)
  }

  /// The connection as `addBackend` stores it: every field validated and
  /// trimmed, and the bucket taken out of a pasted R2 address. Throws
  /// `CatalogConfigurationError`.
  public func normalized() throws -> BackendConnection {
    let store = try BackendValidation.endpointAndBucket(endpoint: endpoint, bucket: bucket)
    return BackendConnection(
      endpoint: store.endpoint,
      bucket: store.bucket,
      region: try BackendValidation.region(region),
      urlPrefix: try BackendValidation.urlPrefix(urlPrefix))
  }
}

/// The rules for a backend's fields. Each function returns the value to store
/// or throws a `CatalogConfigurationError` fit to show next to the field.
public enum BackendValidation {
  /// Lowercase ASCII letters, digits and inner hyphens; projects use the same.
  @discardableResult
  public static func slug(_ value: String) throws -> String {
    guard !value.isEmpty, value.unicodeScalars.allSatisfy(isSlugScalar),
      value.first != "-", value.last != "-"
    else { throw CatalogConfigurationError.invalidSlug(value) }
    return value
  }

  public static func endpoint(_ value: String) throws -> String {
    try httpURL(
      value, field: "Endpoint", invalid: CatalogConfigurationError.invalidBackendEndpoint(value))
  }

  public static func urlPrefix(_ value: String) throws -> String {
    try httpURL(
      value, field: "URL prefix", invalid: CatalogConfigurationError.invalidBackendURLPrefix(value))
  }

  public static func bucket(_ value: String) throws -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw CatalogConfigurationError.emptyBackendBucket }
    guard isOneWord(trimmed) else { throw CatalogConfigurationError.invalidBackendBucket(value) }
    return trimmed
  }

  public static func region(_ value: String) throws -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw CatalogConfigurationError.emptyBackendRegion }
    guard isOneWord(trimmed) else { throw CatalogConfigurationError.invalidBackendRegion(value) }
    return trimmed
  }

  /// Both fields validated together. R2 shows its S3 address with the bucket
  /// at the end; that bucket fills an empty field, and is dropped from the
  /// endpoint when it is the same one.
  public static func endpointAndBucket(
    endpoint: String, bucket: String
  ) throws -> (endpoint: String, bucket: String) {
    let endpoint = try self.endpoint(endpoint)
    guard let pasted = splitR2Address(endpoint) else {
      return (endpoint, try self.bucket(bucket))
    }
    if bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return (pasted.endpoint, try self.bucket(pasted.bucket))
    }
    let bucket = try self.bucket(bucket)
    guard bucket == pasted.bucket else {
      throw CatalogConfigurationError.endpointNamesOtherBucket(
        endpointBucket: pasted.bucket, bucket: bucket)
    }
    return (pasted.endpoint, bucket)
  }

  /// Whether `value` is an address on Cloudflare R2's own S3 host.
  public static func isR2Address(_ value: String) -> Bool {
    isR2Host(
      URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines))?.host)
  }

  private static func isR2Host(_ host: String?) -> Bool {
    host?.lowercased().hasSuffix(".r2.cloudflarestorage.com") == true
  }

  /// `https://ACCOUNT.r2.cloudflarestorage.com/BUCKET` in its two parts; nil
  /// for any other address. Elsewhere a path can be part of the endpoint.
  public static func splitR2Address(_ value: String) -> (endpoint: String, bucket: String)? {
    guard
      var components = URLComponents(
        string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
      ["http", "https"].contains(components.scheme?.lowercased()),
      isR2Host(components.host)
    else { return nil }
    let path = components.path.split(separator: "/")
    guard path.count == 1 else { return nil }
    components.path = ""
    components.query = nil
    components.fragment = nil
    guard let endpoint = components.string else { return nil }
    return (endpoint, String(path[0]))
  }

  /// A valid slug made from a bucket's name, numbered if `existing` has it.
  /// `fallback` stands in for a name with nothing a slug can hold.
  public static func suggestedSlug(
    forBucket bucket: String, existing: some Collection<String>, fallback: String = "bucket"
  ) -> String {
    let words = bucket.lowercased().unicodeScalars
      .split { !isSlugScalar($0) || $0 == "-" }
      .map { String(String.UnicodeScalarView($0)) }
    let base = words.isEmpty ? fallback : words.joined(separator: "-")
    let taken = Set(existing)
    guard taken.contains(base) else { return base }
    var number = 2
    while taken.contains("\(base)-\(number)") { number += 1 }
    return "\(base)-\(number)"
  }

  private static func isSlugScalar(_ scalar: Unicode.Scalar) -> Bool {
    ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "-"
  }

  /// No whitespace, and nothing that would end the path segment it is put in.
  private static func isOneWord(_ value: String) -> Bool {
    value.rangeOfCharacter(
      from: .whitespacesAndNewlines.union(.controlCharacters)
        .union(CharacterSet(charactersIn: "/?#"))) == nil
  }

  private static func httpURL(
    _ value: String, field: String, invalid: CatalogConfigurationError
  ) throws -> String {
    var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.last == "/" { trimmed.removeLast() }
    guard
      trimmed.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
      let components = URLComponents(string: trimmed),
      ["http", "https"].contains(components.scheme?.lowercased()),
      let host = components.host, !host.isEmpty
    else { throw invalid }
    guard components.user == nil, components.password == nil, components.query == nil,
      components.fragment == nil
    else { throw CatalogConfigurationError.unsupportedURLParts(field: field) }
    return trimmed
  }
}

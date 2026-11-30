import Foundation
import GRDB

/// Why a public link probe could not open a domain or sample asset.
public enum PublicLinkFailureKind: Equatable, Hashable, Sendable {
  case dnsFailed
  case http403
  case http404
  case tlsError
  case timedOut
  case http5xx(statusCode: Int, phrase: String)
  case otherHTTP(statusCode: Int, phrase: String)
  case otherNetwork(String)

  /// Short reason shared across Drop Zone tooltips, Inspector notices,
  /// and Settings ▸ Backends.
  public var shortReason: String {
    switch self {
    case .dnsFailed:
      return "DNS lookup failed"
    case .http403:
      return "HTTP 403 Forbidden"
    case .http404:
      return "HTTP 404 Not Found"
    case .tlsError:
      return "TLS error"
    case .timedOut:
      return "No response in 10 s"
    case let .http5xx(statusCode, phrase), let .otherHTTP(statusCode, phrase):
      return phrase.isEmpty ? "HTTP \(statusCode)" : "HTTP \(statusCode) \(phrase)"
    case let .otherNetwork(message):
      return message
    }
  }

  /// Heading shown in Settings ▸ Backends › Domains when a check fails.
  public func settingsTitle(host: String) -> String {
    switch self {
    case .dnsFailed:
      return "Can't resolve \(host)"
    default:
      return shortReason
    }
  }

  /// Next-step guidance shown below the heading in Settings ▸ Backends › Domains.
  public func settingsNextStep(host: String, bucket: String, backendSlug: String) -> String {
    switch self {
    case .dnsFailed:
      return
        "The domain may be suspended or its DNS isn't set up. Fix it at your registrar, or use Move to New Domain…."
    case .http403:
      return "The bucket isn't public on this domain. Turn on public access for \(bucket)."
    case .http404:
      return "Nothing at this address. Check the URL prefix for \(backendSlug)."
    case .tlsError:
      return "The certificate isn't valid for \(host)."
    case .timedOut:
      return "\(host) didn't answer. Try again later."
    case .http5xx, .otherHTTP, .otherNetwork:
      return "The server in front of the bucket returned an error."
    }
  }

  /// Standard capitalized HTTP status phrase (e.g. `502` → `"Bad Gateway"`).
  public static func httpStatusPhrase(for statusCode: Int) -> String {
    switch statusCode {
    case 400: return "Bad Request"
    case 401: return "Unauthorized"
    case 403: return "Forbidden"
    case 404: return "Not Found"
    case 405: return "Method Not Allowed"
    case 408: return "Request Timeout"
    case 410: return "Gone"
    case 429: return "Too Many Requests"
    case 500: return "Internal Server Error"
    case 501: return "Not Implemented"
    case 502: return "Bad Gateway"
    case 503: return "Service Unavailable"
    case 504: return "Gateway Timeout"
    default:
      let localized = HTTPURLResponse.localizedString(forStatusCode: statusCode)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !localized.isEmpty else { return "" }
      return localized
        .split(separator: " ")
        .map { word in
          guard let first = word.first else { return "" }
          return String(first).uppercased() + word.dropFirst()
        }
        .joined(separator: " ")
    }
  }
}

/// The outcome of probing a backend's public URL.
public enum PublicLinkCheckResult: Equatable, Sendable {
  /// `testedKey == nil` means the bucket had no active images yet and only
  /// the domain root responded.
  case reachable(latencyMs: Int, testedKey: String?)
  case unreachable(failure: PublicLinkFailureKind, testedKey: String?)

  public var isReachable: Bool {
    if case .reachable = self { return true }
    return false
  }

  public var failure: PublicLinkFailureKind? {
    if case let .unreachable(failure, _) = self { return failure }
    return nil
  }

  public var testedKey: String? {
    switch self {
    case let .reachable(_, testedKey), let .unreachable(_, testedKey):
      return testedKey
    }
  }

  public var latencyMs: Int? {
    if case let .reachable(latencyMs, _) = self { return latencyMs }
    return nil
  }
}

/// Probes a public URL to verify whether it opens from the open internet.
public protocol PublicLinkProbing: Sendable {
  func probe(url: URL, testedKey: String?) async -> PublicLinkCheckResult
}

/// Default `URLSession`-backed prober.
///
/// Uses an ephemeral session with a 10-second timeout and no local cache.
/// Sends `HEAD`, falling back to `GET` with `Range: bytes=0-0` if the
/// server answers 405 or 501.
public struct URLSessionPublicLinkProber: PublicLinkProbing {
  private let session: URLSession
  private let timeout: TimeInterval

  public init(session: URLSession? = nil, timeout: TimeInterval = 10) {
    self.timeout = timeout
    if let session {
      self.session = session
    } else {
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = timeout
      config.requestCachePolicy = .reloadIgnoringLocalCacheData
      config.urlCache = nil
      config.httpShouldSetCookies = false
      self.session = URLSession(configuration: config)
    }
  }

  public func probe(url: URL, testedKey: String?) async -> PublicLinkCheckResult {
    let start = ContinuousClock.now
    do {
      var response = try await send(url: url, method: "HEAD", rangeHeader: nil)
      if response.statusCode == 405 || response.statusCode == 501 {
        response = try await send(url: url, method: "GET", rangeHeader: "bytes=0-0")
      }
      let elapsed = start.duration(to: .now)
      let seconds =
        Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
      let latencyMs = max(1, Int((seconds * 1000).rounded()))
      return Self.classify(statusCode: response.statusCode, latencyMs: latencyMs, testedKey: testedKey)
    } catch {
      return .unreachable(failure: Self.classify(error: error), testedKey: testedKey)
    }
  }

  private func send(url: URL, method: String, rangeHeader: String?) async throws -> HTTPURLResponse {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = timeout
    request.cachePolicy = .reloadIgnoringLocalCacheData
    if let rangeHeader {
      request.setValue(rangeHeader, forHTTPHeaderField: "Range")
    }
    let (_, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw URLError(.badServerResponse)
    }
    return http
  }

  public static func classify(
    statusCode: Int,
    latencyMs: Int,
    testedKey: String?
  ) -> PublicLinkCheckResult {
    if testedKey == nil {
      if statusCode < 500 {
        return .reachable(latencyMs: latencyMs, testedKey: nil)
      }
      let phrase = PublicLinkFailureKind.httpStatusPhrase(for: statusCode)
      if (500..<600).contains(statusCode) {
        return .unreachable(
          failure: .http5xx(statusCode: statusCode, phrase: phrase),
          testedKey: nil
        )
      }
      return .unreachable(
        failure: .otherHTTP(statusCode: statusCode, phrase: phrase),
        testedKey: nil
      )
    }

    switch statusCode {
    case 200..<300:
      return .reachable(latencyMs: latencyMs, testedKey: testedKey)
    case 403:
      return .unreachable(failure: .http403, testedKey: testedKey)
    case 404:
      return .unreachable(failure: .http404, testedKey: testedKey)
    case 500..<600:
      let phrase = PublicLinkFailureKind.httpStatusPhrase(for: statusCode)
      return .unreachable(
        failure: .http5xx(statusCode: statusCode, phrase: phrase),
        testedKey: testedKey
      )
    default:
      let phrase = PublicLinkFailureKind.httpStatusPhrase(for: statusCode)
      return .unreachable(
        failure: .otherHTTP(statusCode: statusCode, phrase: phrase),
        testedKey: testedKey
      )
    }
  }

  public static func classify(error: Error) -> PublicLinkFailureKind {
    if let urlError = error as? URLError {
      switch urlError.code {
      case .cannotFindHost, .dnsLookupFailed:
        return .dnsFailed
      case .timedOut:
        return .timedOut
      case .secureConnectionFailed,
        .serverCertificateHasBadDate,
        .serverCertificateUntrusted,
        .serverCertificateHasUnknownRoot,
        .serverCertificateNotYetValid,
        .clientCertificateRejected,
        .clientCertificateRequired:
        return .tlsError
      default:
        return .otherNetwork(urlError.localizedDescription)
      }
    }
    return .otherNetwork(error.localizedDescription)
  }

  /// Builds the public URL to probe for `urlPrefix` and an optional sample `key`.
  public static func probeURL(urlPrefix: String, key: String?) -> URL? {
    let trimmed = urlPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard !trimmed.isEmpty else { return nil }
    guard let key, !key.isEmpty else {
      return URL(string: trimmed)
    }
    let dummyBackend = Backend(
      slug: "", kind: "s3", endpoint: "", bucket: "", region: "auto",
      urlPrefix: trimmed, keychainRef: "", createdAt: "", updatedAt: ""
    )
    return URL(string: URLResolver.url(forKey: key, backend: dummyBackend))
  }
}

extension CatalogConfiguration {
  /// Returns the object key of the most recently uploaded active asset
  /// on `backendSlug`, or `nil` when the backend has no active assets.
  public static func latestAssetKey(
    backendSlug: String,
    in database: DatabasePool
  ) throws -> String? {
    try database.read { db in
      guard let backend = try Backend.filter(Column("slug") == backendSlug).fetchOne(db),
        let backendID = backend.id
      else {
        return nil
      }
      return try String.fetchOne(
        db,
        sql: """
          SELECT key FROM asset
          WHERE backend_id = ? AND state = ?
          ORDER BY uploaded_at DESC, id DESC
          LIMIT 1
          """,
        arguments: [backendID, AssetState.active.rawValue]
      )
    }
  }
}

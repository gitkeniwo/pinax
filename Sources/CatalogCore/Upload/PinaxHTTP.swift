import Foundation

/// Shared HTTP `URLSession` factory and pools configured for S3 and CDN
/// concurrency (`httpMaximumConnectionsPerHost = 16`).
public enum PinaxHTTP {
  public static let maxConnectionsPerHost = 16

  /// Shared default session for S3 and public object requests.
  public static let session: URLSession = makeSession(ephemeral: false)

  /// Shared ephemeral uncached session for probes and signed GETs that must
  /// not use the local URL cache or cookies.
  public static let uncachedSession: URLSession = makeSession(ephemeral: true)

  public static func makeSession(
    ephemeral: Bool = false,
    timeout: TimeInterval? = nil,
    maxConnectionsPerHost: Int = maxConnectionsPerHost
  ) -> URLSession {
    let configuration =
      ephemeral ? URLSessionConfiguration.ephemeral : URLSessionConfiguration.default
    configuration.httpMaximumConnectionsPerHost = maxConnectionsPerHost
    if let timeout {
      configuration.timeoutIntervalForRequest = timeout
    }
    if ephemeral {
      configuration.urlCache = nil
      configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
      configuration.httpShouldSetCookies = false
    }
    return URLSession(configuration: configuration)
  }
}

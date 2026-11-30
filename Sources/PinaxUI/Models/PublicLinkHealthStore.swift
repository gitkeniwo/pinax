import CatalogCore
import Foundation

/// Errors thrown by the signed-read thumbnail fallback path so
/// `PublicLinkHealthStore` can render the exact Inspector explanation.
public enum SignedThumbnailFallbackError: Error, Equatable, Sendable {
  case noCredentials(backendSlug: String)
  case backendNotFound(String)
  case missingObject
  case rejected403
  case other(String)
}

/// Shared, process-wide state for Public Link Health across Drop Zone,
/// Gallery, Inspector, and Settings ▸ Backends.
@MainActor
public final class PublicLinkHealthStore: ObservableObject {
  public enum CheckState: Equatable, Sendable {
    case unchecked
    case checking
    case checked(PublicLinkCheckResult, checkedAt: Date)

    public var result: PublicLinkCheckResult? {
      if case let .checked(result, _) = self { return result }
      return nil
    }

    public var checkedAt: Date? {
      if case let .checked(_, checkedAt) = self { return checkedAt }
      return nil
    }

    public var isChecking: Bool {
      if case .checking = self { return true }
      return false
    }
  }

  public struct DomainEntry: Equatable, Sendable, Identifiable {
    public var id: String { backendSlug }
    public let backendSlug: String
    public let bucket: String
    public let urlPrefix: String
    public let host: String
    public var state: CheckState

    public init(
      backendSlug: String,
      bucket: String,
      urlPrefix: String,
      host: String,
      state: CheckState
    ) {
      self.backendSlug = backendSlug
      self.bucket = bucket
      self.urlPrefix = urlPrefix
      self.host = host
      self.state = state
    }
  }

  public enum SignedReadFailure: Equatable, Sendable {
    case noCredentials(backendSlug: String)
    case missingObject
    case rejected403
    case other(String)

    public var detail: String {
      switch self {
      case let .noCredentials(backendSlug):
        return "no credentials for \(backendSlug)."
      case .missingObject:
        return "the object is missing from the bucket."
      case .rejected403:
        return "access key was rejected (403)."
      case let .other(message):
        return message
      }
    }

    public var inspectorLine: String {
      "Couldn't load it with your access key either: \(detail)"
    }

    public static func classify(_ error: Error, backendSlug: String) -> SignedReadFailure {
      if let fallbackError = error as? SignedThumbnailFallbackError {
        switch fallbackError {
        case let .noCredentials(slug):
          return .noCredentials(backendSlug: slug)
        case .missingObject:
          return .missingObject
        case .rejected403:
          return .rejected403
        case let .backendNotFound(slug):
          return .other("backend '\(slug)' was not found.")
        case let .other(message):
          return .other(message)
        }
      }
      if let readError = error as? ObjectReadError {
        if case .notFound = readError { return .missingObject }
        return .other(readError.description)
      }
      if let uploaderError = error as? S3UploaderError {
        if case let .http(statusCode, _) = uploaderError {
          if statusCode == 403 { return .rejected403 }
          if statusCode == 404 { return .missingObject }
          return .other("HTTP \(statusCode).")
        }
        return .other(uploaderError.description)
      }
      return .other(error.localizedDescription)
    }
  }

  public enum SignedReadOutcome: Equatable, Sendable {
    case loadedWithAccessKey
    case failed(SignedReadFailure)
  }

  @Published public private(set) var entriesBySlug: [String: DomainEntry] = [:]
  @Published public private(set) var signedReadByAssetSHA: [String: SignedReadOutcome] = [:]
  /// Normalized lowercased host → failure kind that was dismissed.
  @Published public private(set) var dismissedByHost: [String: PublicLinkFailureKind] = [:]

  private let prober: any PublicLinkProbing
  private let sampleKeyProvider: @Sendable (String) async -> String?
  private let backendInfoProvider: @Sendable (String) async -> (bucket: String, urlPrefix: String)?
  private let now: @Sendable () -> Date

  private var inFlightChecksBySlug: [String: Task<PublicLinkCheckResult, Never>] = [:]
  private var inFlightFallbackSlugs: Set<String> = []
  private var inFlightFallbackHosts: Set<String> = []

  public init(
    prober: any PublicLinkProbing = URLSessionPublicLinkProber(),
    sampleKeyProvider: @escaping @Sendable (String) async -> String? = { _ in nil },
    backendInfoProvider: @escaping @Sendable (String) async -> (bucket: String, urlPrefix: String)? = {
      _ in nil
    },
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.prober = prober
    self.sampleKeyProvider = sampleKeyProvider
    self.backendInfoProvider = backendInfoProvider
    self.now = now
  }

  // MARK: - Lookup

  public func entry(forBackendSlug slug: String) -> DomainEntry? {
    entriesBySlug[slug]
  }

  public func entry(forHost rawHost: String) -> DomainEntry? {
    let target = Self.normalizedHost(rawHost)
    return entriesBySlug.values.first { Self.normalizedHost($0.host) == target }
  }

  /// Entries currently failing whose failure has not been dismissed for this
  /// session, sorted deterministically by host then backend slug.
  public var activeBannerEntries: [DomainEntry] {
    entriesBySlug.values
      .filter { entry in
        guard case let .checked(.unreachable(failure, _), _) = entry.state else { return false }
        return dismissedByHost[Self.normalizedHost(entry.host)] != failure
      }
      .sorted { lhs, rhs in
        let lh = Self.normalizedHost(lhs.host)
        let rh = Self.normalizedHost(rhs.host)
        if lh != rh { return lh < rh }
        return lhs.backendSlug < rhs.backendSlug
      }
  }

  // MARK: - Checks

  /// Checks a backend's current public domain, coalescing concurrent checks
  /// for the same `slug`. Transitions state `.checking` → `.checked`.
  @discardableResult
  public func checkBackend(
    slug: String,
    bucket: String,
    urlPrefix: String,
    sampleKey: String? = nil
  ) async -> PublicLinkCheckResult {
    if let existing = inFlightChecksBySlug[slug] {
      return await existing.value
    }

    let host = DomainHost.host(urlPrefix)
    entriesBySlug[slug] = DomainEntry(
      backendSlug: slug,
      bucket: bucket,
      urlPrefix: urlPrefix,
      host: host,
      state: .checking
    )

    let prober = self.prober
    let sampleKeyProvider = self.sampleKeyProvider
    let task = Task<PublicLinkCheckResult, Never> {
      let resolvedKey: String?
      if let sampleKey, !sampleKey.isEmpty {
        resolvedKey = sampleKey
      } else {
        resolvedKey = await sampleKeyProvider(slug)
      }
      guard let url = URLSessionPublicLinkProber.probeURL(urlPrefix: urlPrefix, key: resolvedKey)
      else {
        return .unreachable(failure: .otherNetwork("Invalid URL prefix"), testedKey: resolvedKey)
      }
      return await prober.probe(url: url, testedKey: resolvedKey)
    }

    inFlightChecksBySlug[slug] = task
    let result = await task.value
    inFlightChecksBySlug[slug] = nil
    applyResult(result, backendSlug: slug, bucket: bucket, urlPrefix: urlPrefix)
    return result
  }

  /// Runs a single HEAD probe against an uploaded public URL without showing a
  /// spinner on Drop Zone cards, then publishes the finished result to the
  /// shared store so Drop Zone, Gallery, Inspector, and Settings stay in sync.
  @discardableResult
  public func checkUploadedURL(
    _ url: URL,
    backendSlug: String,
    bucket: String,
    urlPrefix: String,
    key: String
  ) async -> PublicLinkCheckResult {
    let result = await prober.probe(url: url, testedKey: key)
    applyResult(result, backendSlug: backendSlug, bucket: bucket, urlPrefix: urlPrefix)
    return result
  }

  /// Records a signed-read thumbnail fallback attempt. Only when the signed
  /// read succeeds (proving the bucket is reachable while the public link
  /// failed) — and the backend's domain is not already known to be failing —
  /// triggers a single coalesced HEAD probe on that domain.
  public func recordSignedFallback(
    sha256: String,
    backendSlug: String,
    objectKey: String,
    urlPrefix: String? = nil,
    bucket: String? = nil,
    outcome: SignedReadOutcome
  ) {
    signedReadByAssetSHA[sha256] = outcome
    guard case .loadedWithAccessKey = outcome else { return }

    if let existing = entriesBySlug[backendSlug] {
      switch existing.state {
      case .checking:
        return
      case let .checked(result, _) where !result.isReachable:
        return
      case .unchecked, .checked:
        break
      }
    }

    if inFlightChecksBySlug[backendSlug] != nil || inFlightFallbackSlugs.contains(backendSlug) {
      return
    }

    if let urlPrefix {
      let normalized = Self.normalizedHost(urlPrefix)
      if inFlightFallbackHosts.contains(normalized) {
        return
      }
      if let hostEntry = entry(forHost: normalized),
        case let .checked(result, _) = hostEntry.state,
        !result.isReachable
      {
        return
      }
      inFlightFallbackHosts.insert(normalized)
    }

    inFlightFallbackSlugs.insert(backendSlug)
    let backendInfoProvider = self.backendInfoProvider
    Task { @MainActor [weak self] in
      guard let self else { return }
      var resolvedBucket = bucket
      var resolvedPrefix = urlPrefix
      var trackedHost = urlPrefix.map { Self.normalizedHost($0) }

      defer {
        self.inFlightFallbackSlugs.remove(backendSlug)
        if let trackedHost {
          self.inFlightFallbackHosts.remove(trackedHost)
        }
      }

      if resolvedBucket == nil || resolvedPrefix == nil {
        if let info = await backendInfoProvider(backendSlug) {
          resolvedBucket = resolvedBucket ?? info.bucket
          resolvedPrefix = resolvedPrefix ?? info.urlPrefix
        }
      }

      guard let finalBucket = resolvedBucket, let finalPrefix = resolvedPrefix else {
        return
      }

      let normalized = Self.normalizedHost(finalPrefix)
      if trackedHost == nil {
        if self.inFlightFallbackHosts.contains(normalized) {
          return
        }
        if let hostEntry = self.entry(forHost: normalized),
          case let .checked(result, _) = hostEntry.state,
          !result.isReachable
        {
          return
        }
        self.inFlightFallbackHosts.insert(normalized)
        trackedHost = normalized
      }

      _ = await self.checkBackend(
        slug: backendSlug,
        bucket: finalBucket,
        urlPrefix: finalPrefix,
        sampleKey: objectKey
      )
    }
  }

  /// Dismisses the main-window banner for `hosts` until the next launch or
  /// until a host's health status changes.
  public func dismissBanner(hosts: [String]) {
    for rawHost in hosts {
      let normalized = Self.normalizedHost(rawHost)
      guard let entry = entry(forHost: normalized),
        case let .checked(.unreachable(failure, _), _) = entry.state
      else { continue }
      dismissedByHost[normalized] = failure
    }
  }

  /// Resets cached health state if a backend's Current URL prefix changed.
  public func syncBackendPrefix(slug: String, bucket: String, urlPrefix: String) {
    guard let existing = entriesBySlug[slug], existing.urlPrefix != urlPrefix else { return }
    entriesBySlug[slug] = DomainEntry(
      backendSlug: slug,
      bucket: bucket,
      urlPrefix: urlPrefix,
      host: DomainHost.host(urlPrefix),
      state: .unchecked
    )
  }

  // MARK: - Formatting

  /// Human-readable relative timestamp for Settings ▸ Backends
  /// (e.g. `"just now"`, `"1 min ago"`, `"2 min ago"`, `"1 hr ago"`).
  public static func relativeCheckedText(from date: Date, now: Date = Date()) -> String {
    let elapsed = max(0, Int(now.timeIntervalSince(date)))
    if elapsed < 60 {
      return "just now"
    }
    if elapsed < 3600 {
      let minutes = elapsed / 60
      return "\(minutes) min ago"
    }
    if elapsed < 86_400 {
      let hours = elapsed / 3600
      return "\(hours) hr ago"
    }
    let days = elapsed / 86_400
    return days == 1 ? "1 day ago" : "\(days) days ago"
  }

  // MARK: - Helpers

  private func applyResult(
    _ result: PublicLinkCheckResult,
    backendSlug: String,
    bucket: String,
    urlPrefix: String
  ) {
    let host = DomainHost.host(urlPrefix)
    let normalized = Self.normalizedHost(host)
    let checkedAt = now()

    entriesBySlug[backendSlug] = DomainEntry(
      backendSlug: backendSlug,
      bucket: bucket,
      urlPrefix: urlPrefix,
      host: host,
      state: .checked(result, checkedAt: checkedAt)
    )

    switch result {
    case .reachable:
      dismissedByHost.removeValue(forKey: normalized)
    case let .unreachable(failure, _):
      if let dismissed = dismissedByHost[normalized], dismissed != failure {
        dismissedByHost.removeValue(forKey: normalized)
      }
    }
  }

  private static func normalizedHost(_ value: String) -> String {
    DomainHost.host(value).lowercased()
  }
}

import Foundation

public enum BackendCheckItem: String, CaseIterable, Codable, Sendable {
  /// The endpoint answers, as an S3 store.
  case endpoint
  /// The store accepts the access key.
  case credentials
  /// The bucket can be listed.
  case bucket
  /// An object of the bucket opens at its public URL.
  case publicURL = "public-url"
}

public enum BackendCheckOutcome: Equatable, Sendable {
  case passed(detail: String)
  case failed(reason: String, fix: String)
  case notChecked(reason: String)
}

public struct BackendCheckResult: Equatable, Sendable {
  public let item: BackendCheckItem
  public let outcome: BackendCheckOutcome

  public init(item: BackendCheckItem, outcome: BackendCheckOutcome) {
    self.item = item
    self.outcome = outcome
  }
}

public struct BackendCheckReport: Equatable, Sendable {
  /// One per `BackendCheckItem`, in that order.
  public let results: [BackendCheckResult]
  /// nil when the bucket was not listed, or when its first page has no image
  /// and there are more pages.
  public let bucketHasImages: Bool?

  public init(results: [BackendCheckResult], bucketHasImages: Bool?) {
    self.results = results
    self.bucketHasImages = bucketHasImages
  }

  public var hasFailures: Bool {
    results.contains {
      if case .failed = $0.outcome { return true }
      return false
    }
  }

  public subscript(item: BackendCheckItem) -> BackendCheckOutcome? {
    results.first { $0.item == item }?.outcome
  }
}

/// Checks a connection that need not be saved. Only reads: one signed page of
/// the bucket's list, then one object's public URL.
public struct BackendConnectionCheck: Sendable {
  private let injectedSession: URLSession?
  private let prober: any PublicLinkProbing

  /// - Parameter session: sends the signed request. By default one that keeps
  ///   no cache and no cookies.
  public init(session: URLSession? = nil, prober: any PublicLinkProbing = URLSessionPublicLinkProber()) {
    self.injectedSession = session
    self.prober = prober
  }

  /// Throws only `CancellationError`; every problem found is in the report.
  ///
  /// - Parameter progress: called once, with what the signed request settled,
  ///   before the public URL is opened. Not called when there is nothing to
  ///   open. One request settles the first three items, so they come together.
  public func run(
    _ connection: BackendConnection, credentials: BackendCredentials,
    progress: (@Sendable ([BackendCheckResult]) async -> Void)? = nil
  ) async throws -> BackendCheckReport {
    var outcomes: [BackendCheckItem: BackendCheckOutcome] = [:]
    var page: ObjectPage?
    switch Self.validated(connection) {
    case let .failure(problem):
      outcomes[problem.item] = problem.outcome
    case let .success(backend):
      let ownedSession: URLSession?
      let activeSession: URLSession
      if let injectedSession {
        ownedSession = nil
        activeSession = injectedSession
      } else {
        let ephemeral = PinaxHTTP.makeSession(ephemeral: true, timeout: Self.timeout)
        ownedSession = ephemeral
        activeSession = ephemeral
      }
      defer { ownedSession?.finishTasksAndInvalidate() }
      let inventory = S3ObjectInventory(
        backend: backend, credentials: credentials, session: activeSession,
        requestTimeout: Self.timeout)
      do {
        page = try await inventory.firstPage()
        outcomes[.endpoint] = .passed(detail: URL(string: backend.endpoint)?.host ?? backend.endpoint)
        outcomes[.credentials] = .passed(detail: "Accepted.")
        outcomes[.bucket] = .passed(detail: "'\(backend.bucket)' can be listed.")
      } catch {
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
          throw CancellationError()
        }
        outcomes = Self.outcomes(for: error, backend: backend)
      }
    }
    if page != nil {
      let settled = outcomes
      await progress?(
        BackendCheckItem.allCases.compactMap { item in
          settled[item].map { BackendCheckResult(item: item, outcome: $0) }
        })
    }
    outcomes[.publicURL] = try await publicURL(connection, page: page)

    let failed = BackendCheckItem.allCases.first {
      if case .failed? = outcomes[$0] { return true }
      return false
    }
    let blocked = BackendCheckOutcome.notChecked(
      reason: "Waiting for \(failed.map(Self.name) ?? "an earlier check") to pass.")
    return BackendCheckReport(
      results: BackendCheckItem.allCases.map {
        BackendCheckResult(item: $0, outcome: outcomes[$0] ?? blocked)
      },
      bucketHasImages: page.flatMap { page in
        if page.objects.contains(where: Self.isImage) { return true }
        return page.isTruncated ? nil : false
      })
  }

  private static let timeout: TimeInterval = 10

  private static func name(_ item: BackendCheckItem) -> String {
    switch item {
    case .endpoint: return "the endpoint"
    case .credentials: return "the access key"
    case .bucket: return "the bucket"
    case .publicURL: return "the public URL"
    }
  }

  // MARK: - Public URL

  /// nil: an earlier failure left no object to open.
  private func publicURL(
    _ connection: BackendConnection, page: ObjectPage?
  ) async throws -> BackendCheckOutcome? {
    let prefix: String
    do {
      prefix = try BackendValidation.urlPrefix(connection.urlPrefix)
    } catch {
      return .failed(reason: String(describing: error), fix: "Correct the public URL.")
    }
    guard let page else { return nil }
    let candidates = page.objects.filter { !$0.key.hasSuffix("/") && $0.byteSize > 0 }
    guard let key = (candidates.first(where: Self.isImage) ?? candidates.first)?.key else {
      return .notChecked(
        reason: page.isTruncated
          ? "The first page of the bucket has no object to open."
          : "The bucket has no object to open yet.")
    }
    guard let url = URLSessionPublicLinkProber.probeURL(urlPrefix: prefix, key: key) else {
      return .failed(
        reason: "'\(prefix)' does not form a valid link.", fix: "Correct the public URL.")
    }
    let result = await prober.probe(url: url, testedKey: key)
    try Task.checkCancellation()
    switch result {
    case .reachable:
      return .passed(detail: url.absoluteString)
    case let .unreachable(failure, _):
      return .failed(
        reason: "\(url.absoluteString): \(failure.shortReason)",
        fix: Self.publicURLFix(failure, host: url.host ?? prefix))
    }
  }

  private static func publicURLFix(_ failure: PublicLinkFailureKind, host: String) -> String {
    switch failure {
    case .dnsFailed: return "Check the spelling of \(host), and that its DNS is set up."
    case .http403: return "Turn on public access for the bucket on \(host)."
    case .http404: return "Check that the public URL points at the root of this bucket."
    case .tlsError: return "Check the certificate of \(host)."
    case .timedOut: return "Check that \(host) is online, then try again."
    case .http5xx, .otherHTTP, .otherNetwork:
      return "Check the server in front of the bucket, then try again."
    }
  }

  private static func isImage(_ object: S3ObjectSummary) -> Bool {
    guard !object.key.hasSuffix("/"), object.byteSize > 0 else { return false }
    let fileExtension = (object.key as NSString).pathExtension.lowercased()
    return UsageScanner.imageExtensions.contains(fileExtension)
  }

  // MARK: - The signed request

  private struct Problem: Error {
    let item: BackendCheckItem
    let outcome: BackendCheckOutcome
  }

  /// The part of the connection a list needs. The public URL is checked by
  /// itself, so a wrong one does not keep the bucket from being checked.
  private static func validated(_ connection: BackendConnection) -> Result<Backend, Problem> {
    func problem(_ item: BackendCheckItem, _ error: any Error, _ fix: String) -> Problem {
      Problem(item: item, outcome: .failed(reason: String(describing: error), fix: fix))
    }
    let store: (endpoint: String, bucket: String)
    do {
      store = try BackendValidation.endpointAndBucket(
        endpoint: connection.endpoint, bucket: connection.bucket)
    } catch {
      switch error as? CatalogConfigurationError {
      case .emptyBackendBucket, .invalidBackendBucket:
        return .failure(problem(.bucket, error, "Enter the bucket's name."))
      default:
        return .failure(problem(.endpoint, error, "Correct the endpoint."))
      }
    }
    do {
      return .success(
        Backend(
          slug: "", kind: "s3", endpoint: store.endpoint, bucket: store.bucket,
          region: try BackendValidation.region(connection.region), urlPrefix: "",
          keychainRef: "", createdAt: "", updatedAt: ""))
    } catch {
      return .failure(problem(.bucket, error, "Correct the region."))
    }
  }

  private static func outcomes(
    for error: any Error, backend: Backend
  ) -> [BackendCheckItem: BackendCheckOutcome] {
    let host = URL(string: backend.endpoint)?.host ?? backend.endpoint
    let answered = BackendCheckOutcome.passed(detail: host)
    let notAStore: [BackendCheckItem: BackendCheckOutcome] = [
      .endpoint: .failed(
        reason: "\(host) did not answer like an S3 store.",
        fix: "Check the endpoint. It is the store's S3 API address, not the public URL.")
    ]
    guard case let S3UploaderError.http(status, body) = error else {
      guard error is URLError else { return notAStore }
      let kind = URLSessionPublicLinkProber.classify(error: error)
      let fix: String
      switch kind {
      case .dnsFailed: fix = "Check the spelling of the endpoint."
      case .tlsError: fix = "Check the endpoint's certificate and that it uses the right port."
      default: fix = "Check the endpoint and your network, then try again."
      }
      return [.endpoint: .failed(reason: "\(host): \(kind.shortReason)", fix: fix)]
    }

    let code = errorCode(in: body)
    let phrase = PublicLinkFailureKind.httpStatusPhrase(for: status)
    let answer = code.map { "\($0) (HTTP \(status))" }
      ?? (phrase.isEmpty ? "HTTP \(status)" : "HTTP \(status) \(phrase)")
    if status == 429 || (500..<600).contains(status) {
      return [.endpoint: .failed(reason: "\(host): \(answer)", fix: "Try again later.")]
    }
    switch code {
    case "AccessDenied", "AllAccessDisabled":
      // The signature was accepted; what it may do was not enough.
      return [
        .endpoint: answered, .credentials: .passed(detail: "Accepted."),
        .bucket: .failed(
          reason: "The access key may not list '\(backend.bucket)': \(answer)",
          fix: "Check the bucket's name, and give the key permission to list it."),
      ]
    case "NoSuchBucket", "InvalidBucketName":
      // A store may say so before it looks at the signature.
      return [
        .endpoint: answered,
        .credentials: .notChecked(reason: "Waiting for the bucket to pass."),
        .bucket: .failed(
          reason: "There is no bucket '\(backend.bucket)' here: \(answer)",
          fix: "Check the bucket's name and the endpoint."),
      ]
    case "PermanentRedirect", "TemporaryRedirect", "AuthorizationHeaderMalformed",
      "InvalidRegionName", "IllegalLocationConstraintException":
      return [
        .endpoint: answered,
        .credentials: .notChecked(reason: "Waiting for the bucket to pass."),
        .bucket: .failed(
          reason: "The region does not match: \(answer)",
          fix: "Set the bucket's region, and the endpoint of that region."),
      ]
    case "RequestTimeTooSkewed":
      return [
        .endpoint: answered,
        .credentials: .failed(reason: answer, fix: "Set this Mac's clock, then try again."),
      ]
    case .some where status == 400 || status == 401 || status == 403:
      return [.endpoint: answered, .credentials: rejected(answer)]
    case nil where status == 401 || status == 403:
      return [.endpoint: answered, .credentials: rejected(answer)]
    default:
      return notAStore
    }
  }

  private static func rejected(_ answer: String) -> BackendCheckOutcome {
    .failed(
      reason: "The store rejected the access key: \(answer)",
      fix: "Check the access key ID and the secret access key.")
  }

  /// The `<Code>` of an S3 error. The rest of the body can repeat the access
  /// key ID, so nothing else of it is shown.
  private static func errorCode(in body: String) -> String? {
    guard let start = body.range(of: "<Code>"),
      let end = body.range(of: "</Code>", range: start.upperBound..<body.endIndex)
    else { return nil }
    let code = body[start.upperBound..<end.lowerBound]
    guard (1...64).contains(code.count),
      code.unicodeScalars.allSatisfy({ $0.isASCII && $0.properties.isAlphabetic })
    else { return nil }
    return String(code)
  }
}

import CatalogCore
import Foundation
import GRDB
import Testing

@Suite(.serialized)
struct PublicLinkProbeTests {
  private final class StubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var _recordedRequests: [URLRequest] = []

    static func install(_ handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
      lock.lock()
      _handler = handler
      _recordedRequests = []
      lock.unlock()
    }

    static func recordedRequests() -> [URLRequest] {
      lock.lock()
      defer { lock.unlock() }
      return _recordedRequests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      Self.lock.lock()
      Self._recordedRequests.append(request)
      let handler = Self._handler
      Self.lock.unlock()

      guard let handler else {
        client?.urlProtocol(self, didFailWithError: URLError(.unknown))
        return
      }
      do {
        let (response, data) = try handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
      } catch {
        client?.urlProtocol(self, didFailWithError: error)
      }
    }

    override func stopLoading() {}
  }

  private func makeStubSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: config)
  }

  private func httpResponse(url: URL, statusCode: Int) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil)!
  }

  @Test("Classifies DNS, 403, 404, TLS, timeout, and 502 failures")
  func classifiesAllSixFailureKinds() async {
    let prober = URLSessionPublicLinkProber(session: makeStubSession())
    let sampleURL = URL(string: "https://img.example.com/202611/hero.jpg")!
    let sampleKey = "202611/hero.jpg"

    // 1. DNS failure
    StubURLProtocol.install { _ in throw URLError(.cannotFindHost) }
    let dns = await prober.probe(url: sampleURL, testedKey: sampleKey)
    #expect(dns == .unreachable(failure: .dnsFailed, testedKey: sampleKey))

    // 2. HTTP 403
    StubURLProtocol.install { req in (httpResponse(url: req.url!, statusCode: 403), Data()) }
    let forbidden = await prober.probe(url: sampleURL, testedKey: sampleKey)
    #expect(forbidden == .unreachable(failure: .http403, testedKey: sampleKey))

    // 3. HTTP 404
    StubURLProtocol.install { req in (httpResponse(url: req.url!, statusCode: 404), Data()) }
    let notFound = await prober.probe(url: sampleURL, testedKey: sampleKey)
    #expect(notFound == .unreachable(failure: .http404, testedKey: sampleKey))

    // 4. TLS error
    StubURLProtocol.install { _ in throw URLError(.serverCertificateUntrusted) }
    let tls = await prober.probe(url: sampleURL, testedKey: sampleKey)
    #expect(tls == .unreachable(failure: .tlsError, testedKey: sampleKey))

    // 5. Timeout
    StubURLProtocol.install { _ in throw URLError(.timedOut) }
    let timedOut = await prober.probe(url: sampleURL, testedKey: sampleKey)
    #expect(timedOut == .unreachable(failure: .timedOut, testedKey: sampleKey))

    // 6. HTTP 502
    StubURLProtocol.install { req in (httpResponse(url: req.url!, statusCode: 502), Data()) }
    let badGateway = await prober.probe(url: sampleURL, testedKey: sampleKey)
    #expect(
      badGateway
        == .unreachable(
          failure: .http5xx(statusCode: 502, phrase: "Bad Gateway"),
          testedKey: sampleKey
        )
    )
  }

  @Test("Retries with Range GET when HEAD returns 405 or 501")
  func retriesWithRangeGetOn405And501() async {
    let prober = URLSessionPublicLinkProber(session: makeStubSession())
    let sampleURL = URL(string: "https://img.example.com/202611/hero.jpg")!
    let sampleKey = "202611/hero.jpg"

    for unsupportedStatus in [405, 501] {
      StubURLProtocol.install { req in
        if req.httpMethod == "HEAD" {
          return (httpResponse(url: req.url!, statusCode: unsupportedStatus), Data())
        }
        return (httpResponse(url: req.url!, statusCode: 206), Data([0xFF]))
      }

      let result = await prober.probe(url: sampleURL, testedKey: sampleKey)
      #expect(result.isReachable)
      #expect(result.testedKey == sampleKey)
      #expect((result.latencyMs ?? 0) >= 1)

      let requests = StubURLProtocol.recordedRequests()
      #expect(requests.count == 2)
      #expect(requests[0].httpMethod == "HEAD")
      #expect(requests[1].httpMethod == "GET")
      #expect(requests[1].value(forHTTPHeaderField: "Range") == "bytes=0-0")
    }
  }

  @Test("Reachable 200 reports latency >= 1 ms and tested key")
  func reachableReportsLatency() async {
    let prober = URLSessionPublicLinkProber(session: makeStubSession())
    let sampleURL = URL(string: "https://img.example.com/202611/hero.jpg")!

    StubURLProtocol.install { req in (httpResponse(url: req.url!, statusCode: 200), Data()) }
    let result = await prober.probe(url: sampleURL, testedKey: "202611/hero.jpg")

    #expect(result.isReachable)
    #expect(result.failure == nil)
    #expect(result.testedKey == "202611/hero.jpg")
    #expect((result.latencyMs ?? 0) >= 1)
  }

  @Test("Empty bucket root probe treats 200/403/404 as reachable and DNS/502 as unreachable")
  func emptyBucketRootProbe() async {
    let prober = URLSessionPublicLinkProber(session: makeStubSession())
    let rootURL = URL(string: "https://img.example.com")!

    for okStatus in [200, 403, 404] {
      StubURLProtocol.install { req in (httpResponse(url: req.url!, statusCode: okStatus), Data()) }
      let result = await prober.probe(url: rootURL, testedKey: nil)
      #expect(result.isReachable)
      #expect(result.testedKey == nil)
      #expect((result.latencyMs ?? 0) >= 1)
    }

    StubURLProtocol.install { _ in throw URLError(.dnsLookupFailed) }
    let dns = await prober.probe(url: rootURL, testedKey: nil)
    #expect(dns == .unreachable(failure: .dnsFailed, testedKey: nil))

    StubURLProtocol.install { req in (httpResponse(url: req.url!, statusCode: 502), Data()) }
    let badGateway = await prober.probe(url: rootURL, testedKey: nil)
    #expect(
      badGateway
        == .unreachable(failure: .http5xx(statusCode: 502, phrase: "Bad Gateway"), testedKey: nil)
    )
  }

  @Test("Error copy matches design specification verbatim")
  func errorCopyMatchesDesignSpec() {
    let host = "img.example.com"
    let bucket = "image-hosting"
    let slug = "r2"

    #expect(PublicLinkFailureKind.dnsFailed.shortReason == "DNS lookup failed")
    #expect(PublicLinkFailureKind.dnsFailed.settingsTitle(host: host) == "Can't resolve img.example.com")
    #expect(
      PublicLinkFailureKind.dnsFailed.settingsNextStep(host: host, bucket: bucket, backendSlug: slug)
        == "The domain may be suspended or its DNS isn't set up. Fix it at your registrar, or use Move to New Domain…."
    )

    #expect(PublicLinkFailureKind.http403.shortReason == "HTTP 403 Forbidden")
    #expect(PublicLinkFailureKind.http403.settingsTitle(host: host) == "HTTP 403 Forbidden")
    #expect(
      PublicLinkFailureKind.http403.settingsNextStep(host: host, bucket: bucket, backendSlug: slug)
        == "The bucket isn't public on this domain. Turn on public access for image-hosting."
    )

    #expect(PublicLinkFailureKind.http404.shortReason == "HTTP 404 Not Found")
    #expect(PublicLinkFailureKind.http404.settingsTitle(host: host) == "HTTP 404 Not Found")
    #expect(
      PublicLinkFailureKind.http404.settingsNextStep(host: host, bucket: bucket, backendSlug: slug)
        == "Nothing at this address. Check the URL prefix for r2."
    )

    #expect(PublicLinkFailureKind.tlsError.shortReason == "TLS error")
    #expect(PublicLinkFailureKind.tlsError.settingsTitle(host: host) == "TLS error")
    #expect(
      PublicLinkFailureKind.tlsError.settingsNextStep(host: host, bucket: bucket, backendSlug: slug)
        == "The certificate isn't valid for img.example.com."
    )

    #expect(PublicLinkFailureKind.timedOut.shortReason == "No response in 10 s")
    #expect(PublicLinkFailureKind.timedOut.settingsTitle(host: host) == "No response in 10 s")
    #expect(
      PublicLinkFailureKind.timedOut.settingsNextStep(host: host, bucket: bucket, backendSlug: slug)
        == "img.example.com didn't answer. Try again later."
    )

    let http502 = PublicLinkFailureKind.http5xx(statusCode: 502, phrase: "Bad Gateway")
    #expect(http502.shortReason == "HTTP 502 Bad Gateway")
    #expect(http502.settingsTitle(host: host) == "HTTP 502 Bad Gateway")
    #expect(
      http502.settingsNextStep(host: host, bucket: bucket, backendSlug: slug)
        == "The server in front of the bucket returned an error."
    )
  }

  @Test("CatalogConfiguration.latestAssetKey returns newest active asset key for backend")
  func latestAssetKeyLookup() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-probe-db-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let db = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(db)

    let backend = try CatalogConfiguration.addBackend(
      slug: "r2",
      endpoint: "https://account.r2.cloudflarestorage.com",
      bucket: "image-hosting",
      region: "auto",
      urlPrefix: "https://img.example.com",
      keychainReference: "backend.r2",
      to: db
    )

    // Empty bucket -> nil
    #expect(try CatalogConfiguration.latestAssetKey(backendSlug: "r2", in: db) == nil)
    #expect(try CatalogConfiguration.latestAssetKey(backendSlug: "missing", in: db) == nil)

    // Insert older active, newer active, and newest archived
    try db.write { conn in
      var older = Asset(
        sha256: String(repeating: "1", count: 64),
        backendID: backend.id!,
        key: "202610/older.png",
        byteSize: 100,
        mime: "image/png",
        state: AssetState.active.rawValue,
        uploadedAt: "2026-10-01T00:00:00Z",
        createdAt: "2026-10-01T00:00:00Z",
        updatedAt: "2026-10-01T00:00:00Z"
      )
      try older.insert(conn)

      var newer = Asset(
        sha256: String(repeating: "2", count: 64),
        backendID: backend.id!,
        key: "202611/hero-sunset.jpg",
        byteSize: 200,
        mime: "image/jpeg",
        state: AssetState.active.rawValue,
        uploadedAt: "2026-11-15T12:00:00Z",
        createdAt: "2026-11-15T12:00:00Z",
        updatedAt: "2026-11-15T12:00:00Z"
      )
      try newer.insert(conn)

      var archived = Asset(
        sha256: String(repeating: "3", count: 64),
        backendID: backend.id!,
        key: "202611/archived.jpg",
        byteSize: 300,
        mime: "image/jpeg",
        state: AssetState.archived.rawValue,
        uploadedAt: "2026-11-20T12:00:00Z",
        createdAt: "2026-11-20T12:00:00Z",
        updatedAt: "2026-11-20T12:00:00Z"
      )
      try archived.insert(conn)
    }

    #expect(try CatalogConfiguration.latestAssetKey(backendSlug: "r2", in: db) == "202611/hero-sunset.jpg")
  }
}

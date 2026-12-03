import Foundation
import Testing

@testable import CatalogCore

@Suite(.serialized) struct BackendConnectionCheckTests {
  private final class Stub: URLProtocol {
    static let lock = NSLock()
    nonisolated(unsafe) static var answer: Result<(Int, String), URLError> = .success((200, ""))
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      Self.lock.lock()
      Self.requests.append(request)
      let answer = Self.answer
      Self.lock.unlock()
      switch answer {
      case let .success((status, body)):
        let response = HTTPURLResponse(
          url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
      case let .failure(error):
        client?.urlProtocol(self, didFailWithError: error)
      }
    }
    override func stopLoading() {}
  }

  private actor Prober: PublicLinkProbing {
    let failure: PublicLinkFailureKind?
    var urls: [String] = []
    init(failure: PublicLinkFailureKind? = nil) { self.failure = failure }
    func probe(url: URL, testedKey: String?) async -> PublicLinkCheckResult {
      urls.append(url.absoluteString)
      if let failure { return .unreachable(failure: failure, testedKey: testedKey) }
      return .reachable(latencyMs: 1, testedKey: testedKey)
    }
  }

  private func check(
    _ answer: Result<(Int, String), URLError>, prober: Prober = Prober(),
    connection: BackendConnection = BackendConnection(
      endpoint: "https://s3.invalid", bucket: "images", urlPrefix: "https://img.invalid")
  ) async throws -> BackendCheckReport {
    Stub.answer = answer
    Stub.requests = []
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Stub.self]
    return try await BackendConnectionCheck(
      session: URLSession(configuration: configuration), prober: prober
    ).run(
      connection, credentials: BackendCredentials(accessKeyID: "AKID", secretAccessKey: "SECRET"))
  }

  private func list(_ keys: [String], truncated: Bool = false) -> String {
    "<ListBucketResult><IsTruncated>\(truncated)</IsTruncated>"
      + (truncated ? "<NextContinuationToken>t</NextContinuationToken>" : "")
      + keys.map { "<Contents><Key>\($0)</Key><Size>5</Size></Contents>" }.joined()
      + "</ListBucketResult>"
  }

  /// P passed, F failed, - not checked; in the order of the items.
  private func marks(_ report: BackendCheckReport) -> String {
    #expect(report.results.map(\.item) == BackendCheckItem.allCases)
    return report.results.map {
      switch $0.outcome {
      case .passed: return "P"
      case .failed: return "F"
      case .notChecked: return "-"
      }
    }.joined()
  }

  @Test("Everything works: one signed GET of one page, then one image's link")
  func passes() async throws {
    let prober = Prober()
    let report = try await check(
      .success((200, list(["docs/", "a.txt", "b c.png"], truncated: true))), prober: prober)
    #expect(marks(report) == "PPPP")
    #expect(report.bucketHasImages == true)
    #expect(!report.hasFailures)
    #expect(await prober.urls == ["https://img.invalid/b%20c.png"])
    #expect(Stub.requests.count == 1)
    #expect(Stub.requests.first?.httpMethod == "GET")
    #expect(Stub.requests.first?.value(forHTTPHeaderField: "Authorization") != nil)
  }

  @Test("An empty bucket leaves the public URL unchecked")
  func emptyBucket() async throws {
    let prober = Prober()
    let report = try await check(.success((200, list([]))), prober: prober)
    #expect(marks(report) == "PPP-")
    #expect(report.bucketHasImages == false)
    #expect(!report.hasFailures)
    #expect(await prober.urls.isEmpty)
    let more = try await check(.success((200, list(["a.txt"], truncated: true))))
    #expect(more.bucketHasImages == nil)
  }

  @Test("A public URL that does not open fails alone")
  func publicURL() async throws {
    let body = list(["a.png"])
    #expect(marks(try await check(.success((200, body)), prober: Prober(failure: .http403))) == "PPPF")
    let wrong = BackendConnection(
      endpoint: "https://s3.invalid", bucket: "images", urlPrefix: "img.invalid")
    #expect(marks(try await check(.success((200, body)), connection: wrong)) == "PPPF")
  }

  @Test("The store's answer decides which item failed")
  func storeErrors() async throws {
    func error(_ code: String) -> String {
      "<Error><Code>\(code)</Code><AWSAccessKeyId>AKID</AWSAccessKeyId></Error>"
    }
    let cases: [(Int, String, String)] = [
      (403, error("SignatureDoesNotMatch"), "PF--"),
      (403, error("InvalidAccessKeyId"), "PF--"),
      (400, error("InvalidArgument"), "PF--"),
      (401, "", "PF--"),
      (403, error("AccessDenied"), "PPF-"),
      (404, error("NoSuchBucket"), "P-F-"),
      (301, error("PermanentRedirect"), "P-F-"),
      (404, "<html></html>", "F---"),
      (503, "", "F---"),
      (200, "<html></html>", "F---"),
      (200, "not xml", "F---"),
    ]
    for (status, body, expected) in cases {
      let report = try await check(.success((status, body)))
      #expect(marks(report) == expected, "\(status) \(body)")
      #expect(report.bucketHasImages == nil)
      #expect(!String(describing: report).contains("AKID"))
    }
    #expect(marks(try await check(.failure(URLError(.cannotFindHost)))) == "F---")
  }

  @Test("Wrong input is reported without a request")
  func wrongInput() async throws {
    let cases: [(BackendConnection, String)] = [
      (BackendConnection(endpoint: "nope", bucket: "b", urlPrefix: "https://i.invalid"), "F---"),
      (
        BackendConnection(endpoint: "https://s.invalid", bucket: "", urlPrefix: "https://i.invalid"),
        "--F-"
      ),
    ]
    for (connection, expected) in cases {
      let report = try await check(.success((200, list([]))), connection: connection)
      #expect(marks(report) == expected)
      #expect(Stub.requests.isEmpty)
    }
  }

  @Test("A cancelled check throws instead of reporting a failure")
  func cancelled() async throws {
    await #expect(throws: CancellationError.self) {
      try await check(.failure(URLError(.cancelled)))
    }
  }

  @Test("Progress reports what the one signed request settled, before the public URL is opened")
  func progress() async throws {
    actor Log {
      var entries: [([BackendCheckResult], Int)] = []
      func add(_ results: [BackendCheckResult], probed: Int) { entries.append((results, probed)) }
    }
    Stub.answer = .success((200, list(["a.png"])))
    Stub.requests = []
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Stub.self]
    let prober = Prober()
    let log = Log()
    let check = BackendConnectionCheck(
      session: URLSession(configuration: configuration), prober: prober)
    let connection = BackendConnection(
      endpoint: "https://s3.invalid", bucket: "images", urlPrefix: "https://img.invalid")
    let credentials = BackendCredentials(accessKeyID: "AKID", secretAccessKey: "SECRET")
    _ = try await check.run(connection, credentials: credentials) {
      await log.add($0, probed: await prober.urls.count)
    }
    let entries = await log.entries
    #expect(entries.count == 1)
    #expect(entries.first?.0.map(\.item) == [.endpoint, .credentials, .bucket])
    #expect(entries.first?.1 == 0)

    Stub.answer = .success((403, "<Error><Code>SignatureDoesNotMatch</Code></Error>"))
    _ = try await check.run(connection, credentials: credentials) { await log.add($0, probed: 0) }
    #expect(await log.entries.count == 1)
  }
}

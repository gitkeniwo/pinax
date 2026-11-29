import Foundation
import Testing

@testable import CatalogCore

@Suite(.serialized) struct S3ObjectDeleterTests {
  private static let backend = Backend(
    slug: "r2",
    kind: "r2",
    endpoint: "https://s3.probe.invalid",
    bucket: "images",
    region: "auto",
    urlPrefix: "https://cdn.probe.invalid",
    keychainRef: "r2",
    createdAt: "x",
    updatedAt: "x"
  )
  private static let credentials = BackendCredentials(
    accessKeyID: "AKIDPROBE",
    secretAccessKey: "probe-secret"
  )

  private func makeDeleter() -> S3ObjectDeleter {
    S3ObjectDeleter(
      backend: Self.backend,
      credentials: Self.credentials,
      session: ProbeURLProtocol.session
    )
  }

  @Test("HEAD 400 probes with a signed Range GET and extracts XML Code and Message without leaking keys")
  func head400ExtractsXMLCodeAndMessage() async throws {
    let xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <Error>
        <Code>InvalidAccessKeyId</Code>
        <Message>The AWS Access Key Id you provided does not exist in our records.</Message>
        <AWSAccessKeyId>AKIDPROBE</AWSAccessKeyId>
        <RequestId>req-123</RequestId>
      </Error>
      """
    ProbeURLProtocol.reset(
      headStatus: 400,
      probeReply: .status(400, Data(xml.utf8))
    )

    let deleter = makeDeleter()
    do {
      _ = try await deleter.head(key: "blog/202610/a.png")
      Issue.record("expected ObjectDeleteError.http")
    } catch let error as ObjectDeleteError {
      #expect(
        error
          == .http(
            statusCode: 400,
            body:
              "InvalidAccessKeyId: The AWS Access Key Id you provided does not exist in our records."
          ))
      #expect(!error.description.contains("AKIDPROBE"))
      #expect(!error.description.contains("probe-secret"))
    }

    let requests = ProbeURLProtocol.recordedRequests
    #expect(requests.map(\.httpMethod) == ["HEAD", "GET"])
    let probe = try #require(requests.last)
    #expect(probe.value(forHTTPHeaderField: "Range") == "bytes=0-0")
    let auth = try #require(probe.value(forHTTPHeaderField: "Authorization"))
    #expect(auth.contains("SignedHeaders="))
    #expect(auth.contains("range"))
  }

  @Test("HEAD 400 probe with XML Code only formats just the code")
  func head400ExtractsXMLCodeOnly() async throws {
    let xml = "<Error><Code>RequestTimeTooSkewed</Code></Error>"
    ProbeURLProtocol.reset(
      headStatus: 400,
      probeReply: .status(400, Data(xml.utf8))
    )

    let deleter = makeDeleter()
    await #expect(
      throws: ObjectDeleteError.http(statusCode: 400, body: "RequestTimeTooSkewed")
    ) {
      _ = try await deleter.head(key: "blog/202610/a.png")
    }
  }

  @Test("HEAD 400 falls back to empty body when the probe fails with a network error")
  func head400ProbeNetworkFailureFallback() async throws {
    ProbeURLProtocol.reset(
      headStatus: 400,
      probeReply: .error(URLError(.timedOut))
    )

    let deleter = makeDeleter()
    await #expect(throws: ObjectDeleteError.http(statusCode: 400, body: "")) {
      _ = try await deleter.head(key: "blog/202610/a.png")
    }
    #expect(ProbeURLProtocol.recordedRequests.map(\.httpMethod) == ["HEAD", "GET"])
  }

  @Test("HEAD 400 falls back to empty body when the probe returns non-XML")
  func head400ProbeNonXMLFallback() async throws {
    ProbeURLProtocol.reset(
      headStatus: 400,
      probeReply: .status(400, Data("<html><body>Bad Request</body></html>".utf8))
    )

    let deleter = makeDeleter()
    await #expect(throws: ObjectDeleteError.http(statusCode: 400, body: "")) {
      _ = try await deleter.head(key: "blog/202610/a.png")
    }
  }

  @Test("HEAD 400 falls back to original HEAD error when the probe unexpectedly returns 206")
  func head400ProbeUnexpected206Fallback() async throws {
    ProbeURLProtocol.reset(
      headStatus: 400,
      probeReply: .status(206, Data([0x89]))
    )

    let deleter = makeDeleter()
    await #expect(throws: ObjectDeleteError.http(statusCode: 400, body: "")) {
      _ = try await deleter.head(key: "blog/202610/a.png")
    }
  }
}

private final class ProbeURLProtocol: URLProtocol {
  enum ProbeReply {
    case status(Int, Data)
    case error(Error)
  }

  private struct State {
    var headStatus = 400
    var probeReply: ProbeReply = .status(400, Data())
    var requests: [URLRequest] = []
  }

  nonisolated(unsafe) private static var state = State()
  private static let lock = NSLock()

  static func reset(headStatus: Int, probeReply: ProbeReply) {
    lock.withLock {
      state = State(headStatus: headStatus, probeReply: probeReply, requests: [])
    }
  }

  static var recordedRequests: [URLRequest] {
    lock.withLock { state.requests }
  }

  static var session: URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ProbeURLProtocol.self]
    return URLSession(configuration: configuration)
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let (method, headStatus, probeReply): (String, Int, ProbeReply) = Self.lock.withLock {
      Self.state.requests.append(request)
      return (request.httpMethod ?? "?", Self.state.headStatus, Self.state.probeReply)
    }

    if method == "HEAD" {
      let response = HTTPURLResponse(
        url: request.url!, statusCode: headStatus, httpVersion: "HTTP/1.1", headerFields: [:])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data())
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    switch probeReply {
    case let .error(error):
      client?.urlProtocol(self, didFailWithError: error)
    case let .status(status, body):
      let response = HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: body)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

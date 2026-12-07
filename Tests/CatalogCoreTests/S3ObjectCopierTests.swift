import Foundation
import Testing

@testable import CatalogCore

@Suite(.serialized) struct S3ObjectCopierTests {
  private static func backend(
    bucket: String, endpoint: String = "https://s3.copy.invalid"
  ) -> Backend {
    Backend(
      slug: "r2",
      kind: "r2",
      endpoint: endpoint,
      bucket: bucket,
      region: "auto",
      urlPrefix: "https://cdn.copy.invalid",
      keychainRef: "r2",
      createdAt: "x",
      updatedAt: "x"
    )
  }

  private static let source = backend(bucket: "old-images")
  private static let target = backend(bucket: "new-images")

  private static let success = CopyReply.status(
    200,
    Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <CopyObjectResult><ETag>&quot;abc123&quot;</ETag></CopyObjectResult>
      """.utf8))

  private func makeCopier(maxRetries: Int = 3) -> S3ObjectCopier {
    S3ObjectCopier(
      credentials: BackendCredentials(accessKeyID: "AKIDCOPY", secretAccessKey: "copy-secret"),
      session: CopyURLProtocol.session,
      maxRetries: maxRetries,
      baseRetryDelay: 0
    )
  }

  private func serverSideCopy(
    key: String = "blog/a.png", maxRetries: Int = 3
  ) async throws -> UploadResult {
    try await makeCopier(maxRetries: maxRetries).copyServerSide(
      from: Self.source, key: key, to: Self.target, key: key)
  }

  private static func object(
    contentType: String? = "text/markdown; charset=utf-8",
    cacheControl: String? = "no-cache",
    metadata: [String: String] = [:],
    otherHeaders: [String: String] = [:]
  ) -> S3StoredObject {
    S3StoredObject(
      key: "blog/a.png",
      data: Data("bytes".utf8),
      etag: "\"abc123\"",
      contentType: contentType,
      cacheControl: cacheControl,
      contentLength: 5,
      lastModified: nil,
      metadata: metadata,
      otherHeaders: otherHeaders
    )
  }

  private func expectCreateOnly(_ request: URLRequest) {
    #expect(request.value(forHTTPHeaderField: "If-None-Match") == "*")
    #expect(request.value(forHTTPHeaderField: "If-Match") == nil)
  }

  @Test("Server-side copy sends a signed create-only CopyObject to the target")
  func serverSideRequest() async throws {
    CopyURLProtocol.reset([Self.success])

    let result = try await serverSideCopy(key: "blog/my photo+图.png")

    #expect(result == UploadResult(key: "blog/my photo+图.png", etag: "\"abc123\""))
    let request = try #require(CopyURLProtocol.requests.first)
    #expect(request.httpMethod == "PUT")
    #expect(
      request.url?.absoluteString
        == "https://s3.copy.invalid/new-images/blog/my%20photo%2B%E5%9B%BE.png")
    #expect(
      request.value(forHTTPHeaderField: "x-amz-copy-source")
        == "old-images/blog/my%20photo%2B%E5%9B%BE.png")
    #expect(request.value(forHTTPHeaderField: "x-amz-metadata-directive") == "COPY")
    #expect(request.value(forHTTPHeaderField: "cf-copy-destination-if-none-match") == "*")
    expectCreateOnly(request)
    #expect(request.value(forHTTPHeaderField: "Content-Type") == nil)
    #expect(request.value(forHTTPHeaderField: "Cache-Control") == nil)
    #expect(CopyURLProtocol.bodies == [Data()])

    let authorization = try #require(request.value(forHTTPHeaderField: "Authorization"))
    for header in [
      "cf-copy-destination-if-none-match", "if-none-match", "x-amz-copy-source",
      "x-amz-metadata-directive",
    ] {
      #expect(authorization.contains(header))
    }
  }

  @Test("A 200 answer with an Error body is a failure")
  func errorInSuccessResponse() async {
    let xml = "<Error><Code>InternalError</Code><Message>Try again.</Message></Error>"
    CopyURLProtocol.reset([.status(200, Data(xml.utf8))])

    await #expect(
      throws: S3ObjectCopyError.errorInSuccessResponse(
        key: "blog/a.png", code: "InternalError", message: "Try again.")
    ) {
      _ = try await serverSideCopy()
    }
    #expect(CopyURLProtocol.requests.count == 1)
  }

  @Test(
    "A success answer that cannot be read leaves the outcome unknown",
    arguments: ["", "<CopyObjectResult><ETag>\"abc", "<html></html>"])
  func unreadableSuccess(body: String) async {
    CopyURLProtocol.reset([.status(200, Data(body.utf8))])

    await #expect(throws: S3ObjectCopyError.responseLost(key: "blog/a.png", urlError: nil)) {
      _ = try await serverSideCopy()
    }
  }

  @Test("An occupied key is reported as such and not retried, either way of copying")
  func occupiedKey() async {
    let occupied = UploaderError.objectAlreadyExists(key: "blog/a.png")

    CopyURLProtocol.reset([.status(412, Data())])
    await #expect(throws: occupied) { _ = try await serverSideCopy() }
    #expect(CopyURLProtocol.requests.count == 1)

    CopyURLProtocol.reset([.status(412, Data())])
    await #expect(throws: occupied) {
      _ = try await makeCopier().copyThroughMac(
        Self.object(), to: Self.target, key: "blog/a.png")
    }
    #expect(CopyURLProtocol.requests.count == 1)
  }

  @Test("429 and 5xx are retried with the same conditions")
  func retries() async throws {
    CopyURLProtocol.reset([.status(429, Data()), .status(503, Data()), Self.success])

    _ = try await serverSideCopy()

    #expect(CopyURLProtocol.requests.count == 3)
    CopyURLProtocol.requests.forEach(expectCreateOnly)
  }

  @Test("The last answer is reported when retries run out")
  func retriesRunOut() async {
    CopyURLProtocol.reset([.status(500, Data("down".utf8))])

    await #expect(throws: S3UploaderError.http(statusCode: 500, body: "down")) {
      _ = try await serverSideCopy(maxRetries: 1)
    }
    #expect(CopyURLProtocol.requests.count == 2)
  }

  @Test("A lost response has its own error, either way of copying")
  func lostResponse() async {
    let lost = S3ObjectCopyError.responseLost(key: "blog/a.png", urlError: .networkConnectionLost)

    CopyURLProtocol.reset([.error(URLError(.networkConnectionLost))])
    await #expect(throws: lost) { _ = try await serverSideCopy() }

    CopyURLProtocol.reset([.error(URLError(.networkConnectionLost))])
    await #expect(throws: lost) {
      _ = try await makeCopier().copyThroughMac(
        Self.object(), to: Self.target, key: "blog/a.png")
    }
  }

  @Test("A server-side copy across endpoints is refused before any request")
  func differentEndpoints() async {
    CopyURLProtocol.reset([Self.success])
    let elsewhere = Self.backend(bucket: "new-images", endpoint: "https://other.copy.invalid")

    await #expect(
      throws: S3ObjectCopyError.endpointsDiffer(
        source: Self.source.endpoint, target: elsewhere.endpoint)
    ) {
      _ = try await makeCopier().copyServerSide(
        from: Self.source, key: "a", to: elsewhere, key: "a")
    }
    #expect(CopyURLProtocol.requests.isEmpty)
  }

  @Test("Spellings of one endpoint count as the same endpoint")
  func equivalentEndpoints() async throws {
    CopyURLProtocol.reset([Self.success])
    let respelled = Self.backend(bucket: "new-images", endpoint: "https://S3.copy.invalid:443/")

    _ = try await makeCopier().copyServerSide(
      from: Self.source, key: "a", to: respelled, key: "a")

    #expect(CopyURLProtocol.requests.count == 1)
  }

  @Test("A copy through this machine keeps the bytes and every header")
  func throughMacKeepsHeaders() async throws {
    CopyURLProtocol.reset([.status(200, Data(), headers: ["ETag": "\"abc123\""])])
    let metadata = [
      "sha256": "deadbeef",
      "mtime": "1700000000.5",
      "orig-filename": "=?UTF-8?B?5Zu+LnBuZw==?=",
    ]
    let otherHeaders = [
      "Content-Encoding": "br",
      "Content-Disposition": "attachment; filename=\"a.png\"",
      "Content-Language": "zh-CN",
      "Expires": "Thu, 01 Dec 2033 16:00:00 GMT",
    ]

    let result = try await makeCopier().copyThroughMac(
      Self.object(
        metadata: metadata,
        otherHeaders: otherHeaders.merging(["If-Match": "\"x\""]) { first, _ in first }
      ),
      to: Self.target,
      key: "blog/a.png"
    )

    #expect(result == UploadResult(key: "blog/a.png", etag: "\"abc123\""))
    let request = try #require(CopyURLProtocol.requests.first)
    #expect(request.httpMethod == "PUT")
    #expect(request.url?.absoluteString == "https://s3.copy.invalid/new-images/blog/a.png")
    expectCreateOnly(request)
    #expect(CopyURLProtocol.bodies == [Data("bytes".utf8)])
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "text/markdown; charset=utf-8")
    #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
    for (name, value) in otherHeaders {
      #expect(request.value(forHTTPHeaderField: name) == value)
    }
    for (name, value) in metadata {
      #expect(request.value(forHTTPHeaderField: "x-amz-meta-\(name)") == value)
    }
    let sent = (request.allHTTPHeaderFields ?? [:]).keys.map { $0.lowercased() }
    #expect(sent.filter { $0.hasPrefix("x-amz-meta-") }.count == metadata.count)
    #expect(
      request.value(forHTTPHeaderField: "x-amz-content-sha256")
        == Hashing.sha256(of: Data("bytes".utf8)))
  }

  @Test("Headers the object does not have are not sent")
  func throughMacAddsNothing() async throws {
    CopyURLProtocol.reset([.status(200, Data())])

    _ = try await makeCopier().copyThroughMac(
      Self.object(contentType: nil, cacheControl: nil), to: Self.target, key: "blog/a.png")

    let request = try #require(CopyURLProtocol.requests.first)
    #expect(request.value(forHTTPHeaderField: "Content-Type") == nil)
    #expect(request.value(forHTTPHeaderField: "Cache-Control") == nil)
    let sent = (request.allHTTPHeaderFields ?? [:]).keys.map { $0.lowercased() }
    #expect(!sent.contains { $0.hasPrefix("x-amz-meta-") })
  }

  @Test("A metadata value that cannot be sent unchanged is refused before any request")
  func throughMacRefusesNonASCII() async {
    CopyURLProtocol.reset([.status(200, Data())])

    await #expect(throws: S3UploaderError.nonASCIIHeaderValue("x-amz-meta-note")) {
      _ = try await makeCopier().copyThroughMac(
        Self.object(metadata: ["note": "图"]), to: Self.target, key: "blog/a.png")
    }
    #expect(CopyURLProtocol.requests.isEmpty)
  }
}

private enum CopyReply: Sendable {
  case status(Int, Data, headers: [String: String] = [:])
  case error(URLError)
}

/// Answers requests with the given replies in order, repeating the last one.
private final class CopyURLProtocol: URLProtocol {
  private struct State {
    var replies: [CopyReply] = []
    var requests: [URLRequest] = []
    var bodies: [Data] = []
  }

  nonisolated(unsafe) private static var state = State()
  private static let lock = NSLock()

  static func reset(_ replies: [CopyReply]) {
    lock.withLock { state = State(replies: replies) }
  }

  static var requests: [URLRequest] { lock.withLock { state.requests } }
  static var bodies: [Data] { lock.withLock { state.bodies } }

  static var session: URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [CopyURLProtocol.self]
    return URLSession(configuration: configuration)
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let body = Self.body(of: request)
    let reply = Self.lock.withLock {
      Self.state.requests.append(request)
      Self.state.bodies.append(body)
      return Self.state.replies.count > 1
        ? Self.state.replies.removeFirst() : Self.state.replies[0]
    }
    switch reply {
    case let .error(error):
      client?.urlProtocol(self, didFailWithError: error)
    case let .status(status, data, headers):
      let response = HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}

  /// `URLSession` hands a protocol the body as a stream.
  private static func body(of request: URLRequest) -> Data {
    guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = stream.read(&buffer, maxLength: buffer.count)
      guard count > 0 else { return data }
      data.append(buffer, count: count)
    }
  }
}

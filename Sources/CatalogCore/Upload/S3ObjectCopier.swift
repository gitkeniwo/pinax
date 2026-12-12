import Foundation

public enum S3ObjectCopyError: Error, Equatable, CustomStringConvertible {
  /// A server-side copy was asked to cross endpoints. Nothing was sent.
  case endpointsDiffer(source: String, target: String)
  /// `CopyObject` answered with a success status and an `<Error>` body.
  case errorInSuccessResponse(key: String, code: String?, message: String?)
  /// The write may or may not have happened: no response arrived (`urlError`),
  /// or a success response could not be read (`urlError` is nil). Only a HEAD
  /// of the target can tell.
  case responseLost(key: String, urlError: URLError.Code?)

  public var description: String {
    switch self {
    case let .endpointsDiffer(source, target):
      return "A server-side copy cannot go from \(source) to \(target)."
    case let .errorInSuccessResponse(key, code, message):
      let detail = [code, message].compactMap { $0 }.joined(separator: ": ")
      return "S3 failed to copy \"\(key)\": \(detail.isEmpty ? "unknown error" : detail)"
    case let .responseLost(key, urlError):
      let reason =
        urlError.map { "no response (URL error \($0.rawValue))" } ?? "unreadable response"
      return "The outcome of writing \"\(key)\" is unknown: \(reason)."
    }
  }
}

/// Writes a copy of a stored object under a key that must be free: an occupied
/// key throws `UploaderError.objectAlreadyExists`. Neither way of copying can
/// replace an object, and neither writes to or deletes from the source.
public protocol ObjectCopying: Sendable {
  /// The storage service copies the object (`CopyObject`), headers and all.
  /// Both backends must have the same endpoint.
  func copyServerSide(
    from source: Backend, key sourceKey: String, to target: Backend, key: String
  ) async throws -> UploadResult

  /// Uploads an object already read with `ObjectReading.getObject`, with the
  /// headers it was read with.
  func copyThroughMac(
    _ object: S3StoredObject, to target: Backend, key: String
  ) async throws -> UploadResult
}

public struct S3ObjectCopier: ObjectCopying {
  private let credentials: BackendCredentials
  private let session: URLSession
  private let requestTimeout: TimeInterval
  private let maxRetries: Int
  private let baseRetryDelay: TimeInterval

  /// - Parameters:
  ///   - credentials: for the target. A server-side copy also needs them to be
  ///     able to read the source.
  ///   - maxRetries: after an HTTP 429 or 5xx.
  public init(
    credentials: BackendCredentials,
    session: URLSession = .shared,
    requestTimeout: TimeInterval = 60,
    maxRetries: Int = 3,
    baseRetryDelay: TimeInterval = 0.25
  ) {
    self.credentials = credentials
    self.session = session
    self.requestTimeout = requestTimeout
    self.maxRetries = max(0, maxRetries)
    self.baseRetryDelay = max(0, baseRetryDelay)
  }

  public func copyServerSide(
    from source: Backend, key sourceKey: String, to target: Backend, key: String
  ) async throws -> UploadResult {
    guard Self.normalizedEndpoint(source.endpoint) == Self.normalizedEndpoint(target.endpoint)
    else {
      throw S3ObjectCopyError.endpointsDiffer(source: source.endpoint, target: target.endpoint)
    }
    var request = try putRequest(target: target, key: key)
    request.httpBody = Data()
    request.setValue(
      SigV4Signer.awsEncode("\(source.bucket)/\(sourceKey)", preserveSlash: true),
      forHTTPHeaderField: "x-amz-copy-source"
    )
    request.setValue("COPY", forHTTPHeaderField: "x-amz-metadata-directive")
    // Cloudflare R2 documents its own header for a condition on the target of a
    // copy. Other services ignore it.
    request.setValue("*", forHTTPHeaderField: "cf-copy-destination-if-none-match")

    let (data, _) = try await send(
      request, payloadHash: Hashing.sha256(of: Data()), target: target, key: key)
    let result = CopyObjectResponseParser.parse(data)
    if result.root == "Error" {
      throw S3ObjectCopyError.errorInSuccessResponse(
        key: key, code: result.code, message: result.message)
    }
    guard result.root == "CopyObjectResult", let etag = result.etag else {
      throw S3ObjectCopyError.responseLost(key: key, urlError: nil)
    }
    return UploadResult(key: key, etag: etag)
  }

  /// Every `x-amz-meta-*` header of `object` is sent, including names Pinax
  /// does not write itself. This is the one write that skips
  /// `S3Uploader.allowedMetadata`, and it is only for moving a bucket's objects
  /// to another bucket.
  public func copyThroughMac(
    _ object: S3StoredObject, to target: Backend, key: String
  ) async throws -> UploadResult {
    var request = try putRequest(target: target, key: key)
    request.httpBody = object.data
    if let contentType = object.contentType {
      try S3Uploader.setASCIIHeader(contentType, name: "Content-Type", on: &request)
    }
    if let cacheControl = object.cacheControl {
      try S3Uploader.setASCIIHeader(cacheControl, name: "Cache-Control", on: &request)
    }
    for name in S3ObjectInventory.preservedHeaders {
      if let value = object.otherHeaders[name] {
        try S3Uploader.setASCIIHeader(value, name: name, on: &request)
      }
    }
    // Sent as read: an RFC 2047 value is already ASCII and must not be encoded
    // again. A raw non-ASCII value cannot be sent unchanged, so it is refused.
    for (name, value) in object.metadata {
      try S3Uploader.setASCIIHeader(value, name: "x-amz-meta-\(name)", on: &request)
    }

    let (_, response) = try await send(
      request, payloadHash: Hashing.sha256(of: object.data), target: target, key: key)
    return UploadResult(key: key, etag: response.value(forHTTPHeaderField: "ETag"))
  }

  /// A create-only PUT. There is deliberately no way to ask for anything else.
  private func putRequest(target: Backend, key: String) throws -> URLRequest {
    var request = URLRequest(url: try S3Uploader.objectURL(backend: target, key: key))
    request.httpMethod = "PUT"
    request.timeoutInterval = requestTimeout
    request.setValue("*", forHTTPHeaderField: "If-None-Match")
    return request
  }

  private func send(
    _ request: URLRequest, payloadHash: String, target: Backend, key: String
  ) async throws -> (Data, HTTPURLResponse) {
    var request = request
    request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
    let signer = SigV4Signer(credentials: credentials, region: target.region, service: "s3")
    let signed = try signer.sign(request, payloadHash: payloadHash)
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await S3Retry.data(
        for: signed, session: session, maxRetries: maxRetries, baseDelay: baseRetryDelay)
    } catch let error as URLError where error.code != .cancelled {
      throw S3ObjectCopyError.responseLost(key: key, urlError: error.code)
    }
    guard let http = response as? HTTPURLResponse else {
      throw S3UploaderError.invalidResponse
    }
    if http.statusCode == 412 {
      throw UploaderError.objectAlreadyExists(key: key)
    }
    guard (200..<300).contains(http.statusCode) else {
      throw S3UploaderError.http(
        statusCode: http.statusCode,
        body: String(decoding: data, as: UTF8.self)
      )
    }
    return (data, http)
  }

  private static func normalizedEndpoint(_ endpoint: String) -> String {
    guard let components = URLComponents(string: endpoint),
      let scheme = components.scheme?.lowercased(),
      let host = components.host?.lowercased()
    else {
      return endpoint
    }
    let port = components.port ?? (scheme == "http" ? 80 : 443)
    var path = components.path
    while path.hasSuffix("/") { path.removeLast() }
    return "\(scheme)://\(host):\(port)\(path)"
  }
}

private final class CopyObjectResponseParser: NSObject, XMLParserDelegate {
  private(set) var root: String?
  private(set) var etag: String?
  private(set) var code: String?
  private(set) var message: String?
  private var currentText = ""

  /// `root` is nil when the body is not a complete XML document.
  static func parse(_ data: Data) -> CopyObjectResponseParser {
    let delegate = CopyObjectResponseParser()
    let parser = XMLParser(data: data)
    parser.delegate = delegate
    // A cut-off `<Error>` body is still an error.
    if !parser.parse(), delegate.root != "Error" {
      delegate.root = nil
    }
    return delegate
  }

  func parser(
    _ parser: XMLParser,
    didStartElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?,
    attributes attributeDict: [String: String] = [:]
  ) {
    root = root ?? elementName
    currentText = ""
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    currentText += string
  }

  func parser(
    _ parser: XMLParser,
    didEndElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?
  ) {
    let value = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !value.isEmpty {
      switch elementName {
      case "ETag": etag = value
      case "Code": code = value
      case "Message": message = value
      default: break
      }
    }
    currentText = ""
  }
}

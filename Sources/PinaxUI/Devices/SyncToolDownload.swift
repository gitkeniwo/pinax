import CryptoKit
import Foundation
import Security

/// The sync tool a release offers beside the app. The build writes it into the
/// app's Info.plist, so the app's signature covers the checksum.
struct SyncToolDownload: Sendable {
  static let identifier = "tech.gitkeniwo.pinax-sync"

  var build: Int
  var url: URL
  /// Of the zip, in lowercase hex.
  var sha256: String
  var byteSize: Int64?
  var minimumSystem: OperatingSystemVersion?
}

extension SyncToolDownload {
  /// Nil unless all it takes to fetch and check the tool is there.
  init?(info: [String: Any]) {
    guard let build = (info["PinaxSyncToolBuild"] as? String).flatMap({ Int($0) }),
      let url = (info["PinaxSyncToolURL"] as? String).flatMap({ URL(string: $0) }),
      url.scheme == "https",
      let sha256 = info["PinaxSyncToolSHA256"] as? String,
      sha256.count == 64, sha256.allSatisfy(\.isHexDigit)
    else { return nil }
    self.init(
      build: build, url: url, sha256: sha256.lowercased(),
      byteSize: (info["PinaxSyncToolSize"] as? String).flatMap { Int64($0) },
      minimumSystem: (info["PinaxSyncToolMinimumSystem"] as? String).map { version in
        let parts = version.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        return OperatingSystemVersion(
          majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2])
      })
  }

  var runsHere: Bool {
    minimumSystem.map(ProcessInfo.processInfo.isOperatingSystemAtLeast) ?? true
  }

  // MARK: - Fetching

  static let unreachable = SyncToolError.failed(
    "Pinax could not download the sync tool. Check your connection and try again.")
  static let damaged = SyncToolError.failed(
    "The downloaded sync tool did not pass its checks. Try again.")

  /// Puts what is at an address into a file that does not exist yet.
  typealias Fetch = @Sendable (URL, URL) async throws -> Void

  static let fetch: Fetch = { url, file in
    try await fetch(url, to: file, configuration: .ephemeral)
  }

  static func fetch(_ url: URL, to file: URL, configuration: URLSessionConfiguration) async throws {
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 10 * 60
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    let (downloaded, response) = try await session.download(from: url, delegate: HTTPSOnly())
    defer { try? FileManager.default.removeItem(at: downloaded) }
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }
    try FileManager.default.moveItem(at: downloaded, to: file)
  }

  /// GitHub sends downloads on to another host; never to an open connection.
  private final class HTTPSOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
      request.url?.scheme == "https" ? request : nil
    }
  }

  // MARK: - Checking

  static func sha256(of file: URL) throws -> String {
    let data = try Data(contentsOf: file, options: .mappedIfSafe)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// Whether every architecture in `tool` is as it was signed, under the tool's
  /// own identifier.
  static func isSigned(_ tool: URL) -> Bool {
    var code: SecStaticCode?
    var requirement: SecRequirement?
    guard SecStaticCodeCreateWithPath(tool as CFURL, [], &code) == errSecSuccess, let code,
      SecRequirementCreateWithString("identifier \"\(identifier)\"" as CFString, [], &requirement)
        == errSecSuccess, let requirement
    else { return false }
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
    return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
  }
}

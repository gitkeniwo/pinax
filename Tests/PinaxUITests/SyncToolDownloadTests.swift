import Foundation
@testable import PinaxUI
import Testing

/// The tool a release offers beside the app. Nothing here reaches the network:
/// a stub hands over a file, in folders of the test's own.
@Suite struct SyncToolDownloadTests {
  private let root: URL
  private let installed: URL
  private let brewed: URL
  private let server = Server()
  private static let address = URL(string: "https://example.com/pinax-sync-1.0.0.zip")!

  /// What the address answers, and how often it was asked.
  private final class Server: @unchecked Sendable {
    enum Answer { case file(URL), offline, never }
    private let lock = NSLock()
    private var answer = Answer.offline
    private var asked = 0

    var requests: Int { lock.withLock { asked } }
    func answers(_ new: Answer) { lock.withLock { answer = new } }

    func fetch(_ url: URL, _ file: URL) async throws {
      let answer = lock.withLock {
        asked += 1
        return self.answer
      }
      switch answer {
      case .file(let source): try FileManager.default.copyItem(at: source, to: file)
      case .offline: throw URLError(.notConnectedToInternet)
      case .never: try await Task.sleep(for: .seconds(600))
      }
    }
  }

  init() throws {
    root = FileManager.default.temporaryDirectory.appending(path: "download-\(UUID().uuidString)")
    installed = root.appending(path: "home/bin/pinax-sync")
    brewed = root.appending(path: "brew/bin/pinax-sync")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  private func cleanUp() { try? FileManager.default.removeItem(at: root) }

  /// A tool on offer: signed, zipped, and with the checksum the app knows.
  private struct Offer {
    var tool: URL
    var archive: URL
    var download: SyncToolDownload
  }

  private func offer(
    _ name: String = "offer", version: String = "12",
    identifier: String = SyncToolDownload.identifier, change: (URL) throws -> Void = { _ in }
  ) throws -> Offer {
    let folder = root.appending(path: name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let tool = folder.appending(path: "pinax-sync")
    try SyncToolFixture.build(tool, version: version)
    try SyncToolFixture.sign(tool, identifier: identifier)
    try change(tool)
    let archive = folder.appending(path: "pinax-sync.zip")
    try SyncToolFixture.zip(tool, to: archive)
    let download = SyncToolDownload(
      build: 12, url: Self.address, sha256: try SyncToolDownload.sha256(of: archive),
      byteSize: 9_000_000)
    return Offer(tool: tool, archive: archive, download: download)
  }

  private func process(_ download: SyncToolDownload) -> SyncToolProcess {
    SyncToolProcess(
      executable: installed, others: [brewed], download: download,
      fetch: { [server] in try await server.fetch($0, $1) })
  }

  private func install(version: String, at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try SyncToolFixture.build(url, version: version)
  }

  private func brew(version: String) throws -> URL {
    let cellar = root.appending(path: "brew/Cellar/pinax-sync/1.0/bin/pinax-sync")
    try install(version: version, at: cellar)
    try FileManager.default.createDirectory(
      at: brewed.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: brewed, withDestinationURL: cellar)
    return cellar
  }

  private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  @Test("Install downloads the tool, checks it and puts it in place as it is")
  @MainActor
  func install() async throws {
    defer { cleanUp() }
    let offer = try offer()
    server.answers(.file(offer.archive))
    let tool = process(offer.download)
    #expect(tool.hasSource && tool.isDownload && tool.canInstall && !tool.isInstalled)
    let model = DevicesModel(tool: tool)
    await model.refresh()
    #expect(model.state == .missingTool)
    #expect(DevicesSummary(model).subtitle.contains(PinaxFormat.fileSize(9_000_000)))
    await model.install()
    #expect(server.requests == 1)
    #expect(try Data(contentsOf: installed) == Data(contentsOf: offer.tool))
    #expect(!tool.canInstall)
  }

  enum Fault: CaseIterable {
    case offline, wrongChecksum, changedAfterSigning, otherIdentifier, otherBuild, noZip
  }

  @Test("A download that fails or is not the tool changes nothing, and can be tried again", arguments: Fault.allCases, [nil, "11"])
  func faults(fault: Fault, old: String?) async throws {
    defer { cleanUp() }
    if let old { try install(version: old, at: installed) }
    let before = try? Data(contentsOf: installed)
    let good = try offer()
    var bad = good
    switch fault {
    case .offline: break
    case .wrongChecksum: bad.archive = try offer("other", version: "13").archive
    case .changedAfterSigning:
      bad = try offer("changed") { tool in
        var bytes = try Data(contentsOf: tool)
        let number = try #require(bytes.range(of: Data("CFBundleVersion".utf8)))
        bytes[number.lowerBound - 6] ^= 0x20
        try bytes.write(to: tool)
      }
    case .otherIdentifier: bad = try offer("identifier", identifier: "com.example.tool")
    case .otherBuild: bad = try offer("build", version: "10")
    case .noZip:
      bad.archive = root.appending(path: "page.html")
      try "<html>".write(to: bad.archive, atomically: true, encoding: .utf8)
      bad.download.sha256 = try SyncToolDownload.sha256(of: bad.archive)
    }
    server.answers(fault == .offline ? .offline : .file(bad.archive))
    let expected = fault == .offline ? SyncToolDownload.unreachable : SyncToolDownload.damaged
    await #expect(throws: expected) { try await process(bad.download).install() }
    #expect((try? Data(contentsOf: installed)) == before)
    if old == nil { #expect(!exists(installed.deletingLastPathComponent())) }

    server.answers(.file(good.archive))
    try await process(good.download).install()
    #expect(try Data(contentsOf: installed) == Data(contentsOf: good.tool))
  }

  @Test("An older installed tool is updated by itself; without a connection it stays, quietly")
  func update() async throws {
    defer { cleanUp() }
    let offer = try offer()
    try install(version: "11", at: installed)
    let before = try Data(contentsOf: installed)
    let tool = process(offer.download)
    try await tool.updateIfOlder()
    #expect(server.requests == 1)
    #expect(try Data(contentsOf: installed) == before)
    server.answers(.file(offer.archive))
    try await tool.updateIfOlder()
    #expect(try Data(contentsOf: installed) == Data(contentsOf: offer.tool))
    try await tool.updateIfOlder()
    #expect(server.requests == 2)
  }

  @Test("Without a click nothing is downloaded where there is no tool, or one as new")
  @MainActor
  func noClick() async throws {
    defer { cleanUp() }
    let offer = try offer()
    server.answers(.file(offer.archive))
    let tool = process(offer.download)
    let model = DevicesModel(tool: tool)
    await model.refresh()
    _ = await model.syncForRefresh()
    try await tool.updateIfOlder()
    #expect(server.requests == 0 && !exists(installed))
    try install(version: "12", at: installed)
    try await tool.updateIfOlder()
    try await tool.install()
    #expect(server.requests == 0)
  }

  @Test("A copy Homebrew manages is used and never replaced; the page shows its command")
  @MainActor
  func homebrew() async throws {
    defer { cleanUp() }
    let offer = try offer()
    server.answers(.file(offer.archive))
    let cellar = try brew(version: "11")
    let before = try Data(contentsOf: cellar)
    let tool = process(offer.download)
    #expect(tool.isInstalled && tool.executable == brewed)
    #expect(tool.isHomebrewManaged && tool.isOlderThanSource && !tool.canInstall)
    let model = DevicesModel(tool: tool)
    await model.refresh()
    #expect(model.homebrewCommand == "brew upgrade gitkeniwo/pinax/pinax-sync")
    await model.install()
    // Also through a link where the app would install its own.
    try FileManager.default.createDirectory(
      at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: installed, withDestinationURL: cellar)
    #expect(tool.executable == installed && !tool.canInstall)
    try await tool.install()
    try await tool.updateIfOlder()
    #expect(server.requests == 0)
    #expect(try Data(contentsOf: cellar) == before)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: installed.path) == cellar.path)

    // The app's own copy comes first.
    try FileManager.default.removeItem(at: installed)
    try install(version: "12", at: installed)
    #expect(tool.executable == installed && !tool.isHomebrewManaged)
    await model.refresh()
    #expect(model.homebrewCommand == nil)
  }

  @Test("Cancel stops the download and leaves things as they were")
  @MainActor
  func cancel() async throws {
    defer { cleanUp() }
    let offer = try offer()
    server.answers(.never)
    let model = DevicesModel(tool: process(offer.download))
    await model.refresh()
    let install = Task { await model.install() }
    while server.requests == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.canCancelInstall)
    model.cancelInstall()
    await install.value
    #expect(model.state == .missingTool && model.failure == nil && model.work == nil)
    #expect(model.canInstall && !exists(installed))
  }

  @Test("The app's Info.plist needs a build, a checksum and a secure address")
  func info() throws {
    let whole: [String: Any] = [
      "PinaxSyncToolBuild": "12", "PinaxSyncToolURL": Self.address.absoluteString,
      "PinaxSyncToolSHA256": String(repeating: "A", count: 64), "PinaxSyncToolSize": "9",
      "PinaxSyncToolMinimumSystem": "99.0",
    ]
    let download = try #require(SyncToolDownload(info: whole))
    #expect(download.build == 12 && download.url == Self.address && download.byteSize == 9)
    #expect(download.sha256 == String(repeating: "a", count: 64) && !download.runsHere)
    let tool = SyncToolProcess(executable: installed, download: download)
    #expect(!tool.canInstall && tool.requiredSystem == "99")
    #expect(SyncToolDownload(info: [:]) == nil)
    for (key, value) in [
      ("PinaxSyncToolURL", "http://example.com/tool.zip"), ("PinaxSyncToolSHA256", "abc"),
      ("PinaxSyncToolBuild", ""),
    ] {
      #expect(SyncToolDownload(info: whole.merging([key: value]) { $1 }) == nil)
    }
  }

  @Test("Only a good answer becomes a file", arguments: [200, 404])
  func answers(status: Int) async throws {
    defer { cleanUp() }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    let file = root.appending(path: "answer")
    let url = URL(string: "https://example.com/\(status)")!
    if status == 200 {
      try await SyncToolDownload.fetch(url, to: file, configuration: configuration)
      #expect(try Data(contentsOf: file) == Data("answer".utf8))
    } else {
      await #expect(throws: URLError.self) {
        try await SyncToolDownload.fetch(url, to: file, configuration: configuration)
      }
      #expect(!exists(file))
    }
  }
}

/// Answers with the status its path names.
private final class StubProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    let response = HTTPURLResponse(
      url: url, statusCode: Int(url.lastPathComponent)!, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("answer".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

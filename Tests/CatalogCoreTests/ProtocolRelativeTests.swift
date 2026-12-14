import CatalogCore
import Foundation
import GRDB
import Testing

/// Protocol-relative `//host/…` URLs: found by the scanner, resolved
/// against domains of any scheme, fetched over https and rewritten without a
/// scheme. Git and every request are stubs.
private let current = "https://img.pinax.invalid"
private let legacy = "http://old.pinax.invalid/i"
private let new = "https://cdn.pinax.invalid"

private func found(_ line: String) -> [String] {
  UsageScanner.urls(in: line[...])
}

private struct CleanGit: GitStatusProviding {
  func status(of root: URL) -> SourceGitStatus { .clean }
}

/// A temporary catalog: backend `r2` (prefix `current`, old domain
/// `legacy`), asset `a.png`, and project `blog` with one source.
private struct Fixture {
  let directory: URL
  let site: URL
  let database: DatabasePool
  let source: ProjectSource

  init(_ page: String) throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-relative-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    site = directory.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
    try Data(page.utf8).write(to: site.appendingPathComponent("page.md"))
    source = ProjectSource(label: "site", path: site.path)
    database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(database)
    _ = try CatalogConfiguration.addBackend(
      slug: "r2", endpoint: "https://storage.example.com", bucket: "images", region: "auto",
      urlPrefix: current, keychainReference: "backend.r2", to: database)
    try CatalogConfiguration.addOldDomain(legacy, backendSlug: "r2", in: database)
    try database.write { db in
      _ = try Asset(
        sha256: String(repeating: "1", count: 64), backendID: 1, key: "a.png", byteSize: 1,
        mime: "image/png", uploadedAt: "2024-01-01T00:00:00Z", createdAt: "2024-01-01T00:00:00Z",
        updatedAt: "2024-01-01T00:00:00Z"
      ).insertAndFetch(db)
    }
    _ = try CatalogConfiguration.addProject(
      slug: "blog", name: "blog", keyPrefix: "", backendSlug: "r2", to: database)
    try CatalogConfiguration.setProjectSources(slug: "blog", [source], in: database)
  }

  func scan() throws {
    let scan = try UsageScanner.scan(project: "blog", in: database)
    _ = try CatalogUsage.sync(scan.document, project: "blog", in: database)
  }

  /// `raw_url asset_id` of the latest scan's rows.
  func usage() throws -> [String] {
    try database.read {
      try Row.fetchAll(
        $0,
        sql: """
          SELECT u.raw_url, u.asset_id FROM usage u JOIN project p ON p.id = u.project_id
          WHERE u.last_scan_id = p.last_scan_id ORDER BY u.raw_url
          """
      ).map { "\($0["raw_url"] as String) \(($0["asset_id"] as Int64?).map(String.init) ?? "-")" }
    }
  }

  func plan(_ rules: [RewriteRule]) throws -> RewritePlan {
    try RewritePlanner.plan(project: "blog", rules: rules, database: database, git: CleanGit())
  }

  func remove() { try? FileManager.default.removeItem(at: directory) }
}

private func rewritten(_ plan: RewritePlan) -> String {
  plan.files.first?.newContent.map { String(decoding: $0, as: UTF8.self) } ?? ""
}

@Suite(.migrationGate) struct ProtocolRelativeTests {
  @Test("Found after the start of a line, whitespace or an opener, with a dotted host and a slash")
  func recognized() {
    let url = "//img.example.com/a.png"
    for line in [
      url, "see \(url)", "\t\(url).", "![a](\(url))", "<img src=\"\(url)\">", "src='\(url)'",
      "url(\(url))", "src=\(url) alt", "<\(url)>", "[\(url)]", "`\(url)`",
    ] {
      #expect(found(line) == [url], "\(line)")
    }
    #expect(found("![a](//img.example.com:8443/a.png)") == ["//img.example.com:8443/a.png"])
    let spans = UsageScanner.urlSpans(in: "<//img.example.com/a b.png> //x.example.com/?a=1&amp;b=2"[...])
    #expect(spans.map(\.url) == ["//img.example.com/a b.png", "//x.example.com/?a=1&b=2"])
    #expect(spans.map(\.protocolRelative) == [true, true])
    #expect(spans.map(\.angled) == [true, false])
    #expect(
      found("https://a.example.com/1.png //b.example.com/2.png (http://c.example.com/3.png)")
        == ["https://a.example.com/1.png", "//b.example.com/2.png", "http://c.example.com/3.png"])
  }

  @Test("Not found: the // of a scheme, a comment, a path, or a host without a dot or a slash")
  func ignored() {
    for line in [
      "// comment", "//see img.example.com/a.png", "(// see example.com/x)",
      "a//img.example.com/a.png", "a//b", "//localhost/x", "//img.example.com",
      "//img.example.com.png", "//-bad.example.com/a", "//img..com/a", "//img.example.com:/a",
      "///img.example.com/a.png", "file:///img.example.com/a.png",
    ] {
      #expect(found(line) == [], "\(line)")
    }
    #expect(found("https://img.example.com/a.png") == ["https://img.example.com/a.png"])
    #expect(UsageScanner.urlSpans(in: "HTTPS://img.example.com/a.png"[...]).count == 1)
    #expect(
      found("\"https://a.example.com/p?u=(//b.example.com/q.png\"")
        == ["https://a.example.com/p?u=(//b.example.com/q.png"])
  }

  @Test("Scanned as written and resolved like https, on current and old domains of either scheme")
  func resolves() throws {
    let fixture = try Fixture(
      """
      ![a](//img.pinax.invalid/a.png)
      ![b](https://img.pinax.invalid/a.png)
      ![c](//old.pinax.invalid/i/a.png)
      ![d](//IMG.pinax.invalid:443/a.png?w=1)
      ![e](//img.pinax.invalid:8443/a.png)
      ![f](//elsewhere.invalid/z.png)
      [g](//elsewhere.invalid/page)
      [h](//img.pinax.invalid/notes)

      """)
    defer { fixture.remove() }
    try fixture.scan()
    #expect(
      try fixture.usage() == [
        "//IMG.pinax.invalid:443/a.png?w=1 1", "//elsewhere.invalid/z.png -",
        "//img.pinax.invalid/a.png 1", "//img.pinax.invalid/notes -",
        "//img.pinax.invalid:8443/a.png -", "//old.pinax.invalid/i/a.png 1",
        "https://img.pinax.invalid/a.png 1",
      ])
    let backend = try fixture.database.read { try #require(try Backend.fetchOne($0)) }
    #expect(URLResolver.key(from: "//img.pinax.invalid/a.png", backend: backend) == "a.png")
    #expect(URLResolver.key(from: "img.pinax.invalid/a.png", backend: backend) == nil)
    #expect(
      CatalogUsage.isOldDomain(
        "//old.pinax.invalid/i/a.png", backend: backend, retiredPrefixes: [legacy]))
    #expect(DomainLinks.isUnder("//old.pinax.invalid/i/a.png", prefix: legacy))
    #expect(!DomainLinks.isUnder("//old.pinax.invalid/other/a.png", prefix: legacy))
    // A link with a scheme still has to name the domain's own.
    #expect(!DomainLinks.isUnder("https://old.pinax.invalid/i/a.png", prefix: legacy))
  }

  @Test("Rewritten without a scheme; only what no rule rewrites is left to change by hand")
  func rewrites() throws {
    let fixture = try Fixture(
      """
      ![a](//img.pinax.invalid/a.png) ![b](https://img.pinax.invalid/a.png)
      <img srcset="//img.pinax.invalid/a.png 1x,//img.pinax.invalid/b.png 2x">
      ![c](//img.pinax.invalid/a.png?x=1&amp;y=2)
      ![d](//old.pinax.invalid/kept/a.png)

      """)
    defer { fixture.remove() }
    let plan = try fixture.plan([
      .prefix(from: current, to: new),
      .prefix(from: "http://old.pinax.invalid/i", to: new),
    ])
    #expect(
      rewritten(plan) == """
        ![a](//cdn.pinax.invalid/a.png) ![b](https://cdn.pinax.invalid/a.png)
        <img srcset="//cdn.pinax.invalid/a.png 1x,//img.pinax.invalid/b.png 2x">
        ![c](//cdn.pinax.invalid/a.png?x=1&amp;y=2)
        ![d](//old.pinax.invalid/kept/a.png)

        """)
    #expect(plan.summary.edits == 4)
    // The one after a comma is not read as a URL, and no rule covers the
    // old domain's other folder.
    #expect(plan.summary.protocolRelative == 2)
    #expect(
      plan.protocolRelative.map { "\($0.line) \($0.host)" }
        == ["2 img.pinax.invalid", "4 old.pinax.invalid"])
    // Every new URL is checked with its scheme.
    #expect(plan.targets.allSatisfy { $0.url.hasPrefix("https://") })
    #expect(plan.targets.first?.expectedSHA256 == String(repeating: "1", count: 64))
  }

  @Test("An exact rule may name a protocol-relative URL; the new one keeps that form")
  func exact() throws {
    let fixture = try Fixture("![a](//elsewhere.invalid/z.png)\n![b](https://elsewhere.invalid/z.png)\n")
    defer { fixture.remove() }
    let rule = RewriteRule.exact(from: "//elsewhere.invalid/z.png", to: "\(new)/z.png")
    #expect(RewriteRules.validate([rule]) == [])
    #expect(!RewriteRules.validate([.prefix(from: "//elsewhere.invalid", to: new)]).isEmpty)
    #expect(!RewriteRules.validate([.exact(from: "\(new)/a", to: "//elsewhere.invalid/a")]).isEmpty)
    #expect(
      rewritten(try fixture.plan([rule]))
        == "![a](//cdn.pinax.invalid/z.png)\n![b](https://elsewhere.invalid/z.png)\n")
  }

  @Test("A move from http to https leaves a protocol-relative URL alone and asks for nothing")
  func schemeOnly() throws {
    let fixture = try Fixture("//img.pinax.invalid/a.png\nhttp://img.pinax.invalid/a.png\n")
    defer { fixture.remove() }
    let plan = try fixture.plan([.prefix(from: "http://img.pinax.invalid", to: current)])
    #expect(rewritten(plan) == "//img.pinax.invalid/a.png\nhttps://img.pinax.invalid/a.png\n")
    #expect(plan.summary.edits == 1)
    #expect(plan.summary.skippedByReason == [:])
    #expect(plan.summary.protocolRelative == 0)
  }

  @Test("A domain migration edits as many links as the domain counts")
  func domainMigration() async throws {
    let fixture = try Fixture(
      """
      ![a](//img.pinax.invalid/a.png)
      ![b](https://img.pinax.invalid/a.png)
      ![c](//old.pinax.invalid/i/a.png)

      """)
    defer { fixture.remove() }
    try fixture.scan()
    let counted = try DomainLinks.counts(prefixes: [current, legacy], in: fixture.database)
    let preview = try await DomainMigration.preview(
      backend: "r2", to: new, verifier: OKVerifier(), database: fixture.database, git: CleanGit())
    #expect(counted.values.reduce(0, +) == 3)
    #expect(preview.summary.edits == 3)
    #expect(preview.summary.protocolRelative == 0)
    #expect(!preview.events.contains { if case .protocolRelativeFound = $0 { true } else { false } })
  }

  @Test("Checking an old link and downloading an external image ask over https")
  func fetching() async throws {
    #expect(URLResolver.fetchURL("//a.invalid/x.png")?.absoluteString == "https://a.invalid/x.png")
    #expect(URLResolver.fetchURL("http://a.invalid/x.png")?.absoluteString == "http://a.invalid/x.png")

    let asked = Asked()
    _ = await PublicTargetVerifier(fetcher: asked).verify("//a.invalid/old.png", expectedSHA256: nil)
    #expect(asked.urls == ["https://a.invalid/old.png"])

    let fixture = try Fixture("![a](//elsewhere.invalid/z.png)\n")
    defer { fixture.remove() }
    try fixture.scan()
    let download = Asked()
    _ = try await ExternalMigration.prepare(
      targets: [ExternalMigrationTarget(project: "blog", urls: ["//elsewhere.invalid/z.png"])],
      database: fixture.database, fetcher: download, git: CleanGit(),
      cacheRoot: fixture.directory.appendingPathComponent("cache"))
    #expect(download.urls == ["https://elsewhere.invalid/z.png"])
  }
}

private struct OKVerifier: RewriteTargetVerifying {
  func verify(_ url: String, expectedSHA256: String?) async -> TargetVerification {
    .ok(sha256: expectedSHA256 ?? "fetched")
  }
}

/// Records what it is asked for and finds none of it.
private final class Asked: PublicObjectFetching, @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [String] = []
  var urls: [String] { lock.withLock { seen } }

  func fetch(_ url: URL) async throws -> (data: Data, mime: String?, contentLength: Int64?) {
    lock.withLock { seen.append(url.absoluteString) }
    throw PublicObjectFetchError.notFound(url)
  }
}

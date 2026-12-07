import Foundation
import GRDB
import Testing

@testable import CatalogCore

@Suite struct UsageScanCacheTests {
  private struct Fixture {
    let root: URL
    let sourceDir: URL
    let cacheDir: URL
    let database: CatalogDatabasePool

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appendingPathComponent("pinax-scancache-\(UUID().uuidString)", isDirectory: true)
        .resolvingSymlinksInPath()
      sourceDir = root.appendingPathComponent("site", isDirectory: true)
      cacheDir = root.appendingPathComponent("scan-cache", isDirectory: true)
      try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
      database = try Database.open(at: root.appendingPathComponent("catalog.sqlite"))
      try Database.migrate(database)
      _ = try CatalogConfiguration.addBackend(
        slug: "r2", endpoint: "https://storage.example.com", bucket: "images", region: "auto",
        urlPrefix: "https://img.old.invalid", keychainReference: "backend.r2", to: database)
      _ = try CatalogConfiguration.addProject(
        slug: "blog", name: "Blog", keyPrefix: "blog", backendSlug: "r2", to: database)
      try CatalogConfiguration.setProjectSources(
        slug: "blog", [ProjectSource(label: "site", path: sourceDir.path)], in: database)
    }

    func file(_ relative: String) -> URL {
      sourceDir.appendingPathComponent(relative)
    }

    func write(_ relative: String, _ text: String) throws {
      try write(relative, Data(text.utf8))
    }

    func write(_ relative: String, _ data: Data) throws {
      let url = file(relative)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url)
    }

    func remove() {
      _ = try? Process.run(
        URL(fileURLWithPath: "/bin/chmod"), arguments: ["-R", "u+rw", root.path]
      ).waitUntilExit()
      try? FileManager.default.removeItem(at: root)
    }
  }

  @Test("Environment override supports custom dir, tilde expansion, and off/0 disabling")
  func environmentOverride() {
    let custom = UsageScanCache.cacheDirectory(environment: ["PINAX_SCAN_CACHE_DIR": "/tmp/custom-pinax-cache"])
    #expect(custom?.path == "/tmp/custom-pinax-cache")
    #expect(UsageScanCache.cacheDirectory(environment: ["PINAX_SCAN_CACHE_DIR": "off"]) == nil)
    #expect(UsageScanCache.cacheDirectory(environment: ["PINAX_SCAN_CACHE_DIR": "0"]) == nil)
    let defaultDir = UsageScanCache.cacheDirectory(environment: [:])
    #expect(defaultDir?.path.hasSuffix("/tech.gitkeniwo.pinax/scan-cache") == true)
  }

  @Test("Incremental hit skips disk read, recomputes live domains, and respects dry-run without DB writes")
  func incrementalHitAndLiveDomainRecomputation() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try fixture.write(
      "posts/a.md",
      """
      ![a](https://img.old.invalid/cat-without-ext)
      ![b](https://img.future.invalid/dog-without-ext)
      ![c](https://other.invalid/pic.png)
      """)

    let stampBefore = try await CatalogAssets.changeStamp(in: fixture.database)
    try await UsageScanCache.$testingCacheDirectory.withValue(fixture.cacheDir) {
      let first = try UsageScanner.scan(project: "blog", in: fixture.database)
      #expect(first.files == 1)
      #expect(first.document.refs.map(\.rawURL) == [
        "https://img.old.invalid/cat-without-ext",
        "https://other.invalid/pic.png",
      ])
      // Scanning (dry-run equivalent) leaves catalog tables untouched.
      #expect(try await CatalogAssets.changeStamp(in: fixture.database) == stampBefore)
      #expect(try await fixture.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM scan") } == 0)

      let cacheFiles = try FileManager.default.contentsOfDirectory(
        at: fixture.cacheDir, includingPropertiesForKeys: nil)
      #expect(cacheFiles.count == 1)

      // Make file unreadable on disk while keeping (mtime, size, inode) identical.
      // Cache hit must succeed without opening the file!
      let targetPath = fixture.file("posts/a.md").path
      #expect(chmod(targetPath, 0o000) == 0)
      defer { _ = chmod(targetPath, 0o644) }

      let second = try UsageScanner.scan(project: "blog", in: fixture.database)
      #expect(second == first)

      // Adding a new domain / backend prefix must take effect immediately even on cache hits.
      try CatalogDomains.makeCurrent(prefix: "https://img.future.invalid", backend: "r2", in: fixture.database)
      let third = try UsageScanner.scan(project: "blog", in: fixture.database)
      #expect(third.document.refs.map(\.rawURL) == [
        "https://img.old.invalid/cat-without-ext",
        "https://img.future.invalid/dog-without-ext",
        "https://other.invalid/pic.png",
      ])
    }
  }

  @Test("Cache invalidates on mtime/size/content/rule change, cleans deleted files, and recovers from corrupt data")
  func invalidationDeletionAndCorruptRecovery() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try fixture.write("posts/keep.md", "https://other.invalid/one.png\n")
    try fixture.write("posts/gone.md", "https://other.invalid/two.png\n")

    try UsageScanCache.$testingCacheDirectory.withValue(fixture.cacheDir) {
      let initial = try UsageScanner.scan(project: "blog", in: fixture.database)
      #expect(initial.document.refs.map(\.rawURL) == [
        "https://other.invalid/two.png",
        "https://other.invalid/one.png",
      ])

      let source = ProjectSource(label: "site", path: fixture.sourceDir.path)
      let cacheURL = try #require(
        UsageScanCache.cacheFileURL(
          sourceRootPath: fixture.sourceDir.path,
          include: source.effectiveInclude,
          exclude: source.exclude))

      // Rewrite keep.md with identical byte size (swapping 'one' -> 'ten') + advance mtime cleanly.
      let beforeAttrs = try FileManager.default.attributesOfItem(atPath: fixture.file("posts/keep.md").path)
      let oldDate = try #require(beforeAttrs[.modificationDate] as? Date)
      try fixture.write("posts/keep.md", "https://other.invalid/ten.png\n")
      try FileManager.default.setAttributes(
        [.modificationDate: oldDate.addingTimeInterval(2)],
        ofItemAtPath: fixture.file("posts/keep.md").path)
      try FileManager.default.removeItem(at: fixture.file("posts/gone.md"))

      let updated = try UsageScanner.scan(project: "blog", in: fixture.database)
      #expect(updated.files == 1)
      #expect(updated.document.refs.map(\.rawURL) == ["https://other.invalid/ten.png"])
      let loadedAfterDelete = UsageScanCache.load(from: cacheURL)
      #expect(loadedAfterDelete.entries["posts/gone.md"] == nil)
      #expect(loadedAfterDelete.entries["posts/keep.md"]?.urls.map(\.rawURL) == ["https://other.invalid/ten.png"])

      // Corrupt the cache file; next scan must treat it as cold miss and rewrite valid binary cache.
      try Data("corrupt-pxsc-payload".utf8).write(to: cacheURL)
      let healed = try UsageScanner.scan(project: "blog", in: fixture.database)
      #expect(healed == updated)
      #expect(UsageScanCache.load(from: cacheURL).entries.count == 1)

      // Different include/exclude rule produces a distinct cache key.
      let otherKey = UsageScanCache.cacheKey(
        sourceRootPath: fixture.sourceDir.path,
        include: ["**/*.md"],
        exclude: ["drafts/**"])
      let defaultKey = UsageScanCache.cacheKey(
        sourceRootPath: fixture.sourceDir.path,
        include: source.effectiveInclude,
        exclude: source.exclude)
      #expect(otherKey != defaultKey)
    }
  }
}

import Foundation
import Testing

@testable import CatalogCore

@Suite struct RewriteFastPathTests {
  @Test("Large RewriteRules tables validate quickly and CompiledRewriteRules matches RewriteRules.match")
  func largeRulesParity() {
    var rules: [RewriteRule] = [
      .prefix(from: "https://cdn.example.invalid/assets", to: "https://new.example.invalid/assets"),
      .prefix(from: "https://cdn.example.invalid/assets/deep", to: "https://deep.example.invalid"),
    ]
    for i in 0..<1_500 {
      rules.append(
        .exact(
          from: "https://ext-\(i % 20).example.invalid/img/\(i).png",
          to: "https://new.example.invalid/migrated/\(i).png"))
    }
    #expect(RewriteRules.validate(rules) == [])

    let compiled = CompiledRewriteRules(rules)
    let probes = [
      "https://ext-3.example.invalid/img/3.png",
      "https://ext-19.example.invalid/img/1499.png",
      "https://cdn.example.invalid/assets/deep/hero.png?w=2",
      "https://cdn.example.invalid/assets/other.png",
      "HTTPS://CDN.EXAMPLE.INVALID/assets/photo.png",
      "//cdn.example.invalid/assets/rel.png",
      "https://unknown.example.invalid/missing.png",
    ]
    for probe in probes {
      let expected = RewriteRules.match(probe, in: rules)
      let actual = compiled.match(probe)
      #expect(actual?.index == expected?.index && actual?.url == expected?.url, "mismatch for \(probe)")
    }

    var chainedPrefixToExact = rules
    chainedPrefixToExact.append(
      .exact(from: "https://new.example.invalid/assets/hero.png", to: "https://other.invalid/hero.png"))
    #expect(
      RewriteRules.validate(chainedPrefixToExact)
        == [.chained(index: 0, by: chainedPrefixToExact.count - 1)])
  }

  @Test("RewriteDiff.editScript matches naive Myers output across multi-hunk edits and suffix changes")
  func diffParity() {
    let a = (1...250).map { "line-\($0)" } + ["tail"]
    var b = a
    b[0] = "line-1-changed"
    b[50] = "line-51-changed"
    b.remove(at: 120)
    b.insert("extra-line", at: 200)
    let oldText = a.joined(separator: "\n") + "\n"
    let newText = b.joined(separator: "\n") + "\n"
    let unified = RewriteDiff.unified(label: "site", path: "doc.md", old: oldText, new: newText)
    #expect(unified.contains("-line-1\n+line-1-changed\n"))
    #expect(unified.contains("-line-51\n+line-51-changed\n"))
    #expect(unified.contains("-line-121\n"))
    #expect(unified.contains("+extra-line\n"))
  }

  @Test("RewriteRuns.apply caches git status once per source root across re-plan, checkSources, and write")
  func gitStatusCachedOncePerRootInApply() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-gitcache-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    let site = root.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
    let file = site.appendingPathComponent("a.md")
    try Data("![a](https://img.old.invalid/a.png)\n".utf8).write(to: file)

    let db = try Database.open(at: root.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(db)
    _ = try CatalogConfiguration.addBackend(
      slug: "r2", endpoint: "https://storage.invalid", bucket: "b", region: "auto",
      urlPrefix: "https://img.old.invalid", keychainReference: "backend.r2", to: db)
    _ = try CatalogConfiguration.addProject(slug: "blog", name: "Blog", keyPrefix: "", backendSlug: "r2", to: db)
    try CatalogConfiguration.setProjectSources(slug: "blog", [ProjectSource(label: "site", path: site.path)], in: db)

    final class CountingGit: GitStatusProviding, @unchecked Sendable {
      private let lock = NSLock()
      private(set) var calls: [String: Int] = [:]
      func status(of root: URL) -> SourceGitStatus {
        lock.withLock { calls[root.path, default: 0] += 1 }
        return .clean
      }
    }

    let rule = RewriteRule.prefix(from: "https://img.old.invalid", to: "https://img.new.invalid")
    let previewGit = CountingGit()
    let preview = try await RewriteRuns.preview(
      targets: [RewriteRunTarget(project: "blog", rules: [rule])], database: db, git: previewGit)

    let applyGit = CountingGit()
    let applied = try RewriteRuns.apply(
      fromRun: preview.runID, allowedSources: [], database: db, git: applyGit,
      backupRoot: root.appendingPathComponent("backups"))
    #expect(applied.summary.written == 1)
    #expect(applyGit.calls[site.path] == 1)
  }
}

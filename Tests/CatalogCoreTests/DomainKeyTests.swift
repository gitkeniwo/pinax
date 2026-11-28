import Foundation
import Testing

@testable import CatalogCore

/// `DomainKey` beside the two rules that read links: the one rewriting and
/// counting use, and the one that reads object keys out of a URL.
@Suite struct DomainKeyTests {
  struct Sample: Sendable, CustomTestStringConvertible {
    let a: String
    let b: String
    /// One domain, by `DomainKey` and by `RewriteRules.isUnder`.
    let same: Bool
    /// One domain, by `URLResolver`.
    let resolverSame: Bool

    var testDescription: String { "\(a) vs \(b)" }

    init(_ a: String, _ b: String, _ same: Bool, resolver: Bool? = nil) {
      self.a = a
      self.b = b
      self.same = same
      self.resolverSame = resolver ?? same
    }
  }

  static let samples: [Sample] = [
    Sample("https://img.example.com", "https://img.example.com", true),
    Sample("HTTPS://img.example.com", "https://img.example.com", true),
    Sample("https://IMG.Example.COM", "https://img.example.com", true),
    Sample("http://img.example.com", "https://img.example.com", false),
    Sample("https://img.example.com/", "https://img.example.com", true),
    Sample("https://img.example.com///", "https://img.example.com", true),
    Sample("https://img.example.com/site", "https://img.example.com/site/", true),
    Sample("https://IMG.example.com/site", "https://img.example.com/site", true),
    Sample("https://img.example.com/Site", "https://img.example.com/site", false),
    Sample("https://img.example.com/site", "https://img.example.com/other", false),
    Sample("https://bücher.example", "https://bücher.example", true),
    Sample("https://img.example.com:8443", "https://img.example.com", false),
    // A scheme's default port counts as no port; another port does not.
    Sample("https://img.example.com:443", "https://img.example.com", true),
    Sample("HTTP://img.example.com:80", "http://img.example.com", true),
    Sample("https://img.example.com:443/site", "https://img.example.com/site", true),
    Sample("http://img.example.com:443", "http://img.example.com", false),
    Sample("https://img.example.com:80", "https://img.example.com", false),
    // Where `URLResolver` differs: it ignores the case of non-ASCII letters
    // in a host.
    Sample("https://bÜcher.example", "https://bücher.example", false, resolver: true),
  ]

  @Test("One table: DomainKey and the rewrite rule agree; the resolver's differences", arguments: samples)
  func sampleTable(sample: Sample) {
    #expect((DomainKey.make(sample.a) == DomainKey.make(sample.b)) == sample.same)
    #expect(DomainMigration.sameDomain(sample.a, sample.b) == sample.same)
    for (prefix, other) in [(sample.a, sample.b), (sample.b, sample.a)] {
      let url = RewriteRules.trimmingTrailingSlashes(other) + "/k.png"
      #expect(
        RewriteRules.isUnder(url, prefix: RewriteRules.trimmingTrailingSlashes(prefix))
          == sample.same)
      let backend = Backend(
        slug: "r2", kind: "s3", endpoint: "https://s3.example.com", bucket: "b",
        urlPrefix: prefix, keychainRef: "", createdAt: "t", updatedAt: "t")
      #expect((URLResolver.key(from: url, backend: backend) == "k.png") == sample.resolverSame)
    }
  }

  @Test("The key itself, and what has none")
  func keys() {
    #expect(DomainKey.make(" HTTPS://IMG.Example.com:443/Site/ ") == "https://img.example.com/Site")
    #expect(DomainKey.make("http://img.example.com:443") == "http://img.example.com:443")
    #expect(DomainKey.make("") == nil)
    #expect(DomainKey.make("  / ") == nil)
  }
}

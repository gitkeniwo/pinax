import Foundation
import Testing

@testable import CatalogCore

@Suite struct PathGlobSetTests {
  @Test("Extension fast path matches ProjectSource.defaultInclude identically to PathGlob")
  func defaultIncludeParity() {
    let set = PathGlobSet(patterns: ProjectSource.defaultInclude)
    let paths = [
      "a.md",
      "posts/2026/hello.mdx",
      "docs/guide/intro.markdown",
      "index.html",
      "old/page.htm",
      "src/pages/about.astro",
      "components/Card.vue",
      "routes/+page.svelte",
      "src/App.jsx",
      "src/App.tsx",
      "styles/main.css",
      "styles/theme.scss",
      "config.yml",
      "data/nav.yaml",
      "a.MD",
      "notes.txt",
      "images/photo.png",
      "md",
      "file.",
      "",
    ]
    for path in paths {
      #expect(
        set.matches(path) == PathGlob.matchesAny(ProjectSource.defaultInclude, path),
        "mismatch for \(path)")
    }
  }

  @Test("Adversarial multi-wildcard and multi-globstar patterns execute in linear time")
  func linearTimeAdversarialPatterns() {
    let trickySegment = "*a*b*c*d*e*f*g*h*i*j*k*l*m*"
    let trickyGlobstar = "**/**/**/**/**/*.md"
    let set = PathGlobSet(patterns: [trickySegment, trickyGlobstar])

    let deepNonMatching = String(repeating: "x/", count: 40) + "file.txt"
    let longSegment = String(repeating: "abcdefghijkl", count: 8) + "z"

    let start = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<200 {
      #expect(!set.matches(deepNonMatching))
      #expect(!set.matches(longSegment))
      #expect(!PathGlob.matches(trickySegment, longSegment))
      #expect(!PathGlob.matches(trickyGlobstar, deepNonMatching))
    }
    let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
    #expect(elapsedMs < 500, "Took \(elapsedMs) ms — suspected backtracking blowup")

    #expect(set.matches("a/b/c/d.md"))
    #expect(set.matches("abc_d_e_f_g_h_i_j_k_l_m"))
  }

  @Test("Directory exclusion pruning only skips guaranteed excluded subtrees")
  func directoryExclusionPruning() {
    let set = PathGlobSet(patterns: ["drafts/**", "**/archive/**", "temp", "src/*.md"])
    #expect(set.definitelyExcludesDirectory("drafts"))
    #expect(set.definitelyExcludesDirectory("drafts/2026"))
    #expect(set.definitelyExcludesDirectory("archive"))
    #expect(set.definitelyExcludesDirectory("posts/archive"))
    #expect(!set.definitelyExcludesDirectory("temp"))
    #expect(!set.definitelyExcludesDirectory("src"))
    #expect(!set.definitelyExcludesDirectory("posts"))
    #expect(!set.definitelyExcludesDirectory(""))
  }
}

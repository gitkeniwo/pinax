import CatalogCore
import Foundation
@testable import PinaxUI
import Testing

/// A Used In row's file: the square's letters, whether a command source or a
/// deleted file leaves its actions available, and the paths it copies.
@Suite struct UsedInFileRowTests {
  private let sources: [String: [ProjectSource]] = [
    "blog": [
      ProjectSource(label: "posts", path: "/work/blog"),
      ProjectSource(label: "cms", command: "fetch", workingDirectory: "/work"),
    ]
  ]

  private func row(
    _ file: String, line: Int? = 12, exists: Bool = true
  ) -> UsedInRow {
    UsedInRow(
      project: "blog", file: file, line: line, sources: sources, fileExists: { _ in exists })
  }

  @Test("Extensions map to the square's letters", arguments: [
    ("a.md", "MD"), ("a.markdown", "MD"), ("A.MD", "MD"), ("a.mdx", "MDX"),
    ("a.html", "HTML"), ("a.htm", "HTML"), ("dir/page.HTML", "HTML"),
  ])
  func badgeLetters(path: String, letters: String) {
    #expect(UsageSourceBadge.letters(forPath: path) == letters)
  }

  @Test("Other types and extensionless files keep the document glyph", arguments: [
    "a.astro", "a.txt", "README", "posts/draft", "a.md.bak",
  ])
  func noBadge(path: String) {
    #expect(UsageSourceBadge.letters(forPath: path) == nil)
  }

  @Test("A file in a folder source can be opened, copied and shown")
  func folderSourceFile() {
    let row = row("posts/2025/trip.md")
    #expect(row.canOpen)
    #expect(row.hasPath)
    #expect(row.absolutePath == "/work/blog/2025/trip.md")
    #expect(row.relativePath == "2025/trip.md")
    #expect(row.absolutePathWithLine == "/work/blog/2025/trip.md:12")
    #expect(row.badge == "MD")
  }

  @Test("A deleted file keeps its path but cannot be opened")
  func deletedFile() {
    let row = row("posts/2025/trip.md", exists: false)
    #expect(!row.canOpen)
    #expect(row.localFile.isMissing)
    #expect(row.hasPath)
    #expect(row.absolutePath == "/work/blog/2025/trip.md")
    #expect(row.relativePath == "2025/trip.md")
  }

  @Test("A command source has no local file at all")
  func commandSource() {
    let row = row("cms/posts/hello")
    #expect(row.localFile == .none)
    #expect(!row.canOpen)
    #expect(!row.hasPath)
    #expect(row.absolutePath == nil)
    #expect(row.relativePath == nil)
    #expect(!row.localFile.isMissing)
  }

  @Test("A reference outside every source has no local file")
  func unknownSource() {
    #expect(row("elsewhere/a.md").localFile == .none)
  }

  @Test("The row's file is the Usage file the jump selects")
  func fileID() {
    #expect(
      row("posts/a.md").fileID == UsageFile.makeID(projectSlug: "blog", path: "posts/a.md"))
  }

  @Test("The tooltip names the jump, then the absolute path with the line")
  func tooltip() {
    #expect(
      row("posts/a.md").tooltip(action: "Show Images in Document")
        == "Show Images in Document\n/work/blog/a.md:12")
    #expect(
      row("posts/a.md", line: nil).tooltip(action: "Show Images in Document")
        == "Show Images in Document\n/work/blog/a.md")
  }

  @Test("A command source's tooltip falls back to project and path")
  func commandTooltip() {
    #expect(
      row("cms/hello").tooltip(action: "Show Images in Document")
        == "Show Images in Document\nblog · hello:12")
  }

  @Test("The Open File rule still passes only an existing folder-source file")
  func urlRule() {
    #expect(
      UsageSourceFile.url(
        project: "blog", path: "posts/a.md", sources: sources, fileExists: { _ in true })
        == URL(fileURLWithPath: "/work/blog/a.md"))
    #expect(
      UsageSourceFile.url(
        project: "blog", path: "posts/a.md", sources: sources, fileExists: { _ in false })
        == nil)
  }

  @Test("The inspector's rows carry their location")
  func stateRows() {
    let usage = LiveUsageSet(
      references: [
        LiveUsageReference(
          assetID: 1, projectSlug: "blog", sourceReference: "posts/a.md#L4",
          rawURL: "https://cdn.example/a.jpg", kind: "markdown", isOldDomain: false)
      ], assets: [:], scannedProjects: ["blog"], projectSources: sources)
    guard case let .used(rows, _, _) = UsedInState(usage) else {
      Issue.record("not used")
      return
    }
    #expect(rows[0].path == "a.md")
    #expect(rows[0].line == 4)
    #expect(rows[0].absolutePath == "/work/blog/a.md")
    #expect(rows[0].fileID == UsageFile.makeID(projectSlug: "blog", path: "posts/a.md"))
  }
}

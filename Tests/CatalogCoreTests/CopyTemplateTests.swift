import CatalogCore
import Testing

/// Template rendering is a pure function of the template and the fields;
/// unknown placeholders are left as written and reported.
@Suite struct CopyTemplateTests {
  private let fields = CopyFields(
    url: "https://img.example.com/blog/a.png", filename: "Screen Shot.v2.png",
    width: 800, height: 600, key: "blog/a.png", projects: ["blog", "notes"])

  @Test("Each placeholder renders its own field", arguments: [
    ("{url}", "https://img.example.com/blog/a.png"),
    ("{filename}", "Screen Shot.v2.png"),
    ("{name}", "Screen Shot.v2"),
    ("{width}", "800"),
    ("{height}", "600"),
    ("{key}", "blog/a.png"),
    ("{project}", "blog, notes"),
  ])
  func placeholder(template: String, expected: String) {
    #expect(CopyTemplate.render("<" + template + ">", fields: fields) == "<" + expected + ">")
  }

  @Test("Missing dimensions and projects render empty")
  func missingValues() {
    var bare = fields
    bare.width = nil
    bare.height = nil
    bare.projects = []
    #expect(CopyTemplate.render("{width}x{height}|{project}|", fields: bare) == "x||")
  }

  @Test("Several assets render one line each, in order")
  func lines() {
    var second = fields
    second.key = "blog/b.png"
    #expect(CopyTemplate.render("{key}", lines: [second, fields]) == "blog/b.png\nblog/a.png")
  }

  @Test("Unknown placeholders stay as written and are reported")
  func unknownPlaceholders() {
    let template = "{url} {URL} {nmae} {} {url"
    #expect(
      CopyTemplate.render(template, fields: fields)
        == "https://img.example.com/blog/a.png {URL} {nmae} {} {url")
    #expect(CopyTemplate.unknownPlaceholders(in: template) == ["{URL}", "{nmae}"])
    #expect(
      CopyTemplate.unknownPlaceholders(
        in: CopyTemplate.placeholders.map { "{\($0)}" }.joined()
      ).isEmpty)
  }

  @Test("Name strips leading path components and the final extension")
  func nameStripsPathAndExtension() {
    var nested = fields
    nested.filename = "blog/2026/Screen Shot.v2.png"
    #expect(nested.name == "Screen Shot.v2")
    #expect(CopyTemplate.render("{name}", fields: nested) == "Screen Shot.v2")
    #expect(CopyFields.name(fromFilename: "") == "")
  }

  @Test("Custom templates substitute special characters verbatim without escaping")
  func customTemplatesDoNotEscape() {
    let special = CopyFields(
      url: "https://img.example.com/a.png?x=1&y=2",
      filename: #"a ]"<b>&'c.png"#,
      width: 800, height: 600, key: "blog/a.png", projects: [])
    #expect(
      CopyTemplate.render("![{name}]({url})", fields: special)
        == #"![a ]"<b>&'c](https://img.example.com/a.png?x=1&y=2)"#)
    #expect(
      CopyTemplate.render(#"<img src="{url}" alt="{name}">"#, fields: special)
        == #"<img src="https://img.example.com/a.png?x=1&y=2" alt="a ]"<b>&'c">"#)
  }

  @Test("Built-in Markdown and HTML match UploadOutput.format across entry points")
  func builtInMarkdownAndHTMLMatchUploadOutput() throws {
    let timestamp = "2026-11-30T00:00:00Z"
    let backend = Backend(
      id: 1, slug: "r2", kind: "r2", endpoint: "https://r2.example.com",
      bucket: "images", region: "auto", urlPrefix: "https://img.example.com",
      keychainRef: "r2", createdAt: timestamp, updatedAt: timestamp)
    let asset = Asset(
      id: 1, sha256: String(repeating: "a", count: 64), backendID: 1,
      key: "blog/shot.png", byteSize: 42, width: 800, height: 600,
      mime: "image/png", originalFilename: #"nested/a ]"<b>&'c.png"#,
      uploadedAt: timestamp, createdAt: timestamp, updatedAt: timestamp)
    let item = CatalogAssetItem(asset: asset, backend: backend)
    let outcome = UploadOutcome(
      sha256: asset.sha256, key: asset.key, url: item.url, mime: asset.mime,
      originalFilename: asset.originalFilename ?? asset.key,
      byteSize: asset.byteSize, width: asset.width, height: asset.height,
      uploadedAt: asset.uploadedAt, deduplicated: false, dryRun: false)
    let uploadFields = CopyFields(upload: outcome)
    let itemFields = CopyFields(item: item, projects: [])

    let expectedMarkdown =
      #"![a \]"<b>&'c](https://img.example.com/blog/shot.png)"#
    let expectedHTML =
      #"<img src="https://img.example.com/blog/shot.png" alt="a ]&quot;&lt;b&gt;&amp;'c" width="800" height="600">"#

    #expect(try UploadOutput.format([outcome], as: .markdown) == expectedMarkdown)
    #expect(UploadOutput.markdown(for: uploadFields) == expectedMarkdown)
    #expect(UploadOutput.markdown(for: itemFields) == expectedMarkdown)

    #expect(try UploadOutput.format([outcome], as: .html) == expectedHTML)
    #expect(UploadOutput.html(for: uploadFields) == expectedHTML)
    #expect(UploadOutput.html(for: itemFields) == expectedHTML)

    // URLs containing `&` are HTML-escaped in `src`, untouched in Markdown.
    let queryOutcome = UploadOutcome(
      sha256: asset.sha256, key: asset.key,
      url: "https://img.example.com/blog/shot.png?w=1&h=2", mime: asset.mime,
      originalFilename: "a.png", byteSize: 42, width: 10, height: 20,
      uploadedAt: timestamp, deduplicated: false, dryRun: false)
    #expect(
      try UploadOutput.format([queryOutcome], as: .html)
        == #"<img src="https://img.example.com/blog/shot.png?w=1&amp;h=2" alt="a" width="10" height="20">"#)
    #expect(
      UploadOutput.html(for: CopyFields(upload: queryOutcome))
        == #"<img src="https://img.example.com/blog/shot.png?w=1&amp;h=2" alt="a" width="10" height="20">"#)
    #expect(
      UploadOutput.markdown(for: CopyFields(upload: queryOutcome))
        == "![a](https://img.example.com/blog/shot.png?w=1&h=2)")
  }

  @Test("Built-in HTML omits width and height when either dimension is missing")
  func builtInHTMLOmitsMissingDimensions() throws {
    let noDimensions = UploadOutcome(
      sha256: String(repeating: "b", count: 64),
      key: "blog/vector.svg",
      url: "https://img.example.com/blog/vector.svg",
      mime: "image/svg+xml",
      originalFilename: "blog/vector.svg",
      byteSize: 10, width: nil, height: nil,
      uploadedAt: "2026-11-30T00:00:00Z",
      deduplicated: false, dryRun: false)
    let expected = #"<img src="https://img.example.com/blog/vector.svg" alt="vector">"#
    #expect(try UploadOutput.format([noDimensions], as: .html) == expected)
    #expect(UploadOutput.html(for: CopyFields(upload: noDimensions)) == expected)

    var halfDimensions = CopyFields(upload: noDimensions)
    halfDimensions.width = 400
    #expect(UploadOutput.html(for: halfDimensions) == expected)
  }
}

import Foundation
import GRDB
import Testing

@testable import CatalogCore

/// A measuring run over a temporary catalog. The bucket is a fake held in
/// memory, and every host is `.invalid`.
@Suite struct OptimizeDryRunTests {
  /// Saves well over the threshold when recompressed.
  private static let big = jpeg(seed: 1, quality: 1.0)
  private static let otherBig = jpeg(seed: 2, quality: 1.0)
  /// Already compressed harder than the default quality.
  private static let small = jpeg(seed: 3, quality: 0.4)

  private static func jpeg(seed: UInt64, quality: Double) -> Data {
    try! CompressionFixtures.jpeg(
      CompressionFixtures.photo(width: 900, height: 600, seed: seed), quality: quality)
  }

  private static func copy(of data: Data) -> CompressedImage {
    ImageCompressor.compress(data, options: .default).compressedImage!
  }

  @Test("The backend's active JPEGs and PNGs are selected; other types are only counted")
  func selection() throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    try catalog.add("p/a.jpg", bytes: 10)
    try catalog.add("p/b.png", bytes: 20, mime: "image/png")
    try catalog.add("p/c.gif", bytes: 30, mime: "image/gif")
    try catalog.add("p/archived.jpg", bytes: 40, state: "archived")
    try catalog.add("q/d.jpg", bytes: 50)
    try catalog.add("P/e.jpg", bytes: 60)
    try catalog.add("p/elsewhere.jpg", bytes: 70, backendID: 2)

    let under = try catalog.select(prefix: "p/")
    #expect(under.images.map(\.key) == ["p/a.jpg", "p/b.png"])
    #expect(under.totals == OptimizeTotals(images: 2, bytes: 30))
    #expect(under.totals(of: .jpeg) == OptimizeTotals(images: 1, bytes: 10))
    #expect(under.totals(of: .png) == OptimizeTotals(images: 1, bytes: 20))
    #expect(under.png == OptimizeTotals())
    #expect(under.other == OptimizeTotals(images: 1, bytes: 30))
    #expect(under.notIncluded == ["gif": OptimizeTotals(images: 1, bytes: 30)])
    #expect(
      try catalog.select().images.map(\.key) == ["p/a.jpg", "p/b.png", "q/d.jpg", "P/e.jpg"])
  }

  @Test("Formats left out are counted per format with the other types")
  func onlyOneFormat() throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    try catalog.add("a.jpg", bytes: 10)
    try catalog.add("b.png", bytes: 20, mime: "image/png")
    try catalog.add("c.png", bytes: 25, mime: "image/png")
    try catalog.add("d.gif", bytes: 30, mime: "image/gif")
    try catalog.add("e.webp", bytes: 40, mime: "image/webp")
    try catalog.add("f.svg", bytes: 50, mime: "image/svg+xml")

    let jpegOnly = try catalog.select(formats: [.jpeg])
    #expect(jpegOnly.images.map(\.key) == ["a.jpg"])
    #expect(jpegOnly.png == OptimizeTotals(images: 2, bytes: 45))
    #expect(jpegOnly.other == OptimizeTotals(images: 3, bytes: 120))
    #expect(
      jpegOnly.notIncluded == [
        "png": OptimizeTotals(images: 2, bytes: 45), "gif": OptimizeTotals(images: 1, bytes: 30),
        "webp": OptimizeTotals(images: 1, bytes: 40), "svg": OptimizeTotals(images: 1, bytes: 50),
      ])

    let pngOnly = try catalog.select(formats: [.png])
    #expect(pngOnly.images.map(\.key) == ["b.png", "c.png"])
    #expect(pngOnly.png == OptimizeTotals())
    #expect(pngOnly.other == OptimizeTotals(images: 4, bytes: 130))
    #expect(pngOnly.notIncluded["jpeg"] == OptimizeTotals(images: 1, bytes: 10))
    #expect(OptimizeSelection.formatName(mime: "image/x-ms-bmp") == "ms-bmp")
    #expect(OptimizeSelection.formatName(mime: "") == "other")
  }

  @Test("Names match the whole last component, case included, alone, together and with a prefix")
  func names() throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    for key in [
      "p/1/full.jpg", "p/1/sq.jpg", "p/1/w1024.jpg", "p/2/Full.jpg", "p/2/xfull.jpg",
      "s/1/full.jpg", "full.jpg", "full.jpg/other.jpg",
    ] {
      try catalog.add(key)
    }
    try catalog.add("p/1/sq-mask.png", mime: "image/png")

    #expect(
      try catalog.select(names: ["full.jpg"]).images.map(\.key)
        == ["p/1/full.jpg", "s/1/full.jpg", "full.jpg"])
    #expect(
      try catalog.select(names: ["full.jpg", "sq.jpg"]).images.map(\.key)
        == ["p/1/full.jpg", "p/1/sq.jpg", "s/1/full.jpg", "full.jpg"])
    #expect(
      try catalog.select(prefix: "p/", names: ["full.jpg", "sq.jpg"]).images.map(\.key)
        == ["p/1/full.jpg", "p/1/sq.jpg"])
    #expect(try catalog.select(names: ["FULL.JPG"]).images.isEmpty)
    #expect(try catalog.select(names: ["full.jpg"]).totals(of: .png).images == 0)
    #expect(try catalog.select(names: ["sq-mask.png"]).images.map(\.key) == ["p/1/sq-mask.png"])
  }

  @Test("Globs cover the whole key; any one is enough, and the prefix and names still apply")
  func matches() throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    for key in [
      "status/originals/a.jpg", "status/originals/2024/03/b.jpg",
      "status/originals/2024/03/sq.jpg", "status/originals-old/c.jpg", "pix/originals/d.jpg",
      "old/status/originals/e.jpg", "Status/originals/f.jpg",
    ] {
      try catalog.add(key, bytes: 10)
    }
    try catalog.add("status/originals/2024/g.png", bytes: 20, mime: "image/png")
    try catalog.add("pix/originals/h.png", bytes: 40, mime: "image/png")
    try catalog.add("status/originals/i.gif", bytes: 30, mime: "image/gif")
    try catalog.add("status/originals/archived.jpg", state: "archived")
    try catalog.add("status/originals/elsewhere.jpg", backendID: 2)

    let everything = try catalog.select(matches: ["status/originals/**"])
    #expect(
      everything.images.map(\.key) == [
        "status/originals/a.jpg", "status/originals/2024/03/b.jpg",
        "status/originals/2024/03/sq.jpg", "status/originals/2024/g.png",
      ])
    #expect(everything.totals(of: .png) == OptimizeTotals(images: 1, bytes: 20))
    #expect(everything.other == OptimizeTotals(images: 1, bytes: 30))
    #expect(
      try catalog.select(matches: ["status/originals/*"]).images.map(\.key)
        == ["status/originals/a.jpg"])
    // The union, with a row that both cover counted once.
    #expect(
      try catalog.select(
        matches: ["status/originals/*", "pix/**", "status/originals/a.*"]
      ).images.map(\.key) == ["status/originals/a.jpg", "pix/originals/d.jpg", "pix/originals/h.png"])
    // A glob is over the whole key, not over what follows the prefix.
    #expect(try catalog.select(prefix: "status/", matches: ["originals/**"]).images.isEmpty)
    #expect(
      try catalog.select(prefix: "status/originals/2024/", matches: ["**/b.jpg", "pix/**"])
        .images.map(\.key) == ["status/originals/2024/03/b.jpg"])
    #expect(
      try catalog.select(names: ["sq.jpg", "d.jpg"], matches: ["status/**"]).images.map(\.key)
        == ["status/originals/2024/03/sq.jpg"])
    #expect(
      try catalog.select(prefix: "pix/", names: ["sq.jpg"], matches: ["status/**"]).images.isEmpty)
    #expect(throws: KeyGlobError.badPattern("[", .unclosedClass)) {
      _ = try catalog.select(matches: ["status/**", "["])
    }
  }

  @Test("A run measures and records only what its globs cover")
  func matchedRun() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    for key in ["status/originals/x/a.jpg", "status/originals/b.jpg", "pix/originals/c.jpg"] {
      try catalog.add(key, data: Data(key.utf8))
      bucket.put(key, Data(key.utf8))
    }
    let patterns = ["status/originals/**/*.jpg", "nothing/*"]
    let result = try await catalog.run(bucket, matches: patterns, sample: nil)

    let inside = ["status/originals/b.jpg", "status/originals/x/a.jpg"]
    #expect(bucket.reads.sorted() == inside)
    #expect(result.report.params.matches == patterns)
    let record = try #require(try RunLog.run(result.runID, in: catalog.database))
    let params = try JSONDecoder().decode(OptimizeRunParams.self, from: Data(record.params.utf8))
    #expect(params.matches == patterns)
    let events = try RunLog.events(of: result.runID, in: catalog.database).map(\.event)
    guard case let .optimizeSelected(selected) = events.first else {
      Issue.record("no selection")
      return
    }
    #expect(selected.images.map(\.key).sorted() == inside)

    await #expect(
      throws: OptimizeError.noImages(backend: "r2", prefix: "", names: [], matches: ["x/**"])
    ) {
      _ = try await catalog.run(bucket, matches: ["x/**"], sample: nil)
    }
    await #expect(throws: KeyGlobError.self) {
      _ = try await catalog.run(bucket, matches: ["["], sample: nil)
    }
    #expect(try RunLog.runs(in: catalog.database).count == 1)
    #expect(
      OptimizeError.noImages(backend: "r2", prefix: "p/", names: [], matches: ["a/*", "b/*"])
        .description
        == "No active JPEG or PNG assets on backend r2 under \"p/\" matching \"a/*\" or \"b/*\".")
  }

  @Test("Parameters recorded without globs or asset_ids still decode, as none")
  func paramsWithoutMatches() throws {
    let params = OptimizeRunParams(
      backend: "r2", prefix: "p/", names: ["a.jpg"], matches: ["p/**"], assetIDs: [1, 2],
      options: .default, sample: 5, seed: 9)
    var object = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(params)) as? [String: Any])
    #expect(object.removeValue(forKey: "matches") as? [String] == ["p/**"])
    #expect(object.removeValue(forKey: "asset_ids") as? [Int] == [1, 2])
    let old = try JSONDecoder().decode(
      OptimizeRunParams.self, from: JSONSerialization.data(withJSONObject: object))
    var expected = params
    expected.matches = []
    expected.assetIDs = []
    #expect(old == expected)
  }

  @Test("The recorded fingerprint leaves out the upload convert set; old ones still decode")
  func fingerprintWithoutConvertSet() throws {
    let all = CompressionOptions(longestEdge: nil, quality: 60, removesMetadata: false)
    var none = all
    none.convertsToJPEG = []
    var some = all
    some.convertsToJPEG = [.webp]
    for options in [all, none, some] {
      let params = OptimizeRunParams(
        backend: "r2", prefix: "", names: [], options: options, sample: nil, seed: nil)
      #expect(params.fingerprint == "v2-enone-s60-m0")
      #expect(params.formats == [.jpeg, .png])
    }
    // A run recorded before: the convert set in the fingerprint, no formats.
    let params = OptimizeRunParams(
      backend: "r2", prefix: "", names: [], options: all, sample: nil, seed: nil)
    var object = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(params)) as? [String: Any])
    object["fingerprint"] = "enone-q60-m0-cheic.jxl.bmp.tiff.png"
    #expect(object.removeValue(forKey: "formats") as? [String] == ["jpeg", "png"])
    let old = try JSONDecoder().decode(
      OptimizeRunParams.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.fingerprint == "enone-q60-m0-cheic.jxl.bmp.tiff.png")
    #expect(old.formats == [.jpeg])
    #expect(old.compressionOptions.quality == 60)
  }

  @Test("Asset IDs select active JPEGs and PNGs on the backend and combine with prefix, names and globs")
  func assetIDsSelection() throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let id1 = try catalog.add("p/a.jpg", bytes: 10)
    let id2 = try catalog.add("p/b.jpg", bytes: 20)
    let id3 = try catalog.add("q/a.jpg", bytes: 30)
    let pngID = try catalog.add("p/c.png", bytes: 40, mime: "image/png")
    let archivedID = try catalog.add("p/archived.jpg", bytes: 50, state: "archived")
    let elsewhereID = try catalog.add("p/elsewhere.jpg", bytes: 60, backendID: 2)

    // Empty keeps all active assets on the backend.
    #expect(
      try catalog.select(assetIDs: []).images.map(\.key)
        == ["p/a.jpg", "p/b.jpg", "q/a.jpg", "p/c.png"])
    // Single, multiple, and duplicate IDs preserve asset-id order without duplicates.
    #expect(try catalog.select(assetIDs: [id2]).images.map(\.key) == ["p/b.jpg"])
    #expect(
      try catalog.select(assetIDs: [id3, id1, id3]).images.map(\.key) == ["p/a.jpg", "q/a.jpg"])
    // Unknown, archived and other-backend IDs; a PNG is selected.
    #expect(try catalog.select(assetIDs: [999_999]).images.isEmpty)
    #expect(try catalog.select(assetIDs: [id1, 999_999]).images.map(\.key) == ["p/a.jpg"])
    let pngSelection = try catalog.select(assetIDs: [pngID])
    #expect(pngSelection.images.map(\.key) == ["p/c.png"])
    #expect(pngSelection.png == OptimizeTotals())
    let ignored = try catalog.select(assetIDs: [archivedID, elsewhereID])
    #expect(ignored.images.isEmpty && ignored.png.images == 0 && ignored.other.images == 0)

    // Combined with prefix, names, and matches.
    #expect(
      try catalog.select(prefix: "p/", assetIDs: [id1, id3]).images.map(\.key) == ["p/a.jpg"])
    #expect(
      try catalog.select(names: ["a.jpg"], assetIDs: [id1, id2]).images.map(\.key) == ["p/a.jpg"])
    #expect(
      try catalog.select(matches: ["q/**"], assetIDs: [id1, id3]).images.map(\.key) == ["q/a.jpg"])
    #expect(
      try catalog.select(prefix: "q/", names: ["b.jpg"], assetIDs: [id1, id2]).images.isEmpty)
  }

  @Test("A run measures and records only what its asset IDs cover")
  func assetIDsRun() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    let id1 = try catalog.add("p/a.jpg", data: Data("a".utf8))
    _ = try catalog.add("p/b.jpg", data: Data("b".utf8))
    let id3 = try catalog.add("q/c.jpg", data: Data("c".utf8))
    let pngID = try catalog.add("p/d.png", data: Data("d".utf8), mime: "image/png")
    let gifID = try catalog.add("p/e.gif", data: Data("e".utf8), mime: "image/gif")
    for key in ["p/a.jpg", "p/b.jpg", "q/c.jpg", "p/d.png"] {
      bucket.put(key, Data(key.suffix(1).utf8))
    }

    let wanted = [id3, id1, 999_999]
    let result = try await catalog.run(bucket, assetIDs: wanted, sample: nil)
    #expect(bucket.reads.sorted() == ["p/a.jpg", "q/c.jpg"])
    #expect(result.report.params.assetIDs == wanted)
    let record = try #require(try RunLog.run(result.runID, in: catalog.database))
    let params = try JSONDecoder().decode(OptimizeRunParams.self, from: Data(record.params.utf8))
    #expect(params.assetIDs == wanted)
    let events = try RunLog.events(of: result.runID, in: catalog.database).map(\.event)
    guard case let .optimizeSelected(selected) = events.first else {
      Issue.record("no selection")
      return
    }
    #expect(selected.images.map(\.key) == ["p/a.jpg", "q/c.jpg"])

    await #expect(
      throws: OptimizeError.noImages(
        backend: "r2", prefix: "", names: [], matches: [], assetIDs: [gifID, 999_999])
    ) {
      _ = try await catalog.run(bucket, assetIDs: [gifID, 999_999], sample: nil)
    }
    await #expect(
      throws: OptimizeError.noImages(
        backend: "r2", prefix: "", names: [], matches: [], assetIDs: [pngID], formats: [.jpeg])
    ) {
      _ = try await catalog.run(bucket, assetIDs: [pngID], formats: [.jpeg], sample: nil)
    }
    #expect(
      OptimizeError.noImages(backend: "r2", prefix: "p/", names: [], matches: [], assetIDs: [10, 20])
        .description
        == "No active JPEG or PNG assets on backend r2 under \"p/\" with asset ID 10 or 20.")
    #expect(
      OptimizeError.noImages(backend: "r2", prefix: "", names: [], formats: [.png]).description
        == "No active PNG assets on backend r2.")
  }

  @Test("A seed names one sample; a different seed names another; nil takes everything")
  func sampling() throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    for index in 0..<40 { try catalog.add("p/\(index).jpg") }
    let selection = try catalog.select()
    let first = selection.sample(8, seed: 7).map(\.key)
    #expect(first.count == 8 && Set(first).count == 8)
    #expect(selection.sample(8, seed: 7).map(\.key) == first)
    #expect(selection.sample(8, seed: 8).map(\.key) != first)
    #expect(Set(selection.sample(nil, seed: 7).map(\.key)).count == 40)
    #expect(selection.sample(400, seed: 7).count == 40)
  }

  @Test("Each outcome is counted, skips count as saving nothing, and no row or object changes")
  func outcomes() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    func add(
      _ key: String, _ data: Data, contentType: String? = "image/jpeg",
      metadata: [String: String] = [:], headers: [String: String] = [:]
    ) throws {
      try catalog.add(key, data: data)
      bucket.put(
        key, data, contentType: contentType, metadata: metadata, headers: headers)
    }
    try add("smaller/full.jpg", Self.big, contentType: "image/jpeg; charset=binary",
      metadata: ["sha256": "x", "source-sha256": "y", "orig-filename": "a.jpg"])
    try add("small/full.jpg", Self.small)
    try add("served-as/full.jpg", Self.jpeg(seed: 4, quality: 1.0), contentType: "image/png")
    let png = try CompressionFixtures.png(
      CompressionFixtures.photo(width: 900, height: 600, seed: 5))
    try add("png-bytes/full.jpg", png)
    try add("untyped/full.jpg", Self.jpeg(seed: 6, quality: 1.0), contentType: nil)
    // Another row already holds the copy's hash, as an original's.
    try add("taken/full.jpg", Self.otherBig)
    // Archived, so only their hashes count.
    try catalog.add(
      "holder.png", mime: "image/png", state: "archived", sourceSHA256: Hashing.sha256(of: Self.copy(of: Self.otherBig).data))
    // ...and as its own.
    let third = Self.jpeg(seed: 7, quality: 1.0)
    try add("taken-too/full.jpg", third)
    try catalog.add(
      "holder-too.png", sha: Hashing.sha256(of: Self.copy(of: third).data), mime: "image/png",
      state: "archived")
    try add("disposition/sq.jpg", Self.jpeg(seed: 8, quality: 1.0),
      headers: ["Content-Disposition": "inline"])
    try add("foreign-meta/sq.jpg", Self.jpeg(seed: 9, quality: 1.0), metadata: ["camera": "z"])
    try catalog.add("gzip/sq.jpg", bytes: 500)
    bucket.fail(
      "gzip/sq.jpg",
      ObjectReadError.lengthMismatch(
        key: "gzip/sq.jpg", expected: 40, received: 500, contentEncoding: "gzip"))
    try catalog.add("changed/sq.jpg", bytes: 700)
    bucket.put("changed/sq.jpg", Self.big)
    try catalog.add("gone/sq.jpg", bytes: 900)
    try catalog.add("broken/sq.jpg", bytes: 1100)
    bucket.fail("broken/sq.jpg", S3UploaderError.http(statusCode: 500, body: "secret body"))
    try catalog.add("short/sq.jpg", bytes: 1300)
    bucket.fail(
      "short/sq.jpg",
      ObjectReadError.lengthMismatch(
        key: "short/sq.jpg", expected: 9, received: 3, contentEncoding: nil))

    let rowsBefore = try catalog.assetRows()
    let result = try await catalog.run(bucket, sample: nil)
    let report = result.report
    #expect(try catalog.assetRows() == rowsBefore)

    let measured = try catalog.measured(result.runID)
    #expect(
      measured.mapValues(\.outcome) == [
        "smaller/full.jpg": .smaller, "small/full.jpg": .notSmaller,
        "served-as/full.jpg": .formatWouldChange, "png-bytes/full.jpg": .formatWouldChange,
        "untyped/full.jpg": .formatWouldChange, "taken/full.jpg": .duplicateHash,
        "taken-too/full.jpg": .duplicateHash, "disposition/sq.jpg": .unsupportedHeaders,
        "foreign-meta/sq.jpg": .unsupportedHeaders, "gzip/sq.jpg": .unsupportedHeaders,
        "changed/sq.jpg": .hashMismatch, "gone/sq.jpg": .notFound, "broken/sq.jpg": .readFailed,
        "short/sq.jpg": .readFailed,
      ])
    #expect(measured["disposition/sq.jpg"]?.detail == "Content-Disposition")
    #expect(measured["foreign-meta/sq.jpg"]?.detail == "x-amz-meta-camera")
    #expect(measured["gzip/sq.jpg"]?.detail == "Content-Encoding: gzip")
    #expect(measured["broken/sq.jpg"]?.detail == "HTTP 500")
    #expect(report.count(.notSmaller) == 1)
    #expect(report.count(.formatWouldChange) == 3)
    #expect(report.count(.duplicateHash) == 2)
    #expect(report.count(.unsupportedHeaders) == 3)
    #expect(report.count(.hashMismatch) == 1)
    #expect(report.count(.notFound) == 1 && report.count(.readFailed) == 2)

    let smaller = try #require(measured["smaller/full.jpg"])
    let expected = Self.copy(of: Self.big)
    #expect(smaller.bytesBefore == Int64(Self.big.count))
    #expect(smaller.bytesAfter == Int64(expected.byteSize))
    #expect(smaller.widthBefore == 900 && smaller.heightAfter == 600)
    #expect(smaller.sha256After == Hashing.sha256(of: expected.data))
    // A copy that saves too little keeps its size; the original stays.
    let small = try #require(measured["small/full.jpg"])
    #expect(small.bytesAfter != nil)
    #expect(small.sha256After == nil)

    // The three reads that failed are in neither total.
    let rows = try catalog.select().images
    let unread: Set = ["gone/sq.jpg", "broken/sq.jpg", "short/sq.jpg"]
    let before = rows.filter { !unread.contains($0.key) }.reduce(Int64(0)) { $0 + $1.byteSize }
    #expect(report.sampled == 14 && report.savings.measured == 11)
    #expect(report.savings.bytesBefore == before)
    #expect(report.savings.bytesAfter == before - Int64(Self.big.count - expected.byteSize))
    #expect(report.format(.jpeg).selection.images == 14 && report.format(.png).sampled == 0)

    #expect(report.byName.map(\.name).sorted() == ["full.jpg", "sq.jpg"])
    let full = try #require(report.byName.first { $0.name == "full.jpg" })
    #expect(full.selection.images == 7 && full.sampled == 7 && full.savings.measured == 7)
    #expect(
      full.savings.bytesBefore - full.savings.bytesAfter
        == Int64(Self.big.count - expected.byteSize))
    let square = try #require(report.byName.first { $0.name == "sq.jpg" })
    #expect(square.sampled == 7 && square.savings.measured == 4)
    #expect(square.savings.savedRatio == 0)
    #expect(report.byName.first?.name == "full.jpg")
  }

  @Test("A PNG is measured as a PNG; one a palette can't hold is left as too many colors")
  func pngOutcomes() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    let screenshot = try CompressionFixtures.png(
      CompressionFixtures.appScreenshot(width: 1440, height: 900))
    let photo = try CompressionFixtures.png(
      CompressionFixtures.photo(width: 800, height: 600, noise: 10))
    for (key, data, mime) in [
      ("shot.png", screenshot, "image/png"), ("photo.png", photo, "image/png"),
      ("a.jpg", Self.big, "image/jpeg"),
    ] {
      try catalog.add(key, data: data, mime: mime)
      bucket.put(key, data, contentType: mime)
    }
    try catalog.add("anim.gif", bytes: 70, mime: "image/gif")

    let result = try await catalog.run(
      bucket, options: CompressionOptions(encoders: .builtIn), sample: nil)
    let report = result.report
    let measured = try catalog.measured(result.runID)
    #expect(measured["shot.png"]?.outcome == .smaller)
    #expect(measured["photo.png"]?.outcome == .tooManyColors)
    #expect(measured["a.jpg"]?.outcome == .smaller)
    let shot = try #require(measured["shot.png"])
    #expect(try #require(shot.bytesAfter) < Int64(screenshot.count))
    #expect(shot.widthAfter == 1440 && shot.heightAfter == 900)

    let png = report.format(.png)
    #expect(png.selection == OptimizeTotals(images: 2, bytes: Int64(screenshot.count + photo.count)))
    #expect(png.sampled == 2 && png.savings.measured == 2)
    #expect(png.count(.smaller) == 1 && png.count(.tooManyColors) == 1)
    #expect(report.format(.jpeg).count(.smaller) == 1)
    #expect(report.count(.tooManyColors) == 1)
    #expect(OptimizeOutcome.skipReasons.contains(.tooManyColors))
    #expect(report.notIncluded == ["gif": OptimizeTotals(images: 1, bytes: 70)])
    #expect(report.estimatedBytesAfter == report.savings.bytesAfter)

    // The stored summary carries the new fields and reads back the same.
    let record = try #require(try RunLog.run(result.runID, in: catalog.database))
    let summaryJSON = try #require(record.summary)
    #expect(summaryJSON.contains("\"too_many_colors\":1"))
    #expect(summaryJSON.contains("\"not_included\""))
    let summary = try JSONDecoder().decode(RewriteRunSummary.self, from: Data(summaryJSON.utf8))
    #expect(summary.optimize == report)

    let jpegOnly = try await catalog.run(bucket, formats: [.jpeg], sample: nil).report
    #expect(jpegOnly.selection.images == 1 && jpegOnly.params.formats == [.jpeg])
    #expect(jpegOnly.png.images == 2 && jpegOnly.notIncluded["png"]?.images == 2)
  }

  @Test("A report stored before formats were split reads as JPEG alone")
  func oldReportDecodes() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    try catalog.add("a.jpg", data: Self.big)
    bucket.put("a.jpg", Self.big)
    try catalog.add("b.png", bytes: 9, mime: "image/png")
    let report = try await catalog.run(bucket, formats: [.jpeg], sample: nil).report
    var object = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
    #expect(object.removeValue(forKey: "formats") != nil)
    #expect(object.removeValue(forKey: "not_included") != nil)
    let old = try JSONDecoder().decode(
      OptimizeReport.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.format(.jpeg).selection == report.selection)
    #expect(old.format(.jpeg).savings == report.savings)
    #expect(old.format(.png) == OptimizeFormatReport())
    #expect(old.notIncluded == ["png": OptimizeTotals(images: 1, bytes: 9)])
    #expect(old.estimatedBytesAfter == report.estimatedBytesAfter)
  }

  @Test("The estimate scales the sample's ratio to the whole selection")
  func estimate() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    try catalog.add("a.jpg", data: Self.big)
    try catalog.add("b.jpg", data: Self.otherBig)
    try catalog.add("c.jpg", data: Self.small)
    for (key, data) in [("a.jpg", Self.big), ("b.jpg", Self.otherBig), ("c.jpg", Self.small)] {
      bucket.put(key, data)
    }
    let report = try await catalog.run(bucket, sample: 2, seed: 3).report
    #expect(report.sampled == 2 && bucket.reads.count == 2)
    #expect(report.selection.images == 3)
    let total = Int64(Self.big.count + Self.otherBig.count + Self.small.count)
    let after = Int64(
      (Double(total) * Double(report.savings.bytesAfter) / Double(report.savings.bytesBefore))
        .rounded())
    #expect(report.estimatedBytesAfter == after)
    #expect(report.estimatedSavedBytes == total - after)
  }

  @Test("The run records its parameters, the whole selection, each sample and the report")
  func runLog() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    for index in 0..<6 {
      try catalog.add("p/\(index)/full.jpg", data: Self.small + Data([UInt8(index)]))
      bucket.put("p/\(index)/full.jpg", Self.small + Data([UInt8(index)]))
    }
    let options = CompressionOptions(longestEdge: nil, quality: 60, removesMetadata: false)
    let result = try await catalog.run(
      bucket, prefix: "p/", names: ["full.jpg"], options: options, sample: 3)

    let record = try #require(try RunLog.run(result.runID, in: catalog.database))
    #expect(record.kind == .optimize && record.dryRun && record.state == .finished)
    #expect(record.backendID == 1 && record.fromRunID == nil)
    let params = try JSONDecoder().decode(OptimizeRunParams.self, from: Data(record.params.utf8))
    #expect(params.backend == "r2" && params.prefix == "p/" && params.names == ["full.jpg"])
    #expect(params.fingerprint == "v2-enone-s60-m0" && params.keepMetadata)
    #expect(params.sample == 3 && params.seed == nil)
    // With no seed given, the run's number is the seed.
    #expect(result.report.seed == UInt64(result.runID))

    let events = try RunLog.events(of: result.runID, in: catalog.database).map(\.event)
    #expect(
      events.map(\.type)
        == ["optimize_selected"] + Array(repeating: "object_measured", count: 3)
        + ["run_finished"])
    guard case let .optimizeSelected(selected) = events.first else {
      Issue.record("no selection")
      return
    }
    #expect(selected.images.count == 6 && selected.sample == 3)
    #expect(events.first?.summaryParts.detail == "6 images, measuring 3")
    let first = try #require(try catalog.select().images.first)
    #expect(
      selected.images.first
        == OptimizeSelectedImage(
          assetID: first.id!, key: first.key, sha256: first.sha256, bytes: first.byteSize))
    #expect(Set(try catalog.measured(result.runID).keys) == Set(bucket.reads))
    let summary = try JSONDecoder().decode(
      RewriteRunSummary.self, from: Data(try #require(record.summary).utf8))
    #expect(summary.optimize == result.report)
    #expect(
      try await OptimizeRecovery.resumePending(
        in: catalog.database,
        headClient: { _ in fatalError("dry run has nothing to recover") }
      ).resolvedCount == 0)
  }

  @Test("At most four objects are read at a time")
  func concurrency() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    bucket.delay = .milliseconds(20)
    for index in 0..<12 {
      try catalog.add("\(index).jpg", data: Data("not an image \(index)".utf8))
      bucket.put("\(index).jpg", Data("not an image \(index)".utf8))
    }
    let report = try await catalog.run(bucket, sample: nil).report
    #expect(report.count(.unreadable) == 12)
    #expect(bucket.mostInFlight == 4)
  }

  @Test("A run that can read nothing fails; an empty selection records no run")
  func nothing() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    try catalog.add("a.jpg", bytes: 5)
    try catalog.add("b.gif", bytes: 5, mime: "image/gif")
    await #expect(throws: OptimizeError.self) {
      _ = try await catalog.run(FakeBucket(), sample: nil)
    }
    let runs = try RunLog.runs(in: catalog.database)
    #expect(runs.map(\.state) == [.failed])
    #expect(runs.first?.summary != nil)

    await #expect(
      throws: OptimizeError.noImages(backend: "r2", prefix: "x/", names: [])
    ) {
      _ = try await catalog.run(FakeBucket(), prefix: "x/", sample: nil)
    }
    #expect(try RunLog.runs(in: catalog.database).count == 1)
  }

  @Test("A tenth of the sample mismatching is tolerated; more is flagged")
  func manyMismatches() async throws {
    for (mismatches, flagged) in [(1, false), (2, true)] {
      let catalog = try Catalog()
      defer { catalog.remove() }
      let bucket = FakeBucket()
      for index in 0..<10 {
        let data = Data("object \(index)".utf8)
        try catalog.add("\(index).jpg", data: data)
        bucket.put("\(index).jpg", index < mismatches ? Data("changed \(index)".utf8) : data)
      }
      let report = try await catalog.run(bucket, sample: nil).report
      #expect(report.count(.hashMismatch) == mismatches)
      #expect(report.hasManyHashMismatches == flagged)
    }
  }

  @Test("Past twenty names, the smallest are merged into one row")
  func mergedNames() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    for index in 0..<23 {
      let data = Data(repeating: UInt8(index), count: 100 + index)
      try catalog.add("p/n\(index).jpg", data: data)
      bucket.put("p/n\(index).jpg", data)
    }
    let rows = try await catalog.run(bucket, sample: nil).report.byName
    #expect(rows.count == 21)
    #expect(rows.first?.name == "n22.jpg" && rows.first?.mergedNames == nil)
    #expect(rows.map(\.selection.bytes).dropLast() == (103...122).reversed().map(Int64.init)[...])
    let merged = try #require(rows.last)
    #expect(merged.name == "other" && merged.mergedNames == 3)
    #expect(merged.selection == OptimizeTotals(images: 3, bytes: 303))
    #expect(merged.sampled == 3 && merged.savings.bytesBefore == 303)
  }

  @Test("The reader's session keeps no cache on disk")
  func uncachedSession() {
    #expect(OptimizeDryRun.uncachedSession().configuration.urlCache == nil)
  }

  @Test("Prefix completions list next-level folders counting active JPEG and PNG together")
  func prefixCompletions() throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    try catalog.add("media/2026/03/a.jpg", mime: "image/jpeg")
    try catalog.add("media/2026/03/b.png", mime: "image/png")
    try catalog.add("media/2026/02/c.jpg", mime: "image/jpeg")
    try catalog.add("media/2026/02/d.webp", mime: "image/webp")
    try catalog.add("media/2026/02/archived.jpg", mime: "image/jpeg", state: "archived")
    try catalog.add("status/originals/e.jpg", mime: "image/jpeg")
    try catalog.add("root.jpg", mime: "image/jpeg")

    let top = try OptimizeSelection.prefixCompletions(backendID: 1, prefix: "", in: catalog.database)
    #expect(top == [
      OptimizePrefixCompletion(prefix: "media/", count: 3),
      OptimizePrefixCompletion(prefix: "status/", count: 1),
    ])

    let underMedia = try OptimizeSelection.prefixCompletions(
      backendID: 1, prefix: "media/", in: catalog.database)
    #expect(underMedia == [OptimizePrefixCompletion(prefix: "media/2026/", count: 3)])

    let underYear = try OptimizeSelection.prefixCompletions(
      backendID: 1, prefix: "media/2026/", in: catalog.database)
    #expect(underYear == [
      OptimizePrefixCompletion(prefix: "media/2026/03/", count: 2),
      OptimizePrefixCompletion(prefix: "media/2026/02/", count: 1),
    ])
  }

  @Test("byFolder groups by first two directory levels and caps at 20 plus Other")
  func byFolderGrouping() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    for index in 0..<22 {
      let key = "top/f\(String(format: "%02d", index))/deep/img.jpg"
      let data = Data(repeating: UInt8(index), count: 200 + index)
      try catalog.add(key, data: data)
      bucket.put(key, data)
    }
    let report = try await catalog.run(bucket, sample: nil).report
    #expect(report.byFolder.count == 21)
    #expect(report.byFolder.first?.name == "top/f21/")
    let merged = try #require(report.byFolder.last)
    #expect(merged.name == "other" && merged.mergedNames == 2)
  }

  @Test("Dry run reports progress and supports cooperative cancellation")
  func progressAndCancellation() async throws {
    let catalog = try Catalog()
    defer { catalog.remove() }
    let bucket = FakeBucket()
    for index in 0..<6 {
      let data = Data(repeating: UInt8(index), count: 200)
      try catalog.add("p/\(index).jpg", data: data)
      bucket.put("p/\(index).jpg", data)
    }

    final class Box: @unchecked Sendable {
      let lock = NSLock()
      var steps: [(Int, Int)] = []
      func append(_ pair: (Int, Int)) { lock.withLock { steps.append(pair) } }
    }
    let box = Box()
    let backend = try CatalogConfiguration.backend(slug: "r2", in: catalog.database)
    _ = try await OptimizeDryRun.run(
      backend: backend, sample: 4, seed: 1, reader: bucket, database: catalog.database,
      progress: { completed, total in
        box.append((completed, total))
      })
    #expect(box.steps.first?.0 == 0 && box.steps.first?.1 == 4)
    #expect(box.steps.last?.0 == 4 && box.steps.last?.1 == 4)

    await #expect(throws: CancellationError.self) {
      _ = try await OptimizeDryRun.run(
        backend: backend, sample: 4, seed: 1, reader: bucket, database: catalog.database,
        isCancelled: { true })
    }
    let runs = try RunLog.runs(in: catalog.database)
    #expect(runs.first?.state == .cancelled)
  }
}

/// A temporary catalog with backends `r2` (id 1) and `second` (id 2).
private struct Catalog {
  let directory: URL
  let database: DatabasePool

  init() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-optimize-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    database = try Database.open(at: directory.appendingPathComponent("catalog.sqlite"))
    try Database.migrate(database)
    for slug in ["r2", "second"] {
      _ = try CatalogConfiguration.addBackend(
        slug: slug, endpoint: "https://storage.pinax.invalid", bucket: "images", region: "auto",
        urlPrefix: "https://\(slug).pinax.invalid", keychainReference: "backend.\(slug)",
        to: database)
    }
  }

  func remove() { try? FileManager.default.removeItem(at: directory) }

  /// With `data`, the row describes those bytes.
  @discardableResult
  func add(
    _ key: String, data: Data? = nil, sha: String? = nil, bytes: Int64 = 1,
    mime: String = "image/jpeg", state: String = "active", backendID: Int64 = 1,
    sourceSHA256: String? = nil
  ) throws -> Int64 {
    let date = "2026-01-01T00:00:00Z"
    let asset = try database.write { db in
      try Asset(
        sha256: sha ?? Hashing.sha256(of: data ?? Data("row \(backendID) \(key)".utf8)),
        backendID: backendID, key: key, byteSize: data.map { Int64($0.count) } ?? bytes,
        mime: mime, state: state, uploadedAt: date, createdAt: date, updatedAt: date,
        sourceSHA256: sourceSHA256
      ).insertAndFetch(db)
    }
    return asset.id!
  }

  func select(
    prefix: String = "", names: [String] = [], matches: [String] = [], assetIDs: [Int64] = [],
    formats: Set<OptimizeFormat> = Set(OptimizeFormat.allCases)
  ) throws -> OptimizeSelection {
    try OptimizeSelection.read(
      backendID: 1, prefix: prefix, names: names, matches: matches, assetIDs: assetIDs,
      formats: formats, in: database)
  }

  func run(
    _ bucket: FakeBucket, prefix: String = "", names: [String] = [], matches: [String] = [],
    assetIDs: [Int64] = [], formats: Set<OptimizeFormat> = Set(OptimizeFormat.allCases),
    options: CompressionOptions = .default, sample: Int?, seed: UInt64? = nil
  ) async throws -> OptimizeDryRunResult {
    try await OptimizeDryRun.run(
      backend: try CatalogConfiguration.backend(slug: "r2", in: database), prefix: prefix,
      names: names, matches: matches, assetIDs: assetIDs, formats: formats, options: options,
      sample: sample,
      seed: seed, reader: bucket, database: database)
  }

  func assetRows() throws -> [String] {
    try database.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM asset ORDER BY id").map(\.description)
    }
  }

  func measured(_ runID: Int64) throws -> [String: ObjectMeasuredEvent] {
    var byKey: [String: ObjectMeasuredEvent] = [:]
    for record in try RunLog.events(of: runID, in: database) {
      if case let .objectMeasured(event) = record.event { byKey[event.key] = event }
    }
    return byKey
  }
}

/// A bucket in memory. It is also an uploader that stops the process, so
/// anything that tried to write through it would be caught. A key it does not
/// hold is not found.
private final class FakeBucket: ObjectReading, Uploader, @unchecked Sendable {
  private let lock = NSLock()
  private var objects: [String: Result<S3StoredObject, Error>] = [:]
  private var read: [String] = []
  private var inFlight = 0
  private var most = 0
  var delay: Duration?

  var reads: [String] { lock.withLock { read } }
  var mostInFlight: Int { lock.withLock { most } }

  func put(
    _ key: String, _ data: Data, contentType: String? = "image/jpeg",
    metadata: [String: String] = [:], headers: [String: String] = [:]
  ) {
    let object = S3StoredObject(
      key: key, data: data, etag: "\"e\"", contentType: contentType, cacheControl: nil,
      contentLength: Int64(data.count), lastModified: nil, metadata: metadata,
      otherHeaders: headers)
    lock.withLock { objects[key] = .success(object) }
  }

  func fail(_ key: String, _ error: Error) {
    lock.withLock { objects[key] = .failure(error) }
  }

  func getObject(key: String) async throws -> S3StoredObject {
    lock.withLock {
      read.append(key)
      inFlight += 1
      most = max(most, inFlight)
    }
    defer { lock.withLock { inFlight -= 1 } }
    if let delay { try await Task.sleep(for: delay) }
    guard let result = lock.withLock({ objects[key] }) else {
      throw ObjectReadError.notFound(key)
    }
    return try result.get()
  }

  func upload(_ request: UploadRequest) async throws -> UploadResult {
    fatalError("A dry run uploaded \(request.key)")
  }

  func exists(key: String) async throws -> Bool {
    fatalError("A dry run asked an uploader about \(key)")
  }
}

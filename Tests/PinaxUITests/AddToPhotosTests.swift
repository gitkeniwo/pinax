import CatalogCore
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import PinaxUI
@testable import pinax

/// Compressed copies of photos from Photos, added there as new photos. A fake
/// library, temporary folders and private defaults only.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct AddToPhotosTests {
  // MARK: The setting

  @Test("The received folder by default; Photos library asks, is kept, and goes back when refused")
  func setting() async throws {
    let box = try PhotosBox(adds: false)
    defer { box.remove() }
    #expect(box.preferences.photos == .sameFolder)
    let folder = URL(fileURLWithPath: "/tmp/Downloads", isDirectory: true)
    #expect(
      CompressPhotosChoice.allCases.map { $0.label(folder: folder) } == ["Downloads", "Photos library"])
    #expect(await box.preferences.choosePhotos(.addToPhotos, library: box.library))
    #expect(box.library.requests == 1)
    #expect(LocalCompressPreferences(defaults: box.defaults).photos == .addToPhotos)

    box.library.allowed = false
    #expect(await !box.preferences.choosePhotos(.addToPhotos, library: box.library))
    #expect(LocalCompressPreferences(defaults: box.defaults).photos == .sameFolder)
    #expect(await box.preferences.choosePhotos(.sameFolder, library: box.library))
    #expect(box.library.requests == 2)
  }

  @Test("With the received folder a photo is saved as before and the library is left alone")
  func sameFolder() async throws {
    let box = try PhotosBox(adds: false)
    defer { box.remove() }
    let model = box.zone()
    model.drop(images: [try box.photo("IMG.jpg")])
    await waitUntil { !model.isProcessing }
    #expect(model.cards[0].isCompressed && model.cards[0].backup != nil)
    #expect(box.saved == ["IMG.jpg"] && box.library.added.isEmpty)
  }

  @Test("The drag-over text says where photos go")
  func dragText() async throws {
    let box = try PhotosBox()
    defer { box.remove() }
    let model = box.zone()
    let photos = DraggedImages(promisedImages: 2, isFromPhotos: true)
    model.dragDidChange(photos, modifiers: [])
    #expect(model.dragDestinationSummary == "To Photos library · originals not changed")
    model.dragDidChange(DraggedImages(promisedImages: 2), modifiers: [])
    #expect(model.dragDestinationSummary.hasPrefix("To Received"))
    box.library.allowed = false
    model.dragDidChange(photos, modifiers: [])
    #expect(model.dragDestinationSummary.hasPrefix("To Received"))
  }

  // MARK: The zone

  @Test("A copy is added once with the date taken, metadata kept or not", arguments: [true, false])
  func added(keepsMetadata: Bool) async throws {
    let box = try PhotosBox()
    defer { box.remove() }
    box.preferences.keepsMetadata = keepsMetadata
    let model = box.zone()
    let image = try box.photo("IMG.jpg")
    let file = try await image.file()
    model.drop(images: [image])
    await waitUntil { !model.cards.isEmpty && !model.isProcessing }

    let copy = try #require(box.library.added.first)
    #expect(box.library.added.count == 1)
    #expect(copy.name == "IMG.jpg")
    // The date comes from the file or from the request, never from neither.
    #expect(copy.creationDate == (keepsMetadata ? nil : PhotosBox.taken))
    #expect((copy.creationDate ?? ImageCaptureDate.read(copy.data)) == PhotosBox.taken)
    #expect(try ImageLocation.hasLocation(copy.data) == keepsMetadata)

    let card = try #require(model.cards.first)
    let status = CompressCardStatus(card, retentionDays: 7, convertsToJPEG: [])
    #expect(status.kind == .compressed && status.meta.hasSuffix("Added to Photos"))
    #expect(CompressCardActions.specs(for: status).map(\.id) == ["openPhotos"])
    #expect(CompressCardActions.canRemove(status))
    #expect(CompressFormatChoice(card) == nil && card.backup == nil)
    #expect(card.thumbnail != nil)
    var revealed: [URL] = []
    model.fileRevealer = { revealed = $0 }
    model.reveal(card.id)
    model.restore(card.id)
    model.compressAgain(card.id)
    model.setOutput(card.id, .png)
    #expect(revealed.isEmpty && model.cards == [card])
    #expect(model.totals.compressed == 1 && model.totals.bytesAfter == Int64(copy.data.count))
    #expect(box.saved.isEmpty)
    #expect(!box.exists(file.deletingLastPathComponent()))
  }

  @Test("A photo that gets no smaller adds nothing, and its temporary file goes")
  func skipped() async throws {
    let box = try PhotosBox()
    defer { box.remove() }
    let model = box.zone()
    let image = try box.photo("small.jpg", quality: 0.1, unshrinkable: true)
    let file = try await image.file()
    model.drop(images: [image])
    await waitUntil { !model.cards.isEmpty && !model.isProcessing }
    let status = CompressCardStatus(model.cards[0], retentionDays: 7, convertsToJPEG: [])
    #expect(status.kind == .skipped && status.line == "Not smaller · left as it is")
    #expect(CompressCardActions.specs(for: status).map(\.id) == ["openPhotos"])
    #expect(box.library.added.isEmpty && box.saved.isEmpty)
    #expect(!box.exists(file))
  }

  @Test("Without permission, or when adding fails, it is saved to the folder", arguments: [true, false])
  func fallback(allowed: Bool) async throws {
    let box = try PhotosBox()
    defer { box.remove() }
    box.library.allowed = allowed
    box.library.fails = true
    let model = box.zone()
    let image = try box.photo("IMG.jpg")
    let original = try Data(contentsOf: await image.file())
    model.drop(images: [image])
    await waitUntil { !model.cards.isEmpty && !model.isProcessing }
    let card = try #require(model.cards.first)
    let status = CompressCardStatus(card, retentionDays: 7, convertsToJPEG: [])
    #expect(status.kind == .compressed)
    #expect(status.meta == "Not added to Photos · saved to Received")
    #expect(
      CompressCardActions.specs(for: status).map(\.id)
        == ["restore", "compression", "reveal", "copy", "open"])
    #expect(box.saved == ["IMG.jpg"] && box.library.added.isEmpty)
    model.restore(card.id)
    await waitUntil { model.cards[0].phase == .restored }
    #expect(try Data(contentsOf: box.received.appendingPathComponent("IMG.jpg")) == original)
  }

  @Test("Photos and other images in one drop each go their own way; other apps' never to Photos")
  func mixedOrigins() async throws {
    let box = try PhotosBox()
    defer { box.remove() }
    let model = box.zone()
    model.drop(images: [try box.photo("IMG.jpg"), try box.photo("web.jpg", origin: .otherApp)])
    await waitUntil { !model.cards.isEmpty && !model.isProcessing }
    #expect(box.library.added.map(\.name) == ["IMG.jpg"])
    #expect(box.saved == ["web.jpg"])
    #expect(model.cards.map { $0.backup == nil } == [true, false])
  }

  @Test("Stop All while a photo is being added finishes that one and drops the rest")
  func stopAll() async throws {
    let box = try PhotosBox()
    defer { box.remove() }
    box.library.isHeld = true
    let model = box.zone()
    let images = try (0..<4).map { try box.photo("\($0).jpg") }
    var files: [URL] = []
    for image in images { files.append(try await image.file()) }
    model.drop(images: images)
    await waitUntil { box.library.waiting > 0 }
    model.stopAll()
    box.library.isHeld = false
    await waitUntil { !model.isProcessing }
    let names = box.library.added.map(\.name)
    #expect(!names.isEmpty && names.count < 4 && Set(names).count == names.count)
    #expect(Set(model.cards.filter(\.isCompressed).map(\.filename)) == Set(names))
    await waitUntil { files.allSatisfy { !box.exists($0) } }
    #expect(box.saved.isEmpty)
  }

  // MARK: The batch window

  @Test("Batch rows are added, skipped or saved instead, and Restore and Apply leave the first two alone")
  func batch() async throws {
    let box = try PhotosBox()
    defer { box.remove() }
    box.library.failsFor = ["b.jpg"]
    let batch = box.batch()
    await batch.add(receiving: [
      try box.photo("a.jpg"), try box.photo("b.jpg"),
      try box.photo("c.jpg", quality: 0.1, unshrinkable: true),
      try box.photo("d.jpg", origin: .otherApp),
    ])
    #expect(batch.rows.map(\.addsToPhotos) == [true, true, true, false])
    #expect(box.saved == ["d.jpg"])
    batch.start()
    await waitUntil { batch.phase == .finished }
    #expect(box.library.added.map(\.name) == ["a.jpg"])
    #expect(box.saved == ["b.jpg", "d.jpg"])
    #expect(batch.rows.map(\.isInPhotos) == [true, false, false, false])
    #expect(batch.rows[1].isSavedInstead && batch.rows[2].isSkipped)
    let totals = batch.totals
    #expect(totals.compressed == 3 && totals.skipped == 1)
    #expect(totals.addedToPhotos == 1 && totals.savedInstead == 1)
    #expect(batch.restorableRows.map(\.name) == ["b.jpg", "d.jpg"])
    #expect(!batch.hasBesideRows && !batch.hasFiles([batch.rows[0].id, batch.rows[2].id]))
    #expect(await batch.thumbnails.load(batch.rows[0].source) != nil)

    batch.parameters.quality = CompressionQuality(40)
    batch.select(batch.rows[0].id)
    #expect(!batch.canApplyToSelection)
    batch.apply(toSelection: false)
    await waitUntil { !batch.isRedoing }
    #expect(box.library.added.count == 1)
    #expect(batch.rows[0].isInPhotos && batch.rows[2].isSkipped)
    await batch.restoreOriginals()
    #expect(batch.rows[0].isInPhotos && batch.totals.restored == 2 && batch.restoreReport == nil)
  }

  @Test("A large drop is handed to the batch window unsaved; what it never ran is deleted with it")
  func handOff() async throws {
    let box = try PhotosBox()
    defer { box.remove() }
    box.preferences.batchThreshold = 2
    let model = box.zone()
    var handed: [DroppedImage] = []
    model.openBatchWindow = { handed = $0 }
    model.drop(images: try (0..<3).map { try box.photo("\($0).jpg") })
    await waitUntil { !handed.isEmpty }
    #expect(handed.allSatisfy(\.addsToPhotos) && box.saved.isEmpty)
    let card = try #require(model.batch)
    #expect(card.folder == nil && !card.canRestore)
    var finished = card
    finished.state = .finished(LocalCompressTotals())
    #expect(
      CompressBatchCardView.specs.filter { CompressBatchCardView.isEnabled($0, batch: finished) }
        .map(\.id) == ["window"])

    var batch: BatchCompressModel? = box.batch()
    await batch?.add(handed)
    #expect(batch?.rows.count == 3)
    #expect(handed.allSatisfy { box.exists($0.url) })
    batch = nil
    #expect(handed.allSatisfy { !box.exists($0.url) })
  }

  // MARK: History

  @Test("The run is recorded with its sizes, as added to Photos and with nothing to restore")
  func history() async throws {
    let box = try PhotosBox()
    defer { box.remove() }
    let model = box.zone()
    model.drop(images: [try box.photo("IMG.jpg")])
    await waitUntil { !model.cards.isEmpty && !model.isProcessing }
    let store = box.compressor.store
    let run = try #require(LocalCompressHistory.load(store: store).first)
    let image = try #require(run.images.first)
    #expect(run.images.count == 1 && run.isPhotosOnly && !run.isBesideOnly)
    #expect(image.name == "IMG.jpg" && image.status == .compressed && image.isInPhotos)
    #expect(image.bytesAfter == box.library.added[0].data.count)
    #expect((image.percent ?? 0) < 0)
    #expect(!image.canRestore && !image.canDeleteBackup && run.restorable.isEmpty)
    let history = CompressHistoryModel(compressor: box.compressor, retentionDays: { 7 })
    #expect(history.originalsTitle(run) == "Added to Photos")
    #expect(history.runLine(run) == "Copies added to Photos")

    let summary = try #require(store.runs().first)
    #expect(summary.files == 1 && summary.restorable == 0 && summary.backups == 0)
    let manifest = try store.manifest(of: summary.runID)
    #expect(manifest.entries[0].outputPath == nil && manifest.entries[0].originalPath == "IMG.jpg")
    let listed = CompressHistoryRunSummary(run: summary, manifest: manifest, guessedSource: nil)
    #expect(listed.status == "added_to_photos" && listed.restorable == 0 && listed.files == 1)
    let detail = CompressHistoryShowDetail(store: store, manifest: manifest, source: nil)
    #expect(detail.images.map(\.status) == ["compressed"] && !detail.images[0].canRestore)
    #expect(CompressOutput.historyShowTable(detail).hasSuffix("added to Photos"))

    #expect(try box.compressor.restore(run: summary.runID).isEmpty)
    let ref = LocalBackupRef(runID: summary.runID, index: 0)
    #expect(box.compressor.restore(ref).outcome == .addedToPhotos)

    // Through a library backup onto another Mac, and deleted there.
    let other = LocalBackupStore(root: box.root.appendingPathComponent("Other", isDirectory: true))
    #expect(try other.importManifests(store.allManifests()) == 1)
    #expect(LocalCompressHistory.load(store: other).first?.isPhotosOnly == true)
    try other.deleteImageRecord(ref)
    #expect(other.runs().isEmpty)
  }

  @Test("A manifest from before still reads, its copies beside their originals as they were")
  func oldManifest() throws {
    let box = try PhotosBox()
    defer { box.remove() }
    let store = box.compressor.store
    let runID = "20261211-093828-a1b2"
    let folder = store.folder(of: runID)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let json = """
      {"version":1,"runID":"\(runID)","createdAt":1781000000,"entries":[{"index":0,
      "originalPath":"/tmp/a.png","originalSHA256":"00","originalSize":100,
      "outputPath":"/tmp/a.jpg","outputSHA256":"11","outputSize":40,"replacedOriginal":false}]}
      """
    try Data(json.utf8).write(to: folder.appendingPathComponent("manifest.json"))
    let run = try #require(LocalCompressHistory.load(store: store).first)
    #expect(run.isBesideOnly && !run.isPhotosOnly && run.photosCount == 0)
    #expect(run.images[0].canRestore && store.runs()[0].restorable == 1)
  }

  private func waitUntil(timeout: TimeInterval = 30, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    Issue.record("timed out")
  }
}

// MARK: - Doubles

private final class FakePhotoLibrary: PhotoAdding, @unchecked Sendable {
  struct Added {
    let name: String
    let data: Data
    let creationDate: Date?
  }

  private let lock = NSLock()
  private var state = (
    allowed: true, fails: false, failsFor: Set<String>(), held: false, waiting: 0, requests: 0,
    added: [Added]()
  )

  var allowed: Bool {
    get { lock.withLock { state.allowed } }
    set { lock.withLock { state.allowed = newValue } }
  }
  var fails: Bool {
    get { lock.withLock { state.fails } }
    set { lock.withLock { state.fails = newValue } }
  }
  var failsFor: Set<String> {
    get { lock.withLock { state.failsFor } }
    set { lock.withLock { state.failsFor = newValue } }
  }
  /// Adding waits while this is set.
  var isHeld: Bool {
    get { lock.withLock { state.held } }
    set { lock.withLock { state.held = newValue } }
  }
  var waiting: Int { lock.withLock { state.waiting } }
  var requests: Int { lock.withLock { state.requests } }
  var added: [Added] { lock.withLock { state.added } }

  var isAllowed: Bool { allowed }

  func requestAccess() async -> Bool {
    lock.withLock {
      state.requests += 1
      return state.allowed
    }
  }

  func add(_ file: URL, creationDate: Date?) async throws {
    lock.withLock { state.waiting += 1 }
    while isHeld { await Task.yield() }
    let name = file.lastPathComponent
    if fails || failsFor.contains(name) { throw CocoaError(.fileWriteUnknown) }
    let data = try Data(contentsOf: file)
    lock.withLock { state.added.append(Added(name: name, data: data, creationDate: creationDate)) }
  }
}

@MainActor
private final class PhotosBox {
  /// 2026-08-22 14:05:09.250 at +08:00.
  static let taken = Date(timeIntervalSince1970: 1_787_378_709.25)

  let root: URL
  let received: URL
  let defaults: UserDefaults
  let preferences: LocalCompressPreferences
  let library = FakePhotoLibrary()
  let compressor: LocalCompressor
  private let suite = "add-to-photos-\(UUID().uuidString)"
  private var folders: [URL] = []

  init(adds: Bool = true) throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-add-to-photos-\(UUID().uuidString)", isDirectory: true)
    received = root.appendingPathComponent("Received", isDirectory: true)
    defaults = UserDefaults(suiteName: suite)!
    if adds { defaults.set("addToPhotos", forKey: "pinax.compressZone.photos") }
    preferences = LocalCompressPreferences(defaults: defaults)
    preferences.receivedChosenFolder = received
    preferences.received = .folder
    compressor = LocalCompressor(
      store: LocalBackupStore(root: root.appendingPathComponent("Originals", isDirectory: true))
    ) { try FileManager.default.removeItem(at: $0) }
  }

  func remove() {
    defaults.removePersistentDomain(forName: suite)
    for folder in [root] + folders { try? FileManager.default.removeItem(at: folder) }
  }

  var saved: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: received.path)) ?? []).sorted()
  }

  func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  func zone() -> CompressZoneModel {
    let model = CompressZoneModel(preferences: preferences, compressor: compressor)
    model.photoLibrary = library
    return model
  }

  func batch() -> BatchCompressModel {
    let preferences = self.preferences
    let model = BatchCompressModel(compressor: compressor, defaults: { preferences.settings })
    model.receivedFolder = { preferences.receivedFolder }
    model.addsToPhotos = { preferences.photos == .addToPhotos }
    model.photoLibrary = library
    return model
  }

  /// A noisy JPEG with a date taken, its fraction and offset, and a place, as
  /// Photos hands it over.
  func photo(
    _ name: String, quality: Double = 1, origin: ImageOrigin = .photos, unshrinkable: Bool = false
  ) throws
    -> PendingImage
  {
    let folder = try ImageIntakeFolder.make(in: FileManager.default.temporaryDirectory)
    folders.append(folder)
    let file = folder.appendingPathComponent(name)
    let (width, height) = unshrinkable ? (1200, 900) : (600, 450)
    var state = UInt64(folders.count) &* 6_364_136_223_846_793_005 &+ 1
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for index in 0..<width * height {
      for channel in 0..<3 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        pixels[index * 4 + channel] =
          UInt8((index % width * 200) / width + channel * 10) &+ UInt8(truncatingIfNeeded: state >> 60)
      }
    }
    let context = try #require(
      CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let destination = try #require(
      CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    var properties: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: unshrinkable ? 0.8 : quality,
    ]
    if !unshrinkable {
      properties[kCGImagePropertyExifDictionary] = [
        kCGImagePropertyExifDateTimeOriginal: "2026:08:22 14:05:09",
        kCGImagePropertyExifSubsecTimeOriginal: "250",
        kCGImagePropertyExifOffsetTimeOriginal: "+08:00",
      ] as [CFString: Any]
      properties[kCGImagePropertyGPSDictionary] = [
        kCGImagePropertyGPSLatitude: 52.0, kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 4.0, kCGImagePropertyGPSLongitudeRef: "E",
      ] as [CFString: Any]
    }
    CGImageDestinationAddImage(
      destination, try #require(context.makeImage()), properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    if unshrinkable {
      let raw = try Data(contentsOf: file)
      let result = ImageCompressor.compress(
        raw, options: CompressionOptions(longestEdge: nil, quality: 100, removesMetadata: true))
      let precompressed = try #require(result.compressedImage)
      try precompressed.data.write(to: file)
    }
    let image = PendingImage(name: name, origin: origin)
    image.settle(.success(file))
    return image
  }
}

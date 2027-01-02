import AppKit
import CatalogCore
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import PinaxUI

/// The compress drop zone: where the two zones sit, its settings, the one
/// drag monitor both share, what its cards say, and the model doing real
/// work on files in a temporary folder (backups too), never the person's
/// own folders.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct CompressZoneTests {
  // MARK: Placement

  /// 1512 × 982 with a 24 pt menu bar.
  private let screen = NSRect(x: 0, y: 0, width: 1512, height: 958)
  private let size = CGSize(width: 345, height: 480)

  @Test("With the compress zone off, the upload zone sits where it always did")
  func placementAlone() {
    for corner in DropZoneCorner.allCases {
      let frames = DropZoneStacking.frames(
        upload: corner, compress: nil, size: size, visibleFrame: screen)
      let origin = DropZonePlacement.origin(corner: corner, panelSize: size, visibleFrame: screen)
      #expect(frames.upload == NSRect(origin: origin, size: size))
      #expect(frames.compress == nil)
    }
  }

  @Test("Top right and bottom right on a 982 pt screen: each 345 × 461, 12 pt apart and from the edges")
  func placementSameSide() {
    let frames = DropZoneStacking.frames(
      upload: .topRight, compress: .bottomRight, size: size, visibleFrame: screen)
    let compress = try! #require(frames.compress)
    #expect(frames.upload.size == CGSize(width: 345, height: 461))
    #expect(compress.size == frames.upload.size)
    #expect(frames.upload.maxY == screen.maxY - 12)
    #expect(compress.minY == screen.minY + 12)
    #expect(frames.upload.minY - compress.maxY == 12)
    #expect(frames.upload.maxX == screen.maxX - DropZonePlacement.margin)
  }

  @Test("Two short zones on one side keep their size and corners; opposite sides never shrink")
  func placementFits() {
    let small = CGSize(width: 300, height: 320)
    let frames = DropZoneStacking.frames(
      upload: .topLeft, compress: .bottomLeft, size: small, visibleFrame: screen)
    #expect(frames.upload.size == small)
    #expect(frames.compress?.size == small)
    let apart = DropZoneStacking.frames(
      upload: .topRight, compress: .bottomLeft, size: size, visibleFrame: screen)
    #expect(apart.upload.size == size && apart.compress?.size == size)
  }

  @Test("In one corner the compress zone sits against the upload zone, 12 pt below at the top, above at the bottom")
  func placementSameCorner() throws {
    let small = CGSize(width: 300, height: 320)
    let top = DropZoneStacking.frames(
      upload: .topRight, compress: .topRight, size: small, visibleFrame: screen)
    let below = try #require(top.compress)
    #expect(top.upload.minY - below.maxY == 12)
    #expect(below.minX == top.upload.minX)
    let bottom = DropZoneStacking.frames(
      upload: .bottomRight, compress: .bottomRight, size: small, visibleFrame: screen)
    let above = try #require(bottom.compress)
    #expect(above.minY - bottom.upload.maxY == 12)
    // Too tall for both: half the height each, still apart.
    let tall = DropZoneStacking.frames(
      upload: .topLeft, compress: .topLeft, size: size, visibleFrame: screen)
    #expect(tall.upload.height == 461)
    #expect(!tall.upload.intersects(try #require(tall.compress)))
  }

  @Test("Each zone keeps its own size on a shared side")
  func placementOwnSizes() throws {
    let narrow = CGSize(width: 280, height: 320)
    let apart = DropZoneStacking.frames(
      upload: .topRight, compress: .bottomRight, uploadSize: size, compressSize: narrow,
      visibleFrame: screen)
    #expect(apart.upload.size == size)
    #expect(apart.compress?.size == narrow)
    #expect(apart.compress?.maxX == screen.maxX - DropZonePlacement.margin)
    let corner = DropZoneStacking.frames(
      upload: .bottomLeft, compress: .bottomLeft, uploadSize: narrow, compressSize: size,
      visibleFrame: screen)
    let above = try #require(corner.compress)
    #expect(above.size == size)
    #expect(above.minY - corner.upload.maxY == 12)
    // Too tall together: each at most half, never overlapping.
    let tall = CGSize(width: 400, height: 800)
    let shared = DropZoneStacking.frames(
      upload: .topLeft, compress: .bottomLeft, uploadSize: tall, compressSize: narrow,
      visibleFrame: screen)
    #expect(shared.upload.height == 461)
    #expect(shared.compress?.size == narrow)
    #expect(!shared.upload.intersects(try #require(shared.compress)))
  }

  // MARK: Settings

  @Test("Off and bottom right by default, 30 images, in place, beside when the format changes, 30%, metadata removed, kept 7 days")
  func preferenceDefaults() throws {
    let (preferences, defaults) = try makePreferences()
    #expect(!preferences.isEnabled)
    #expect(preferences.corner == .bottomRight)
    #expect(preferences.batchThreshold == 30)
    #expect(preferences.placement == .default)
    #expect(preferences.settings.options.quality == .default)
    #expect(preferences.settings.options.longestEdge == nil)
    #expect(!preferences.keepsMetadata)
    #expect(preferences.settings.options.removesMetadata)
    #expect(preferences.convertsToJPEG == ConvertibleFormat.defaults)
    #expect(preferences.retentionDays == 7)
    preferences.batchThreshold = 1000
    #expect(preferences.batchThreshold == 500)
    preferences.sameFormat = .beside
    preferences.retentionDays = 14
    preferences.isEnabled = true
    preferences.quality = 64
    preferences.convertTo = .webp
    #expect(defaults.integer(forKey: LocalCompressDefaults.Keys.compression) == 64)
    let reread = LocalCompressPreferences(defaults: defaults)
    #expect(reread.batchThreshold == 500 && reread.retentionDays == 14 && reread.isEnabled)
    #expect(reread.placement == .besideOriginals)
    #expect(reread.retention == 14 * 86_400)
    #expect(reread.quality == 64)
    #expect(reread.convertTo == .webp)
    #expect(reread.settings.output == .webp)

    // Legacy quality key migrates via CompressionQuality.fromLegacyQuality when compression key is absent.
    let (_, legacyDefaults) = try makePreferences()
    legacyDefaults.set(85, forKey: LocalCompressDefaults.Keys.quality)
    let migrated = LocalCompressPreferences(defaults: legacyDefaults)
    #expect(migrated.quality == 30)
  }

  @Test("A folder choice with no folder falls back; with one, both cases go there")
  func preferenceFolders() throws {
    let (preferences, _) = try makePreferences()
    preferences.sameFormat = .folder
    preferences.changedFormat = .folder
    #expect(preferences.placement == .default)
    let folder = URL(fileURLWithPath: "/tmp/Compressed", isDirectory: true)
    preferences.sameFormatFolder = folder
    preferences.changedFormatFolder = folder
    #expect(preferences.placement == .folder(folder))
  }

  @Test("The compress zone's look starts as the upload zone's, then stays its own")
  func lookOwnSettings() throws {
    let suite = "compress-zone-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    // The upload zone's look from before the compress zone existed.
    defaults.set("shelf", forKey: "pinax.dropZone.layout")
    defaults.set("dark", forKey: "pinax.dropZone.appearance")
    defaults.set(300.0, forKey: "pinax.dropZone.width")
    defaults.set(500.0, forKey: "pinax.dropZone.height")
    let store = PreferencesStore(defaults: defaults)
    let compress = store.localCompress
    #expect(compress.layout == .shelf)
    #expect(compress.appearance == .dark)
    #expect(compress.size == CGSize(width: 300, height: 500))
    store.dropZoneLayout = .list
    store.setDropZoneSize(CGSize(width: 400, height: 600))
    compress.setSize(CGSize(width: 10, height: 2000))
    let reopened = LocalCompressPreferences(defaults: defaults)
    #expect(reopened.layout == .shelf)
    #expect(reopened.size == CGSize(width: 280, height: 800))
    #expect(store.dropZoneSize == CGSize(width: 400, height: 600))
  }

  // MARK: One drag monitor

  @Test("One monitor feeds both zones; a zone that is off hears nothing; the monitor stops with the last")
  func dragHub() async throws {
    let pasteboard = HubPasteboard()
    let hub = DragHub(pasteboard: pasteboard)
    let upload = Listener()
    let compress = Listener()
    hub.register(upload, sample: { urls, _ in upload.samples.append(urls.fileURLs) }, ended: { upload.ends += 1 })
    hub.register(compress, sample: { urls, _ in compress.samples.append(urls.fileURLs) }, ended: { compress.ends += 1 })
    hub.setActive(true, for: upload)
    #expect(hub.isMonitoring)
    hub.setActive(true, for: compress)
    pasteboard.drop([URL(fileURLWithPath: "/tmp/a.jpg")])
    hub.dragMonitor.dragEventOccurred()
    await waitUntil { upload.samples.count == 1 && compress.samples.count == 1 }
    #expect(pasteboard.reads == 1, "one read for both zones")
    hub.dragMonitor.mouseUpOccurred()
    #expect(upload.ends == 1 && compress.ends == 1)
    hub.setActive(false, for: upload)
    #expect(hub.isMonitoring)
    pasteboard.drop([URL(fileURLWithPath: "/tmp/b.jpg")])
    hub.dragMonitor.dragEventOccurred()
    await waitUntil { compress.samples.count == 2 }
    #expect(upload.samples.count == 1)
    hub.setActive(false, for: compress)
    #expect(!hub.isMonitoring)
  }

  @Test("The upload zone's controller still works on its own hub, and shares one when given")
  func controllersShareTheHub() throws {
    let (preferences, _) = try makeStore()
    let hub = DragHub(pasteboard: HubPasteboard())
    let compress = CompressZoneController(
      model: CompressZoneModel(preferences: preferences.localCompress), preferences: preferences,
      hub: hub)
    compress.setEnabled(true)
    #expect(hub.isMonitoring)
    compress.model.dragDidChange(fileURLs: [URL(fileURLWithPath: "/tmp/a.jpg")], modifiers: [])
    #expect(compress.model.isWindowVisible)
    compress.setEnabled(false)
    #expect(!compress.model.isWindowVisible)
    #expect(!hub.isMonitoring)
  }

  @Test("Compress Zone ignores non-image files while accepting images and folders")
  func filtersNonImageFiles() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()

    let nonImages = [
      URL(fileURLWithPath: "/tmp/clip.mp4"),
      URL(fileURLWithPath: "/tmp/doc.pdf"),
      URL(fileURLWithPath: "/tmp/icon.svg"),
      URL(fileURLWithPath: "/tmp/anim.gif"),
      URL(fileURLWithPath: "/tmp/archive.zip"),
    ]
    model.dragDidChange(fileURLs: nonImages, modifiers: [])
    #expect(!model.isDragActive)
    #expect(!model.isWindowVisible)
    #expect(model.draggedFileURLs.isEmpty)

    model.drop(fileURLs: nonImages)
    #expect(!model.isWindowVisible)
    #expect(model.cards.isEmpty)

    // A macOS package (e.g. .app bundle) is a directory on disk, but must not wake up Compress Zone.
    let bundle = box.images.appendingPathComponent("Demo.app", isDirectory: true)
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    model.dragDidChange(fileURLs: [bundle], modifiers: [])
    #expect(!model.isDragActive)
    #expect(!model.isWindowVisible)

    // A folder on disk is accepted (even without a trailing slash).
    let folder = box.images.appendingPathComponent("album", isDirectory: false)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let photo = try box.photo("album/pic.jpg", seed: 7)
    model.dragDidChange(fileURLs: [nonImages[0], folder], modifiers: [])
    #expect(model.isDragActive)
    #expect(model.isWindowVisible)
    #expect(model.draggedFileURLs == [folder])

    model.drop(fileURLs: [nonImages[0], nonImages[2], folder])
    await waitUntil { model.cards.count == 1 && model.cards[0].isCompressed }
    #expect(model.cards[0].original == photo.standardizedFileURL)

    // Promised images still wake up the panel.
    model.dismiss()
    model.dragDidChange(DraggedImages(promisedImages: 1), modifiers: [])
    #expect(model.isDragActive)
    #expect(model.isWindowVisible)
  }

  @Test("The shared key gates the compress zone's drag too")
  func modifierGate() throws {
    let (preferences, _) = try makePreferences()
    let model = CompressZoneModel(preferences: preferences)
    model.dragVisibilityModifier = .option
    model.dragDidChange(fileURLs: [URL(fileURLWithPath: "/tmp/a.jpg")], modifiers: [])
    #expect(!model.isWindowVisible)
    model.dragDidChange(fileURLs: [URL(fileURLWithPath: "/tmp/a.jpg")], modifiers: .option)
    #expect(model.isWindowVisible)
    model.dragDidEnd()
    #expect(!model.isWindowVisible)
  }

  // MARK: Words

  @Test("A compressed card: sizes, the saving, the pixel size and where the copy went")
  func compressedWords() {
    let source = URL(fileURLWithPath: "/tmp/pics/hero-sunset.png")
    let result = LocalCompressResult(
      source: source, outcome: .compressed,
      output: URL(fileURLWithPath: "/tmp/pics/hero-sunset.jpg"), sourceBytes: 1_400_000,
      outputBytes: 250_000, sourceSize: LocalPixelSize(width: 1920, height: 960),
      outputSize: LocalPixelSize(width: 1920, height: 960), sourceFormat: "image/png",
      outputFormat: "image/jpeg", backup: LocalBackupRef(runID: "20261211-093828-a1b2", index: 0))
    let card = CompressZoneModel.Card(original: source, phase: .done(result), result: result)
    let status = CompressCardStatus(card, retentionDays: 7, convertsToJPEG: ConvertibleFormat.defaults)
    #expect(status.percent == "−82%")
    #expect(status.isSaving)
    #expect(status.meta == "1920 × 960 · Saved next to original")
    let choice = try! #require(CompressFormatChoice(card))
    #expect(choice.label == "PNG → JPEG")
    // Too narrow for the full pill: `→ JPEG`, the full words in its help.
    #expect(choice.shortLabel == "→ JPEG")
    #expect(choice.shortHelp == "PNG → JPEG · Change Format")
    let items = choice.items(placement: .default)
    #expect(items.map(\.title) == ["Convert to JPEG", "Keep PNG", "Convert to WebP"])
    #expect(items.map(\.note) == ["Saved next to the PNG", "Replaces the original", "Saved next to the PNG"])
    #expect(items.map(\.isChecked) == [true, false, false])

    let webpResult = LocalCompressResult(
      source: source, outcome: .compressed,
      output: URL(fileURLWithPath: "/tmp/pics/hero-sunset.webp"), sourceBytes: 1_400_000,
      outputBytes: 180_000, sourceSize: LocalPixelSize(width: 1920, height: 960),
      outputSize: LocalPixelSize(width: 1920, height: 960), sourceFormat: "image/png",
      outputFormat: "image/webp", backup: LocalBackupRef(runID: "20261211-093828-a1b2", index: 0))
    let webpCard = CompressZoneModel.Card(original: source, phase: .done(webpResult), result: webpResult)
    let webpChoice = try! #require(CompressFormatChoice(webpCard))
    #expect(webpChoice.current == .webp)
    #expect(webpChoice.label == "PNG → WEBP")
    #expect(webpChoice.shortLabel == "→ WEBP")
    #expect(webpChoice.items(placement: .default).map(\.isChecked) == [false, false, true])

    let webpSource = URL(fileURLWithPath: "/tmp/pics/hero.webp")
    let keptWebP = LocalCompressResult(
      source: webpSource, outcome: .compressed,
      output: webpSource, sourceBytes: 500_000,
      outputBytes: 250_000, sourceSize: LocalPixelSize(width: 1920, height: 960),
      outputSize: LocalPixelSize(width: 1920, height: 960), sourceFormat: "image/webp",
      outputFormat: "image/webp", backup: LocalBackupRef(runID: "20261211-093828-a1b2", index: 1))
    let keptWebPCard = CompressZoneModel.Card(original: webpSource, phase: .done(keptWebP), result: keptWebP)
    let keptWebPChoice = try! #require(CompressFormatChoice(keptWebPCard))
    #expect(keptWebPChoice.current == .keepFormat)
    #expect(keptWebPChoice.items(placement: .default).map(\.title) == ["Keep WebP", "Convert to JPEG", "Convert to PNG"])
  }

  @Test("Resized, replaced in place, saved to a folder, skipped, failed, waiting")
  func otherWords() {
    let source = URL(fileURLWithPath: "/tmp/pics/IMG_2817.jpg")
    func result(_ outcome: LocalCompressResult.Outcome, output: URL?) -> LocalCompressResult {
      LocalCompressResult(
        source: source, outcome: outcome, output: output, sourceBytes: 4_600_000,
        outputBytes: output == nil ? nil : 1_100_000,
        sourceSize: LocalPixelSize(width: 6000, height: 4000),
        outputSize: output == nil ? nil : LocalPixelSize(width: 2048, height: 1365),
        sourceFormat: "image/jpeg", outputFormat: "image/jpeg", replacedOriginal: output == source)
    }
    #expect(CompressCardStatus.dimensions(result(.compressed, output: source)) == "6000 × 4000 → 2048 × 1365")
    #expect(CompressCardStatus.destination(result(.compressed, output: source)) == "Replaced in place")
    #expect(
      CompressCardStatus.destination(
        result(.compressed, output: URL(fileURLWithPath: "/tmp/Compressed/IMG_2817.jpg")))
        == "Saved to Compressed")
    func status(_ phase: CompressZoneModel.Card.Phase) -> CompressCardStatus {
      CompressCardStatus(
        CompressZoneModel.Card(original: source, phase: phase, originalBytes: 640_000),
        retentionDays: 3, convertsToJPEG: ConvertibleFormat.defaults)
    }
    #expect(status(.done(result(.skipped(.alreadyCompressed), output: nil))).line == "Already compressed")
    #expect(
      status(.done(result(.skipped(.compressor(.notSmaller)), output: nil))).line
        == "Not smaller · left as it is")
    let failed = status(.done(result(.failed("You don’t have permission to save the file."), output: nil)))
    #expect(failed.line == "Couldn’t compress" && failed.meta == "Can’t write to this folder.")
    #expect(CompressCardActions.specs(for: failed).map(\.id) == ["reveal"])
    // After a restore its icon takes Restore's place, so the row stays one line.
    #expect(
      CompressCardActions.specs(for: status(.restored)).map(\.id)
        == ["compressAgain", "compression", "reveal", "copy", "open"])
    #expect(
      CompressCardActions.specs(for: status(.notRestored(.outputChanged))).first?.help
        == "Show Original")
    // The × is for finished cards only.
    #expect(CompressCardActions.canRemove(failed))
    #expect(CompressCardActions.canRemove(status(.restored)))
    #expect(!CompressCardActions.canRemove(status(.waiting)))
    #expect(!CompressCardActions.canRemove(status(.compressing)))
    #expect(CompressCardActions.remove.help == "Remove from Zone")
    #expect(status(.waiting).line == "Waiting")
    #expect(status(.backupExpired).meta == "Backups are kept for 3 days.")
    #expect(status(.notRestored(.outputChanged)).meta == "The file changed after compressing.")
    #expect(
      CompressCardStatus.expectedFormat(
        of: URL(fileURLWithPath: "/a.png"), convertsToJPEG: ConvertibleFormat.defaults) == "PNG → JPEG")
    #expect(
      CompressCardStatus.expectedFormat(
        of: URL(fileURLWithPath: "/a.png"), convertTo: .webp,
        convertsToJPEG: ConvertibleFormat.defaults) == "PNG → WEBP")
    #expect(
      CompressCardStatus.expectedFormat(
        of: URL(fileURLWithPath: "/a.webp"), convertTo: .webp,
        convertsToJPEG: ConvertibleFormat.defaults) == "WEBP")
  }

  @Test("Card status uses sourceMime when present and falls back to extension without disk access")
  func cardStatusUsesSourceMimeWithoutDiskIO() {
    let missingJPEG = URL(fileURLWithPath: "/nonexistent/disguised.jpg")
    let fallbackCard = CompressZoneModel.Card(
      original: missingJPEG, phase: .waiting, originalBytes: 640_000, sourceMime: nil)
    let fallbackStatus = CompressCardStatus(
      fallbackCard, retentionDays: 3, convertsToJPEG: ConvertibleFormat.defaults)
    #expect(fallbackStatus.meta.hasSuffix(" · JPEG"))

    let detectedCard = CompressZoneModel.Card(
      original: missingJPEG, phase: .compressing, originalBytes: 640_000, sourceMime: "image/png")
    let detectedStatus = CompressCardStatus(
      detectedCard, retentionDays: 3, convertsToJPEG: ConvertibleFormat.defaults)
    #expect(detectedStatus.meta.hasSuffix(" · PNG → JPEG"))
  }

  @Test("The format comes from the file's bytes off-main: a JPEG named x.jpg.jpg is a JPEG, a PNG named .jpg is a PNG")
  func formatFromContent() async throws {
    let box = try Box()
    defer { box.remove() }
    let jpeg = try box.photo("x.jpg.jpg", seed: 5, type: .jpeg)
    let png = try box.photo("y.jpg", seed: 6, type: .png)
    // Without sourceMime, expectedFormat falls back to extension (never reading disk).
    #expect(
      CompressCardStatus.expectedFormat(of: png, convertsToJPEG: ConvertibleFormat.defaults)
        == "JPEG")
    #expect(
      CompressCardStatus.expectedFormat(
        of: png, sourceMime: "image/png", convertsToJPEG: ConvertibleFormat.defaults)
        == "PNG → JPEG")
    let model = box.model()
    model.drop(fileURLs: [jpeg, png])
    await waitUntil {
      model.cards.count == 2
        && model.cards.allSatisfy {
          if case .done = $0.phase { return $0.sourceMime != nil }
          return false
        }
    }
    let jpegCard = try #require(model.cards.first { $0.original == jpeg })
    let pngCard = try #require(model.cards.first { $0.original == png })
    #expect(jpegCard.sourceMime == "image/jpeg")
    #expect(jpegCard.result?.sourceFormat == "image/jpeg")
    #expect(pngCard.sourceMime == "image/png")
    #expect(pngCard.result?.sourceFormat == "image/png")
  }

  @Test("Shown from the menu bar, the compress zone hides the delay after the last interaction unless pinned")
  func menuBarShowAutoHides() throws {
    let box = try Box()
    defer { box.remove() }
    final class Clock { var pending: (@MainActor () -> Void)? }
    func make() -> (CompressZoneModel, Clock) {
      let model = box.model()
      model.autoHidesResultsAfter = 5
      let clock = Clock()
      model.autoHideScheduler = { delay, action in
        #expect(delay == 5)
        clock.pending = action
        return { clock.pending = nil }
      }
      return (model, clock)
    }
    func fire(_ clock: Clock) {
      let run = clock.pending
      clock.pending = nil
      run?()
    }
    let (model, clock) = make()
    model.presentFromMenuBar()
    #expect(model.isWindowVisible)
    fire(clock)
    #expect(!model.isWindowVisible)

    let (pinned, pinnedClock) = make()
    pinned.presentFromMenuBar()
    pinned.togglePin()
    fire(pinnedClock)
    #expect(pinned.isWindowVisible)

    let (hovered, hoveredClock) = make()
    hovered.presentFromMenuBar()
    // The pointer over the panel does not hold it: the last interaction starts the delay.
    hovered.pointerDidEnter()
    hovered.pointerDidInteract()
    #expect(hovered.isWindowVisible)
    fire(hoveredClock)
    #expect(!hovered.isWindowVisible)

    let (standing, standingClock) = make()
    standing.revealOnDemand()
    fire(standingClock)
    #expect(!standing.isWindowVisible && !standing.isShownOnDemand)
  }

  @Test("The footer: progress while working, totals after")
  func footerWords() {
    var totals = LocalCompressTotals()
    totals.files = 4
    totals.compressed = 2
    totals.bytesBefore = 9_600_000
    totals.bytesAfter = 1_600_000
    let done = CompressZoneFooter.words(processing: false, progress: (4, 4, 0), totals: totals)
    #expect(done.lead == "4 images" && done.percent == "−83%" && done.isSaving)
    let working = CompressZoneFooter.words(processing: true, progress: (3, 9, 1), totals: totals)
    #expect(working.lead == "Done 3/9" && working.failed == "Failed 1")
    let clean = CompressZoneFooter.words(processing: true, progress: (3, 9, 0), totals: totals)
    #expect(clean.failed == nil)
    #expect(CompressSettingsPane.historySummary(runs: 0, bytes: 0) == "None")
  }

  // MARK: The model on real files

  @Test("A drop compresses in place, records the day's run, and Restore puts the original back byte for byte")
  func dropAndRestore() async throws {
    let box = try Box()
    defer { box.remove() }
    let database = try PinaxAppModel.openCatalog(
      at: box.root.appendingPathComponent("catalog.sqlite"), createIfNeeded: true)
    let model = box.model(activity: LocalCompressActivity(database: database, mode: .daily))
    let a = try box.photo("a.jpg", seed: 1)
    let original = try Data(contentsOf: a)
    model.drop(fileURLs: [a])
    #expect(model.isWindowVisible)
    await waitUntil { model.cards.first?.isCompressed == true }
    let card = try #require(model.cards.first)
    #expect(card.file == a.standardizedFileURL)
    #expect(try Data(contentsOf: a).count < original.count)
    let days = try RunLog.runs(query: RunQuery(category: .library), in: database)
      .filter { $0.kind == .localCompressDaily }
    #expect(days.count == 1)

    model.restore(card.id)
    await waitUntil { model.cards.first?.phase == .restored }
    #expect(try Data(contentsOf: a) == original)
    let status = CompressCardStatus(
      try #require(model.cards.first), retentionDays: 7, convertsToJPEG: ConvertibleFormat.defaults)
    #expect(status.line?.hasPrefix("Original restored · ") == true)

    // Compress Again makes the copy anew from the backup.
    model.compressAgain(card.id)
    await waitUntil { model.cards.first?.isCompressed == true }
    let compressed = try Data(contentsOf: a)
    #expect(compressed.count < original.count)

    // The ×: the card leaves the zone; the file and its history stay.
    model.remove(card.id)
    #expect(model.cards.isEmpty)
    #expect(model.totals.files == 0)
    #expect(try Data(contentsOf: a) == compressed)
    #expect(
      try RunLog.runs(query: RunQuery(category: .library), in: database)
        .filter { $0.kind == .localCompressDaily }.count == 1)
  }

  @Test("A file compressed before is left alone: Already compressed")
  func alreadyCompressed() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()
    let a = try box.photo("a.jpg", seed: 2)
    model.drop(fileURLs: [a])
    await waitUntil { model.cards.first?.isCompressed == true }
    model.drop(fileURLs: [a])
    await waitUntil { model.cards.count == 2 && !model.isProcessing }
    guard case .done(let result) = model.cards[0].phase else {
      Issue.record("not done: \(model.cards[0].phase)")
      return
    }
    #expect(result.skip == .alreadyCompressed)
    #expect(model.cards[0].backup == nil)
    model.clearAll()
    #expect(model.cards.isEmpty)
  }

  @Test("A PNG becomes a JPEG beside it; the pill keeps it a PNG; Restore of a copy beside sends it to the Trash")
  func formatPillAndTrash() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()
    model.trashedCardDelay = 0
    model.autoHideScheduler = { _, action in
      Task { @MainActor in action() }
      return {}
    }
    let png = try box.photo("hero.png", seed: 3, type: .png)
    let original = try Data(contentsOf: png)
    model.drop(fileURLs: [png])
    await waitUntil { model.cards.first?.isCompressed == true }
    let card = try #require(model.cards.first)
    #expect(card.file.pathExtension == "jpg")
    #expect(FileManager.default.fileExists(atPath: png.path))
    #expect(CompressFormatChoice(card)?.current == .jpeg)

    // A noisy photo has too many colors for a PNG: the JPEG goes, the PNG
    // stays as it was, and the pill is still there to go back.
    model.setOutput(card.id, .keepFormat)
    await waitUntil {
      if case .done(let result) = model.cards.first?.phase { return !result.isCompressed }
      return false
    }
    let kept = try #require(model.cards.first)
    guard case .done(let skipped) = kept.phase else { return }
    #expect(skipped.skip == .compressor(.tooManyColors))
    #expect(kept.file.pathExtension == "png")
    #expect(!FileManager.default.fileExists(atPath: png.deletingPathExtension().appendingPathExtension("jpg").path))
    #expect(try Data(contentsOf: png) == original)
    #expect(CompressFormatChoice(kept)?.current == .keepFormat)

    // Back to JPEG, then restore: the JPEG goes to the (stand-in) Trash.
    model.setOutput(kept.id, .jpeg)
    await waitUntil { model.cards.first?.file.pathExtension == "jpg" }
    model.restore(kept.id)
    await waitUntil { model.cards.isEmpty }
    #expect(try Data(contentsOf: png) == original)
    #expect(box.trashed.contains { $0.hasSuffix("hero.jpg") })
  }

  @Test("Convert All changes every card with a format pill, and no setting")
  func convertAll() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()
    let first = try box.photo("one.png", seed: 3, type: .png)
    let second = try box.photo("two.png", seed: 4, type: .png)
    model.drop(fileURLs: [first, second])
    await waitUntil { model.cards.count == 2 && model.cards.allSatisfy(\.isCompressed) }
    let convertTo = model.preferences.convertTo
    #expect(model.sharedOutput == .jpeg)

    // A restored card has no pill: it is left as it is.
    let restored = try #require(model.cards.first { $0.original.lastPathComponent == "two.png" })
    model.restore(restored.id)
    await waitUntil { model.cards.contains { $0.phase == .movedToTrash || $0.phase == .restored } }
    let kept = try #require(model.cards.first { $0.id != restored.id })
    #expect(model.convertibleCards.map(\.card.id) == [kept.id])

    // PNG asked of a PNG is Keep.
    model.convertAll(to: .png)
    await waitUntil { !model.isProcessing }
    let after = try #require(model.cards.first { $0.id == kept.id })
    #expect(after.requestedOutput == .keepFormat)
    #expect(model.sharedOutput == .keepFormat)
    #expect(model.cards.first { $0.id == restored.id }?.requestedOutput == nil)
    #expect(model.preferences.convertTo == convertTo)

    model.convertAll(to: .jpeg)
    #expect(model.cards.first { $0.id == kept.id }?.phase == .compressing)
    #expect(model.convertibleCards.isEmpty, "a card being made cannot change")
    await waitUntil { !model.isProcessing }
    #expect(model.sharedOutput == .jpeg)
  }

  @Test("Convert All makes both cards of one run again, each keeping its own record")
  func convertAllOfOneRun() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()
    let files = [
      try box.photo("one.png", seed: 3, type: .png), try box.photo("two.png", seed: 4, type: .png),
    ]
    model.drop(fileURLs: files)
    await waitUntil { model.cards.count == 2 && model.cards.allSatisfy(\.isCompressed) }
    model.convertAll(to: .keepFormat)
    await waitUntil { !model.isProcessing }
    #expect(model.cards.allSatisfy { $0.requestedOutput == .keepFormat && $0.backup != nil })
    model.convertAll(to: .jpeg)
    await waitUntil { !model.isProcessing }
    #expect(model.cards.allSatisfy { $0.file.pathExtension == "jpg" && $0.backup != nil })
  }

  @Test("A copy edited afterwards is not restored; a deleted backup reads as expired")
  func refusedAndExpired() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()
    let a = try box.photo("a.jpg", seed: 4)
    let b = try box.photo("b.jpg", seed: 5)
    model.drop(fileURLs: [a, b])
    await waitUntil { model.cards.count == 2 && model.cards.allSatisfy(\.isCompressed) }
    let cardA = try #require(model.cards.first { $0.original.lastPathComponent == "a.jpg" })
    let cardB = try #require(model.cards.first { $0.original.lastPathComponent == "b.jpg" })
    try Data("edited".utf8).write(to: a)
    model.restore(cardA.id)
    await waitUntil { model.cards.first { $0.id == cardA.id }?.phase == .notRestored(.outputChanged) }
    #expect(try Data(contentsOf: a) == Data("edited".utf8))
    var revealed: [URL] = []
    model.fileRevealer = { revealed = $0 }
    model.revealOriginal(cardA.id)
    #expect(revealed.first?.path.hasPrefix(box.originals.path) == true)

    let run = try #require(cardB.backup?.runID)
    try box.store.delete(run)
    model.restore(cardB.id)
    await waitUntil { model.cards.first { $0.id == cardB.id }?.phase == .backupExpired }
  }

  @Test("More than the threshold opens the batch window and leaves one batch card")
  func batchHandOff() async throws {
    let box = try Box()
    defer { box.remove() }
    box.preferences.batchThreshold = 2
    let model = box.model()
    var handed: [URL] = []
    model.openBatchWindow = { handed = $0.map(\.url) }
    var shown = 0
    model.showBatchWindow = { shown += 1 }
    let folder = box.images.appendingPathComponent("trip", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for index in 0..<3 { _ = try box.photo("trip/\(index).jpg", seed: UInt64(10 + index)) }
    model.drop(fileURLs: [folder])
    await waitUntil { model.batch != nil }
    #expect(handed.count == 3)
    #expect(model.cards.isEmpty)
    #expect(model.batch?.state == .notStarted)
    let notStarted = CompressBatchCardView.lines(try #require(model.batch))
    #expect(notStarted.state == "Not started")
    #expect(notStarted.detail.hasSuffix(" · 3 JPEG"))
    #expect(model.batch?.folder?.standardizedFileURL == folder.standardizedFileURL)
    model.updateBatch(.running(done: 1, total: 3))
    let running = CompressBatchCardView.lines(try #require(model.batch))
    #expect(running.state == "Compressing 1 of 3")
    #expect(!running.detail.contains("·"))
    model.showBatch()
    #expect(shown == 1)
    #expect(model.totals.files == 0, "the batch card is not counted")
    var restored = 0
    model.restoreBatchOriginals = { restored += 1 }
    model.restoreBatch()
    #expect(restored == 0, "nothing to restore while running")
    model.removeBatch()
    #expect(model.batch != nil, "a running batch's card stays")
    var totals = LocalCompressTotals()
    totals.compressed = 2
    totals.skipped = 1
    totals.bytesBefore = 3_000_000
    totals.bytesAfter = 480_000
    model.updateBatch(.finished(totals))
    let done = CompressBatchCardView.lines(try #require(model.batch))
    #expect(done.state.hasSuffix(" · −84%"))
    #expect(done.detail == "2 compressed · 1 skipped")
    model.restoreBatch()
    #expect(restored == 1)
    model.removeBatch()
    #expect(model.batch == nil)
    #expect(handed.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "Remove leaves the files")
  }

  @Test("removeBatch() and clearAll() invoke onBatchCleared and release zoneBatch in PinaxAppModel")
  func batchClearedReleasesZoneBatch() async throws {
    let box = try Box()
    defer { box.remove() }
    box.preferences.batchThreshold = 2
    let model = box.model()
    var clearedCount = 0
    model.onBatchCleared = { clearedCount += 1 }
    let files = try (0..<3).map { try box.photo("cb-\($0).jpg", seed: UInt64(50 + $0)) }

    // Calling removeBatch or clearAll when batch is already nil does not fire onBatchCleared.
    model.removeBatch()
    model.clearAll()
    #expect(clearedCount == 0)

    model.drop(fileURLs: files)
    await waitUntil { model.batch != nil }
    model.updateBatch(.running(done: 0, total: 3))
    model.removeBatch()
    #expect(clearedCount == 0, "running batch stays, callback does not fire")

    model.updateBatch(.finished(LocalCompressTotals()))
    model.removeBatch()
    #expect(model.batch == nil)
    #expect(clearedCount == 1)

    model.drop(fileURLs: files)
    await waitUntil { model.batch != nil }
    model.clearAll()
    #expect(model.batch == nil)
    #expect(clearedCount == 2)

    // PinaxAppModel wiring: zoneBatch stays alive after the batch window closes, then
    // is released when removeBatch() or clearAll() clears the zone's batch card.
    let (database, dbDir) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: dbDir) }
    let suite = "compress-zone-app-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let app = PinaxAppModel(dockIcon: inertDockIcon, defaults: defaults, databaseOpener: { database })
    await app.start()
    app.batchCompress.makeCompressor = { LocalCompressor(store: box.store) }
    let zone = try #require(app.compressZone?.model)
    zone.preferences.batchThreshold = 2

    func openCloseAndTrackBatch() async throws -> WeakBatchBox {
      zone.drop(fileURLs: files)
      await waitUntil { zone.batch != nil && app.batchCompress.models.count == 1 }
      let batchModel = try #require(app.batchCompress.models.first)
      let weakBox = WeakBatchBox(batchModel)
      await waitUntil { !batchModel.isAdding }
      autoreleasepool {
        if let window = NSApp.windows.first(where: { $0.delegate === app.batchCompress }) {
          window.close()
        }
      }
      await waitUntil { app.batchCompress.models.isEmpty }
      return weakBox
    }

    let firstBatch = try await openCloseAndTrackBatch()
    // After the window closes, zoneBatch still retains the model for Restore Originals.
    #expect(firstBatch.value != nil)
    zone.removeBatch()
    await waitUntil { firstBatch.value == nil }
    #expect(firstBatch.value == nil)

    let secondBatch = try await openCloseAndTrackBatch()
    #expect(secondBatch.value != nil)
    zone.clearAll()
    await waitUntil { secondBatch.value == nil }
    #expect(secondBatch.value == nil)
  }

  @Test("The batch card's icons follow its state")
  func batchCardIcons() {
    typealias Card = CompressBatchCardView
    // Remove is the card's ×, not a fourth icon.
    #expect(Card.specs.map(\.help) == ["Show Window", "Restore Originals", "Show in Finder"])
    let enabled = { (state: CompressZoneModel.BatchCard.State) in
      Card.specs.filter { Card.isEnabled($0, state: state) }.map(\.id)
    }
    #expect(enabled(.notStarted) == [Card.showWindow.id])
    #expect(enabled(.running(done: 1, total: 2)) == [Card.showWindow.id, Card.reveal.id])
    #expect(enabled(.finished(LocalCompressTotals())).count == 3)
    #expect(Card.canRemove(.notStarted))
    #expect(!Card.canRemove(.running(done: 1, total: 2)))
    #expect(Card.canRemove(.finished(LocalCompressTotals())))
    let files = ["a.jpg", "b.JPG", "c.png", "d.jpeg"].map { URL(fileURLWithPath: "/tmp/\($0)") }
    #expect(CompressZoneModel.BatchCard.formats(of: files) == "3 JPEG, 1 PNG")
  }

  @Test("Stop All drops the images not yet started and keeps the finished ones")
  func stopAll() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()
    let files = try (0..<8).map { try box.photo("\($0).jpg", seed: UInt64(20 + $0)) }
    model.drop(fileURLs: files)
    await waitUntil { model.cards.count == 8 }
    #expect(
      model.cards.filter { $0.phase == .compressing }.count <= LocalCompressor.defaultConcurrency)
    model.stopAll()
    await waitUntil { !model.isProcessing }
    #expect(model.cards.count < 8)
    #expect(model.cards.allSatisfy { !$0.phase.isPending })
  }

  @Test("Backups older than the keeping time go; newer ones stay")
  func pruner() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()
    let a = try box.photo("a.jpg", seed: 30)
    model.drop(fileURLs: [a])
    await waitUntil { model.cards.first?.isCompressed == true }
    let pruner = LocalBackupPruner(store: box.store, retention: { 86_400 })
    #expect(await pruner.pruneNow().isEmpty)
    #expect(await pruner.pruneNow(now: Date().addingTimeInterval(2 * 86_400)).count == 1)
    // The originals go; the run stays on record for the history.
    let run = try #require(box.store.runs().first)
    #expect(run.prunedAt != nil && run.backupBytes == 0)
  }

  // MARK: Memory

  /// 300 images through the zone, ten drops of 30 (the batch threshold),
  /// with the footprint sampled before, at its highest and after Clear All.
  /// Opt-in: `PINAX_COMPRESS_MEMORY=1`.
  @Test(
    "300 images: the footprint comes back near where it started",
    .enabled(if: ProcessInfo.processInfo.environment["PINAX_COMPRESS_MEMORY"] == "1"))
  func memory() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()
    // One photo, copied: the zone tells files apart by the marker Pinax
    // writes, not by their bytes, so each copy is compressed in full.
    let first = try box.photo("m0.jpg", seed: 100, width: 2000, height: 1500)
    var files = [first]
    for index in 1..<300 {
      let copy = box.images.appendingPathComponent("m\(index).jpg")
      try FileManager.default.copyItem(at: first, to: copy)
      files.append(copy)
    }
    let start = Footprint.now()
    var peak = start
    for drop in stride(from: 0, to: 300, by: 30) {
      model.drop(fileURLs: Array(files[drop..<drop + 30]))
      await waitUntil(timeout: 600) {
        peak = max(peak, Footprint.now())
        return model.cards.count == drop + 30 && !model.isProcessing
      }
    }
    let withCards = Footprint.now()
    let totals = model.totals
    let compressed = totals.compressed
    let thumbnails = model.cards.filter { $0.thumbnail != nil }.count
    #expect(compressed == 300)
    model.clearAll()
    try? await Task.sleep(nanoseconds: 500_000_000)
    let end = Footprint.now()
    print("compress zone memory: start \(start / 1_000_000) MB, peak \(peak / 1_000_000) MB, 300 cards \(withCards / 1_000_000) MB, after Clear All \(end / 1_000_000) MB; \(compressed) compressed, \(thumbnails) thumbnails, \(totals.bytesBefore) → \(totals.bytesAfter) bytes")
    #expect(model.cards.isEmpty)
    #expect(end < start + 150_000_000)
  }

  // MARK: Narrow panel

  @Test("At the narrowest panel every card fits, and thumbnails and text line up")
  func narrowListCards() async throws {
    let width = DropZoneSize.widthRange.lowerBound
    let frames = try await hostCompressZone(width: width, layout: .list)
    let cards = frames.filter { $0.key.role == .card }
    #expect(cards.count == 4)
    let inset = DesignMetrics.dropZone.panelInset
    for frame in cards.values {
      #expect(frame.minX >= inset - 0.5)
      #expect(frame.maxX <= width - inset + 0.5)
    }
    for role in [DropZoneLayoutKey.Role.thumbnail, .text] {
      let lefts = Set(frames.filter { $0.key.role == role }.values.map { ($0.minX * 2).rounded() })
      #expect(lefts.count == 1, "\(role) at one x")
    }
    for (part, buttons) in frames where part.role == .buttons {
      let card = try #require(frames[.init(card: part.card, role: .card)])
      #expect(buttons.maxX <= card.maxX)
      // The pill shortens instead of taking a line of its own.
      #expect(buttons.height <= DesignMetrics.dropZone.iconButtonHeight + 0.5, "\(buttons)")
    }
  }

  @Test("At the default width a List card is about 90 pt and cards sit 6 pt apart")
  func listCardHeight() async throws {
    let frames = try await hostCompressZone(width: DropZonePanel.defaultSize.width, layout: .list)
    let cards = frames.filter { $0.key.role == .card }.values.sorted { $0.minY < $1.minY }
    #expect(cards.count == 4)
    for card in cards { #expect(abs(card.height - 90) <= 2, "\(card)") }
    for (upper, lower) in zip(cards, cards.dropFirst()) {
      #expect(abs(lower.minY - upper.maxY - DesignMetrics.dropZone.listGap) < 0.5)
    }
  }

  @Test("Compact rows are 66 pt and 4 pt apart, and fit the narrowest panel")
  func compactRows() async throws {
    for width in [DropZonePanel.defaultSize.width, DropZoneSize.widthRange.lowerBound] {
      let frames = try await hostCompressZone(width: width, layout: .compact)
      let cards = frames.filter { $0.key.role == .card }.values.sorted { $0.minY < $1.minY }
      #expect(cards.count == 4)
      #expect(frames.filter { $0.key.role == .thumbnail }.isEmpty, "no thumbnail in Compact")
      let inset = DesignMetrics.dropZone.panelInset
      for card in cards {
        #expect(abs(card.height - DesignMetrics.dropZone.compactHeight) < 0.5, "\(width): \(card)")
        #expect(card.minX >= inset - 0.5 && card.maxX <= width - inset + 0.5, "\(width): \(card)")
      }
      for (upper, lower) in zip(cards, cards.dropFirst()) {
        #expect(abs(lower.minY - upper.maxY - DesignMetrics.dropZone.compactGap) < 0.5)
      }
    }
  }

  @Test("Compact words: a failure is one red line, a skipped image adds its size, the pixel size at the end")
  func compactWords() {
    let source = URL(fileURLWithPath: "/tmp/pics/pier-dawn.jpg")
    func card(_ phase: CompressZoneModel.Card.Phase, _ result: LocalCompressResult? = nil)
      -> CompressCardStatus
    {
      CompressCardStatus(
        CompressZoneModel.Card(original: source, phase: phase, originalBytes: 342_000, result: result),
        retentionDays: 7, convertsToJPEG: ConvertibleFormat.defaults)
    }
    let skipped = LocalCompressResult(
      source: source, outcome: .skipped(.alreadyCompressed), output: nil, sourceBytes: 342_000,
      outputBytes: nil, sourceSize: LocalPixelSize(width: 2048, height: 1365), outputSize: nil,
      sourceFormat: "image/jpeg", outputFormat: "image/jpeg")
    let status = card(.done(skipped), skipped)
    #expect(status.compactLine == "Already compressed · 342 kB")
    #expect(status.compactDetail == "2048 × 1365")
    let failed = LocalCompressResult(
      source: source, outcome: .failed("Can’t write to this folder"), output: nil,
      sourceBytes: 342_000, outputBytes: nil, sourceSize: nil, outputSize: nil,
      sourceFormat: "image/jpeg", outputFormat: "image/jpeg")
    let failure = card(.done(failed), failed)
    #expect(failure.compactLine == failure.meta && !failure.meta.isEmpty)
    #expect(failure.compactDetail.isEmpty)
    let waiting = card(.waiting)
    #expect(waiting.compactLine == "Waiting")
    #expect(waiting.compactDetail == "342 kB")
  }

  @Test("At the narrowest panel shelf cells fit, and the hover bar fits a cell")
  func narrowShelfCells() async throws {
    let width = DropZoneSize.widthRange.lowerBound
    let frames = try await hostCompressZone(width: width, layout: .shelf)
    let cells = frames.filter { $0.key.role == .card }.values
    #expect(cells.count == 4)
    for frame in cells {
      #expect(frame.minX >= DesignMetrics.dropZone.panelInset - 0.5)
      #expect(frame.maxX <= width - DesignMetrics.dropZone.panelInset + 0.5)
    }
    typealias M = DesignMetrics.dropZone
    let cell = try #require(cells.map(\.width).min())
    // The Compact card's buttons, where the List card's do not fit.
    let bar =
      4 * M.compactGlyphWidth + 3 * M.imagePillButtonGap + 2 * M.imagePillPadding
      + 2 * M.imagePillInset
    #expect(bar <= cell)
  }

  @Test("Button help in the panel keeps to the panel at the ends of a row")
  func helpAlignment() {
    #expect(DropZoneHelp.alignment(index: 0, count: 4) == .leading)
    #expect(DropZoneHelp.alignment(index: 1, count: 4) == .center)
    #expect(DropZoneHelp.alignment(index: 3, count: 4) == .trailing)
    #expect(DropZoneHelp.alignment(index: 0, count: 1) == .leading)
  }

  @Test("Help goes 3 pt below its button, above it near the bottom pills, and stays in the panel")
  func helpPlacement() {
    let panel = CGSize(width: 345, height: 480)
    let size = CGSize(width: 60, height: 18)
    let reserve = DesignMetrics.dropZone.panelBottomInset + DesignMetrics.dropZone.barHeight
    let button = CGRect(x: 100, y: 200, width: 28, height: 22)
    let below = DropZoneHelpPlacement.origin(
      target: button, size: size, kind: .button(.center), panel: panel, bottomReserve: reserve)
    #expect(below.y == button.maxY + 3)
    #expect(below.x == button.midX - size.width / 2)
    // Near the bottom: above, clear of the pills.
    let low = CGRect(x: 100, y: 420, width: 28, height: 22)
    let above = DropZoneHelpPlacement.origin(
      target: low, size: size, kind: .button(.center), panel: panel, bottomReserve: reserve)
    #expect(above.y == low.minY - 3 - size.height)
    // The header's Close: its trailing edge, inside the panel.
    let close = CGRect(x: 311, y: 9, width: 24, height: 24)
    let trailing = DropZoneHelpPlacement.origin(
      target: close, size: size, kind: .button(.trailing), panel: panel, bottomReserve: reserve)
    #expect(trailing.x + size.width <= panel.width - DesignMetrics.dropZone.helpEdgeInset)
    #expect(trailing.y == close.maxY + 3)
    // A cut-off line opens over itself, 7 pt left and 2 pt up.
    let line = CGRect(x: 80, y: 150, width: 200, height: 15)
    let full = DropZoneHelpPlacement.origin(
      target: line, size: CGSize(width: 240, height: 19), kind: .fullText, panel: panel,
      bottomReserve: reserve)
    #expect(full == CGPoint(x: 73, y: 148))
  }

  @Test("Card and header glyphs take their own sizes and offsets")
  func glyphTable() {
    #expect(DropZoneGlyph.spec("doc.on.doc") == .init(size: 10, offset: 0.1))
    #expect(DropZoneGlyph.spec("folder") == .init(size: 11.5, offset: 0.3))
    #expect(DropZoneGlyph.spec("arrow.uturn.backward") == .init(size: 12, offset: -0.6))
    #expect(DropZoneGlyph.spec("gearshape") == .init(size: 12, offset: 0.2))
    #expect(DropZoneGlyph.spec("pin.fill") == DropZoneGlyph.spec("pin"))
  }

  @Test("The format pill's choices are named by the format they make")
  func formatChoiceLabels() {
    #expect(CompressFormatChooser.label(.jpeg, sourceKind: "PNG") == "JPEG")
    #expect(CompressFormatChooser.label(.png, sourceKind: "JPEG") == "PNG")
    #expect(CompressFormatChooser.label(.webp, sourceKind: "PNG") == "WebP")
    #expect(CompressFormatChooser.label(.keepFormat, sourceKind: "PNG") == "PNG")
    #expect(CompressZoneModel.format(ofMime: "image/webp") == .webp)
    let steps = Array(stride(from: 5, through: 85, by: 5))
    #expect(
      CompressZoneView.qualityChoices(current: CompressionQuality(30)).map(\.percent) == steps)
    #expect(
      CompressZoneView.qualityChoices(current: CompressionQuality(64)).map(\.percent)
        == (steps + [64]).sorted())
    #expect(CompressZoneView.qualityMenuTitle(.quality) == "Compression Quality")
    #expect(CompressZoneView.qualityMenuTitle(.compression) == "Compression")
  }

  private func hostCompressZone(width: CGFloat, layout: DropZoneLayout) async throws
    -> [DropZoneLayoutKey.Part: CGRect]
  {
    let (preferences, _) = try makePreferences()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("compress-narrow-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let preview = CompressZonePreviewController(preferences: preferences, directory: directory)
    preview.show(.results)
    preview.state.layout = layout
    let size = CGSize(width: width, height: 900)
    preview.state.panelSize = size
    let box = CompressFramesBox()
    let root = CompressZoneView(model: preview.model, state: preview.state, isPreview: true)
      .frame(width: size.width, height: size.height)
      .onPreferenceChange(DropZoneLayoutKey.self) { frames in
        MainActor.assumeIsolated { box.frames = frames }
      }
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: root)
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    await waitUntil(timeout: 3) { box.frames.filter { $0.key.role == .card }.count >= 4 }
    try? await Task.sleep(nanoseconds: 300_000_000)
    return box.frames
  }

  // MARK: Helpers

  @Test("Keep metadata, as the zone's menu toggles it, reaches the settings a drop compresses with")
  func keepsMetadataReachesTheZone() throws {
    let (preferences, _) = try makePreferences()
    let model = CompressZoneModel(preferences: preferences)
    for origin in [ImageOrigin.file, .otherApp, .photos] {
      #expect(model.settings(for: origin).options.removesMetadata)
    }
    preferences.keepsMetadata = true
    for origin in [ImageOrigin.file, .otherApp, .photos] {
      #expect(!model.settings(for: origin).options.removesMetadata)
    }
  }

  private func makePreferences() throws -> (LocalCompressPreferences, UserDefaults) {
    let suite = "compress-zone-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return (LocalCompressPreferences(defaults: defaults), defaults)
  }

  private func makeStore() throws -> (PreferencesStore, UserDefaults) {
    let suite = "compress-zone-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return (PreferencesStore(defaults: defaults), defaults)
  }

  private func waitUntil(timeout: TimeInterval = 30, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}

/// A temporary folder with images, the backups and a stand-in Trash.
@MainActor
private final class Box {
  let root: URL
  let images: URL
  let originals: URL
  let trash: URL
  let preferences: LocalCompressPreferences

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-compress-zone-\(UUID().uuidString)", isDirectory: true)
    images = root.appendingPathComponent("images", isDirectory: true)
    originals = root.appendingPathComponent("Originals", isDirectory: true)
    trash = root.appendingPathComponent("Trash", isDirectory: true)
    for folder in [images, originals, trash] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let suite = "compress-zone-box-\(UUID().uuidString)"
    preferences = LocalCompressPreferences(defaults: UserDefaults(suiteName: suite)!)
  }

  var store: LocalBackupStore { LocalBackupStore(root: originals) }

  var trashed: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []
  }

  func model(activity: LocalCompressActivity? = nil) -> CompressZoneModel {
    let trash = self.trash
    let compressor = LocalCompressor(store: store) { url in
      try FileManager.default.moveItem(
        at: url, to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
    }
    let model = CompressZoneModel(preferences: preferences, compressor: compressor, activity: activity)
    model.fileRevealer = { _ in }
    model.fileOpener = { _ in }
    model.fileCopier = { _ in }
    return model
  }

  /// A noisy photo saved at the highest quality, which always shrinks.
  func photo(
    _ name: String, seed: UInt64, type: UTType = .jpeg, width: Int = 1200, height: Int = 900
  ) throws -> URL {
    let url = images.appendingPathComponent(name)
    var state = seed &* 6_364_136_223_846_793_005 &+ 1
    func next() -> UInt8 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return UInt8(truncatingIfNeeded: state >> 56)
    }
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let offset = (y * width + x) * 4
        pixels[offset] = UInt8((x * 255) / width) &+ next() / 16
        pixels[offset + 1] = UInt8((y * 255) / height) &+ next() / 16
        pixels[offset + 2] = UInt8(((x + y) * 127) / (width + height)) &+ next() / 16
      }
    }
    let context = try #require(
      CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try #require(context.makeImage())
    let destination = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return url
  }

  func remove() { try? FileManager.default.removeItem(at: root) }
}

private final class HubPasteboard: DragPasteboardReading, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  private var urls: [URL] = []
  private var readTally = 0

  var reads: Int { lock.withLock { readTally } }
  var changeCount: Int { lock.withLock { count } }

  func fileURLs() -> [URL] {
    lock.withLock {
      readTally += 1
      return urls
    }
  }

  func drop(_ urls: [URL]) {
    lock.withLock {
      count += 1
      self.urls = urls
    }
  }
}

@MainActor
private final class Listener {
  var samples: [[URL]] = []
  var ends = 0
}

/// The process's physical footprint, as `footprint` reports it.
private enum Footprint {
  static func now() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
  }
}

@MainActor
private final class CompressFramesBox {
  var frames: [DropZoneLayoutKey.Part: CGRect] = [:]
}

@MainActor
private final class WeakBatchBox {
  weak var value: BatchCompressModel?
  init(_ value: BatchCompressModel) { self.value = value }
}

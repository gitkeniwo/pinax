import AppKit
import CatalogCore
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import PinaxUI

/// Images dragged from other apps: what a drag is taken for, how promises
/// arrive, and what the zones and the batch window do with them. Private
/// pasteboards and temporary folders only.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct ImageIntakeTests {
  // MARK: Reading a drop

  @Test("Photos' promise wins over its preview file, and a failed one is a failure")
  func photosPreviewTrap() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let preview = try box.photo("preview.jpg", seed: 1, width: 64, height: 48)
    let full = try Data(contentsOf: box.photo("full.jpg", seed: 2))
    let pasteboard = box.pasteboard([.photo(type: "public.jpeg", preview: preview)])
    #expect(
      ImageDropReader.draggedImages(on: pasteboard)
        == DraggedImages(fileURLs: [preview], promisedImages: 1, isFromPhotos: true))

    let image = try #require(box.read(pasteboard, [FakePromise([("IMG_1.jpeg", full)])]).first)
    #expect(image.origin == .photos)
    #expect(image.name == "IMG_1.jpeg")
    #expect(try Data(contentsOf: await image.file()) == full)

    let failed = try #require(box.read(pasteboard, [FakePromise([("IMG_1.jpeg", nil)])]).first)
    await #expect(throws: ImageIntakeError.notReceived) { _ = try await failed.file() }
    // The promise cannot even be asked for: still not the preview.
    let absent = try #require(box.read(pasteboard, []).first)
    await #expect(throws: ImageIntakeError.notReceived) { _ = try await absent.file() }
  }

  @Test("A video from Photos is nothing, not its preview file; beside a photo it is left out")
  func videosIgnored() throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let preview = try box.photo("preview.jpg", seed: 1, width: 64, height: 48)
    let movie = box.pasteboard([.photo(type: "com.apple.quicktime-movie", preview: preview)])
    #expect(ImageDropReader.draggedImages(on: movie).isEmpty)
    #expect(!ImageDropReader.canRead(movie))
    let promise = FakePromise([("a.mov", Data([1]))], types: ["com.apple.quicktime-movie"])
    #expect(box.drop(movie, [promise]) == nil)

    let both = box.pasteboard([
      .photo(type: "com.apple.quicktime-movie", preview: preview),
      .photo(type: "public.heic", preview: preview),
    ])
    #expect(ImageDropReader.draggedImages(on: both).count == 1)
    let images = box.read(both, [promise, FakePromise([("b.jpg", Data([1]))])])
    #expect(images.map(\.name) == ["b.jpg"])
  }

  @Test("Only the still of a Live Photo is taken, as two files or as one folder")
  func livePhoto() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let still = try Data(contentsOf: box.photo("still.jpg", seed: 3, width: 64, height: 48))
    let pasteboard = box.pasteboard([.promise("com.apple.live-photo")])
    #expect(ImageDropReader.draggedImages(on: pasteboard).count == 1)
    let pair = FakePromise(
      [("IMG_2.MOV", Data(repeating: 0, count: 32)), ("IMG_2.JPG", still)],
      types: ["com.apple.live-photo"])
    let images = box.read(pasteboard, [pair])
    #expect(images.map(\.name) == ["IMG_2.JPG"])
    #expect(try Data(contentsOf: await images[0].file()) == still)

    let bundle = FakePromise(
      [("IMG_3.pvt/IMG_3.JPG", still), ("IMG_3.pvt/IMG_3.MOV", Data([0]))],
      types: ["com.apple.live-photo"], folder: "IMG_3.pvt")
    let file = try await #require(box.read(pasteboard, [bundle]).first).file()
    #expect(file.lastPathComponent == "IMG_3.JPG")
    #expect(try Data(contentsOf: file) == still)
  }

  @Test("Finder files and folders come through as they are; then image data, JPEG or PNG before TIFF")
  func filesThenData() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let file = try box.photo("a.jpg", seed: 4, width: 64, height: 48)
    let finder = box.pasteboard([.file(file), .file(box.images)])
    #expect(ImageDropReader.draggedImages(on: finder).fileURLs.count == 2)
    guard case .files(let urls)? = box.drop(finder, []) else {
      Issue.record("expected files")
      return
    }
    #expect(urls.map(\.lastPathComponent) == ["a.jpg", "images"])

    let jpeg = try Data(contentsOf: file)
    let data = box.pasteboard([
      .data([(.tiff, Data([9])), (.init("public.jpeg"), jpeg)]), .data([(.tiff, Data([7]))]),
    ])
    #expect(ImageDropReader.canRead(data))
    let images = box.read(data, [])
    #expect(images.map { ($0.name as NSString).pathExtension } == ["jpeg", "tiff"])
    #expect(try Data(contentsOf: await images[0].file()) == jpeg)
    #expect(images.allSatisfy { $0.origin == .otherApp })
  }

  @Test("Links and text are not images, as a drag or as a drop")
  func linksIgnored() throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let link = box.pasteboard([
      .data([(.URL, Data("https://example.com/a.jpg".utf8)), (.string, Data("a".utf8))])
    ])
    let webArchive = box.pasteboard([.promise("com.apple.web-internet-location")])
    for pasteboard in [link, webArchive] {
      #expect(ImageDropReader.draggedImages(on: pasteboard).isEmpty)
      #expect(!ImageDropReader.canRead(pasteboard))
      #expect(box.drop(pasteboard, []) == nil)
    }
  }

  @Test("A real promise on a pasteboard reads as one image of its type")
  func realPromise() throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let delegate = PromiseDelegate()
    let pasteboard = box.pasteboard([])
    pasteboard.writeObjects([NSFilePromiseProvider(fileType: "public.png", delegate: delegate)])
    #expect(ImageDropReader.draggedImages(on: pasteboard).promisedImages == 1)
    #expect(ImageDropReader.promises(on: pasteboard).first?.fileTypes == ["public.png"])
  }

  @Test("A promise nobody keeps times out; a cancelled one's late file is deleted")
  func timeoutAndCancel() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let silent = FakePromise([], names: ["a.jpg"])
    let image = try #require(
      FilePromiseIntake.receive(
        silent, suggestedName: nil, origin: .otherApp, temporaryDirectory: box.temporary,
        timeout: 0.05
      ).first)
    await #expect(throws: ImageIntakeError.notReceived) { _ = try await image.file() }

    let jpeg = try Data(contentsOf: box.photo("a.jpg", seed: 5, width: 64, height: 48))
    let late = FakePromise([("late.jpg", jpeg)], held: true)
    let stopped = try #require(
      FilePromiseIntake.receive(
        late, suggestedName: nil, origin: .otherApp, temporaryDirectory: box.temporary
      ).first)
    stopped.cancel()
    late.deliver()
    FilePromiseIntake.queue.waitUntilAllOperationsAreFinished()
    #expect(box.temporaryFiles.isEmpty)
  }

  // MARK: The drop target

  @Test("Each surface has one target behind its content; a settings preview has none")
  func targets() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let state = DropZoneViewState()
    let compress = host(CompressZoneView(model: box.model(), state: state))
    let upload = host(DropZoneView(model: box.uploadModel(UploadStub()), state: state))
    let batch = host(BatchCompressView(model: box.batchModel()))
    for view in [compress, upload, batch] {
      #expect(targets(in: view).count == 1)
      #expect(targets(in: view).first?.hitTest(.zero) == nil)
    }
    let preview = host(CompressZoneView(model: box.model(), state: state, isPreview: true))
    #expect(targets(in: preview).isEmpty)
  }

  @Test("The target highlights for images, refuses links, and hands the drop over")
  func targetLifecycle() throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let file = try box.photo("a.jpg", seed: 6, width: 64, height: 48)
    let view = ImageDropTargetView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    var highlights: [Bool] = []
    var drops: [ImageDrop] = []
    view.onTargeted = { highlights.append($0) }
    view.onDrop = { drop, _ in drops.append(drop) }

    let link = DragInfo(box.pasteboard([.data([(.URL, Data("https://example.com".utf8))])]))
    #expect(view.draggingEntered(link) == [])
    #expect(highlights.isEmpty)

    let drag = DragInfo(box.pasteboard([.file(file)]))
    #expect(view.draggingEntered(drag) == .copy)
    drag.draggingSourceOperationMask = .generic
    #expect(view.draggingUpdated(drag) == .generic)
    view.draggingExited(drag)
    _ = view.draggingEntered(drag)
    #expect(view.performDragOperation(drag))
    #expect(highlights == [true, false, true, false])
    #expect(drops.count == 1)

    view.accepts = { false }
    #expect(view.draggingEntered(drag) == [])
    #expect(!view.performDragOperation(drag))

    view.accepts = { true }
    view.acceptsFiles = { !ImageDropReader.compressibleURLs($0).isEmpty }
    let video = box.root.appendingPathComponent("clip.mp4")
    try Data([0x00, 0x00, 0x00, 0x18]).write(to: video)
    let videoDrag = DragInfo(box.pasteboard([.file(video)]))
    #expect(view.draggingEntered(videoDrag) == [])
    #expect(!view.performDragOperation(videoDrag))
  }

  // MARK: The monitor

  @Test("The monitor reports promised images, so a web image shows the zone with its count")
  func monitor() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let pasteboard = PromisePasteboard()
    let model = box.model()
    let monitor = DragMonitor(
      pasteboard: pasteboard, onSample: { model.dragDidChange($0, modifiers: $1) },
      onDragEnded: { model.dragDidEnd() })
    monitor.baselinePasteboard()
    pasteboard.advance(DraggedImages())
    monitor.dragEventOccurred()
    await waitUntil { pasteboard.reads == 1 }
    #expect(!model.isWindowVisible)
    monitor.mouseUpOccurred()

    pasteboard.advance(DraggedImages(promisedImages: 3))
    monitor.dragEventOccurred()
    await waitUntil { model.isWindowVisible }
    #expect(model.draggedImages.count == 3 && model.draggedFileURLs.isEmpty)
    #expect(model.dragDestinationSummary == "To Received · originals kept 7 days")
    monitor.dragEventOccurred()
    #expect(pasteboard.reads == 2)
    monitor.mouseUpOccurred()
    #expect(!model.isWindowVisible)
    #expect(
      DropZoneDragOverlay(fileURLs: [], promisedImages: 3, projectName: "Blog").subtitle
        == "3 images into Blog")
  }

  // MARK: Compressing

  @Test("A received image is saved to its folder and compressed there, whatever the placement settings")
  func compressReceived() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    box.preferences.sameFormat = .beside
    box.preferences.changedFormat = .beside
    let model = box.model()
    let (jpeg, jpegData) = try box.pending("IMG.jpg", seed: 10, origin: .photos)
    let (png, pngData) = try box.pending("web.png", seed: 11, type: .png)
    model.drop(images: [jpeg.image, png.image])
    #expect(model.cards.map(\.phase) == [.receiving, .receiving])
    #expect(model.cards.map(\.filename) == ["IMG.jpg", "web.png"])
    #expect(model.isProcessing)
    jpeg.arrive()
    await waitUntil { model.cards[0].isCompressed }
    #expect(model.cards[1].phase == .receiving)
    png.arrive()
    await waitUntil { !model.isProcessing }

    #expect(box.savedFiles == ["IMG.jpg", "web.jpg"])
    #expect(model.cards.map(\.origin) == [.photos, .otherApp])
    for (card, data) in zip(model.cards, [jpegData, pngData]) {
      let result = try #require(card.result)
      #expect(result.replacedOriginal)
      #expect(CompressCardStatus.destination(result, origin: card.origin) == "Saved to Received")
      model.restore(card.id)
      await waitUntil { model.cards.first { $0.id == card.id }?.phase == .restored }
      #expect(try Data(contentsOf: card.original) == data)
    }
    #expect(box.savedFiles == ["IMG.jpg", "web.png"])

    model.compressAgain(model.cards[1].id)
    await waitUntil { model.cards[1].isCompressed }
    #expect(box.savedFiles == ["IMG.jpg", "web.jpg"])
    #expect(box.temporaryFiles.isEmpty)
  }

  @Test("Compress from the clipboard: a copied file is compressed as a file")
  func clipboardFile() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let file = try box.photo("copied.jpg", seed: 30)
    let model = box.model()
    let pasteboard = box.pasteboard([.file(file)])
    await model.compress(from: pasteboard, temporaryDirectory: box.temporary)
    await waitUntil { !model.cards.isEmpty && !model.isProcessing }
    #expect(model.cards.map(\.origin) == [.file])
    #expect(model.cards.map(\.filename) == ["copied.jpg"])
    #expect(box.savedFiles.isEmpty)
    #expect(box.temporaryFiles.isEmpty)
  }

  @Test("Compress from the clipboard: image data is saved to the folder, JPEG before TIFF")
  func clipboardData() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let jpeg = try Data(contentsOf: box.photo("source.jpg", seed: 31))
    let pasteboard = box.pasteboard([
      .data([(.tiff, Data([9])), (.init("public.jpeg"), jpeg)])
    ])
    let model = box.model()
    await model.compress(from: pasteboard, temporaryDirectory: box.temporary)
    #expect(model.cards.map(\.origin) == [.otherApp])
    await waitUntil { !model.isProcessing }
    let saved = try #require(box.savedFiles.first)
    #expect(box.savedFiles.count == 1)
    #expect(saved.hasPrefix("pasted-") && saved.hasSuffix(".jpeg"))
    let card = try #require(model.cards.first)
    model.restore(card.id)
    await waitUntil { model.cards.first?.phase == .restored }
    #expect(try Data(contentsOf: box.received.appendingPathComponent(saved)) == jpeg)
    #expect(box.temporaryFiles.isEmpty)
  }

  @Test("Compress from the clipboard: a copy made in Photos is refused, preview file or data")
  func clipboardPhotos() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let preview = try box.photo("preview.jpg", seed: 32, width: 64, height: 48)
    let asset = (ImageDropReader.photosAsset, Data([1]))
    let boards = [
      box.pasteboard([
        .data([asset, (.fileURL, Data(preview.absoluteString.utf8))])
      ]),
      box.pasteboard([.data([asset, (.init("public.jpeg"), try Data(contentsOf: preview))])]),
    ]
    let model = box.model()
    for pasteboard in boards {
      #expect(ClipboardImageProbe.probe(pasteboard)?.isFromPhotos == true)
      await model.compress(from: pasteboard, temporaryDirectory: box.temporary)
      #expect(model.cards.isEmpty)
      #expect(!model.isWindowVisible)
    }
    #expect(box.savedFiles.isEmpty)
    #expect(box.temporaryFiles.isEmpty)
  }

  @Test("A taken name gets a number and nothing is overwritten; the folder is made when missing")
  func nameCollision() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    #expect(!FileManager.default.fileExists(atPath: box.received.path))
    let model = box.model()
    let (first, _) = try box.pending("IMG.jpg", seed: 12)
    first.arrive()
    model.drop(images: [first.image])
    await waitUntil { model.cards[0].isCompressed }
    let kept = try Data(contentsOf: box.received.appendingPathComponent("IMG.jpg"))
    let (second, _) = try box.pending("IMG.jpg", seed: 13)
    second.arrive()
    model.drop(images: [second.image])
    await waitUntil { model.cards.count == 2 && model.cards[0].isCompressed }
    #expect(box.savedFiles == ["IMG 2.jpg", "IMG.jpg"])
    #expect(try Data(contentsOf: box.received.appendingPathComponent("IMG.jpg")) == kept)
  }

  @Test("An image that never comes says so, beside the ones that did; Stop All drops the rest")
  func failures() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let model = box.model()
    let (good, _) = try box.pending("good.jpg", seed: 14)
    let (bad, _) = try box.pending("bad.jpg", seed: 15)
    let (slow, _) = try box.pending("slow.jpg", seed: 16)
    model.drop(images: [good.image, bad.image, slow.image])
    good.arrive()
    bad.image.settle(.failure(.notReceived))
    await waitUntil { model.cards[0].isCompressed && model.cards[1].phase == .notReceived }
    let status = CompressCardStatus(model.cards[1], retentionDays: 7, convertsToJPEG: [])
    #expect(status.kind == .failed && status.line == "Couldn’t get the image")
    #expect(
      !CompressCardActions.isEnabled(
        CompressCardActions.reveal, card: model.cards[1], status: status))
    #expect(
      CompressCardStatus(model.cards[2], retentionDays: 7, convertsToJPEG: []).line
        == "Getting image…")
    model.stopAll()
    #expect(model.cards.map(\.filename) == ["good.jpg", "bad.jpg"])
    #expect(model.totals.failed == 1 && !model.isProcessing)
    slow.arrive()
    #expect(box.savedFiles == ["good.jpg"])
  }

  @Test("Above the threshold they go to the batch window, saved, and are replaced there too")
  func batchHandOff() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    box.preferences.batchThreshold = 2
    box.preferences.changedFormat = .beside
    let model = box.model()
    var handed: [DroppedImage] = []
    model.openBatchWindow = { handed = $0 }
    let images = try (0..<4).map { try box.pending("\($0).png", seed: UInt64(20 + $0), type: .png).0 }
    model.drop(images: images.map(\.image))
    for image in images.prefix(3) { image.arrive() }
    images[3].image.settle(.failure(.notReceived))
    await waitUntil { !handed.isEmpty }
    #expect(model.cards.map(\.phase) == [.notReceived])
    #expect(model.batch?.count == 3)
    #expect(handed.allSatisfy { $0.origin == .otherApp })
    #expect(box.savedFiles == ["0.png", "1.png", "2.png"])

    let batch = box.batchModel()
    let local = try box.photo("local.png", seed: 30, type: .png)
    await batch.add(handed + [DroppedImage(url: local)])
    batch.start()
    await waitUntil { batch.phase == .finished }
    #expect(box.savedFiles == ["0.jpg", "1.jpg", "2.jpg"])
    // The file from disk follows the settings: its copy is beside it.
    #expect(FileManager.default.fileExists(atPath: local.path))

    batch.parameters.quality = CompressionQuality(40)
    batch.apply(toSelection: false)
    await waitUntil { !batch.isRedoing }
    #expect(box.savedFiles == ["0.jpg", "1.jpg", "2.jpg"])
    #expect(FileManager.default.fileExists(atPath: local.path))
    await batch.restoreReplacedOriginals()
    #expect(box.savedFiles == ["0.png", "1.png", "2.png"])
  }

  @Test("Dropped on the batch window they are saved and listed; a failure is counted")
  func batchWindowDrop() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let batch = box.batchModel()
    let (good, _) = try box.pending("good.jpg", seed: 31, origin: .photos)
    let (bad, _) = try box.pending("bad.jpg", seed: 32)
    let adding = Task { await batch.add(receiving: [good.image, bad.image]) }
    await waitUntil { batch.isAdding }
    good.arrive()
    bad.image.settle(.failure(.notReceived))
    await adding.value
    #expect(!batch.isAdding)
    #expect(batch.rows.map(\.name) == ["good.jpg"] && batch.rows.map(\.origin) == [.photos])
    #expect(batch.notReceived == 1)
    #expect(BatchStatusBar.notReceived(1) == "Couldn’t get the image")
    #expect(box.savedFiles == ["good.jpg"])
  }

  @Test("The folder setting: Downloads by default and without a folder, kept across launches")
  func folderSetting() throws {
    let suite = "image-intake-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = LocalCompressPreferences(defaults: defaults)
    #expect(preferences.received == .downloads)
    #expect(preferences.receivedFolder == OriginalDownloader.defaultFolder)
    preferences.received = .folder
    #expect(preferences.receivedFolder == OriginalDownloader.defaultFolder)
    let folder = URL(fileURLWithPath: "/tmp/Received", isDirectory: true)
    preferences.receivedChosenFolder = folder
    #expect(LocalCompressPreferences(defaults: defaults).receivedFolder == folder)
  }

  // MARK: Uploading

  @Test("A received image uploads from its temporary file, which a retry reuses; Photos loses its GPS")
  func upload() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let service = UploadStub()
    service.failsOnce = true
    let model = box.uploadModel(service)
    let (photo, data) = try box.pending("IMG.jpg", seed: 40, origin: .photos)
    model.drop(images: [photo.image])
    let id = try #require(model.cards.first?.id)
    #expect(model.cards[0].phase == .receiving)
    #expect(DropZoneCardStatus(card: model.cards[0]).listText == "Getting image…")
    #expect(service.uploads.isEmpty)
    photo.arrive()
    await waitUntil { if case .failed = model.cards[0].phase { true } else { false } }
    #expect(!model.cards[0].isNotReceived)
    #expect(!model.canShowOriginalInFinder(model.cards[0]))
    model.retry(id)
    await waitUntil { if case .done = model.cards[0].phase { true } else { false } }
    #expect(service.uploads.map(\.removesLocation) == [true, true])
    #expect(try Data(contentsOf: model.cards[0].fileURL) == data)
    #expect(box.savedFiles.isEmpty)

    let (web, _) = try box.pending("web.jpg", seed: 41)
    web.arrive()
    model.drop(images: [web.image])
    await waitUntil { service.uploads.count == 3 }
    #expect(service.uploads.last?.removesLocation == false)
  }

  @Test("A failed promise cannot be retried; ⇧ holds a received image for review, sent once ready")
  func uploadFailureAndReview() async throws {
    let box = try IntakeBox()
    defer { box.remove() }
    let service = UploadStub()
    let model = box.uploadModel(service)
    let (bad, _) = try box.pending("bad.jpg", seed: 42)
    model.drop(images: [bad.image])
    bad.image.settle(.failure(.notReceived))
    await waitUntil { model.cards[0].isNotReceived }
    #expect(DropZoneCardStatus(card: model.cards[0]).listText == "Couldn’t get the image")
    model.retry(model.cards[0].id)
    #expect(model.cards[0].isNotReceived)
    #expect(DropZoneModel.canRemove(model.cards[0]))

    let (photo, _) = try box.pending("IMG.jpg", seed: 43, origin: .photos)
    model.drop(images: [photo.image], modifiers: .shift)
    #expect(model.isReviewing)
    // Sent on before it is even here.
    model.uploadReviewed()
    photo.arrive()
    await waitUntil { if case .done = model.cards[0].phase { true } else { false } }
    #expect(service.uploads.map(\.removesLocation) == [true])
  }

  // MARK: Helpers

  private func host(_ view: some View) -> NSView {
    let hosting = NSHostingView(rootView: view)
    hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    hosting.layoutSubtreeIfNeeded()
    return hosting
  }

  private func targets(in view: NSView) -> [ImageDropTargetView] {
    view.subviews.flatMap { [$0 as? ImageDropTargetView].compactMap { $0 } + targets(in: $0) }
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

/// A promise kept by the test: each file's bytes, or nil for an error.
private final class FakePromise: FilePromise {
  struct Failure: Error {}

  let fileTypes: [String]
  private let files: [(name: String, data: Data?)]
  private let names: [String]?
  private let folder: String?
  private let held: Bool
  private(set) var fileNames: [String] = []
  private var deliveries: [() -> Void] = []

  init(
    _ files: [(String, Data?)], types: [String] = ["public.jpeg"], names: [String]? = nil,
    folder: String? = nil, held: Bool = false
  ) {
    self.files = files.map { (name: $0.0, data: $0.1) }
    self.fileTypes = types
    self.names = names
    self.folder = folder
    self.held = held
  }

  func receivePromisedFiles(
    atDestination destinationDir: URL, options: [AnyHashable: Any],
    operationQueue: OperationQueue, reader: @escaping (URL, (any Error)?) -> Void
  ) {
    fileNames = names ?? folder.map { [$0] } ?? files.map(\.name)
    let files = self.files
    if let folder {
      deliveries = [
        {
          operationQueue.addOperation {
            let bundle = destinationDir.appendingPathComponent(folder)
            try? FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            for file in files {
              try? file.data?.write(to: destinationDir.appendingPathComponent(file.name))
            }
            reader(bundle, nil)
          }
        }
      ]
    } else {
      deliveries = files.map { file in
        {
          operationQueue.addOperation {
            let url = destinationDir.appendingPathComponent(file.name)
            try? file.data?.write(to: url)
            reader(url, file.data == nil ? Failure() : nil)
          }
        }
      }
    }
    if !held { deliver() }
  }

  func deliver() { for delivery in deliveries { delivery() } }
}

private final class PromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String)
    -> String
  { "a.png" }

  func filePromiseProvider(
    _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
    completionHandler: @escaping ((any Error)?) -> Void
  ) { completionHandler(nil) }
}

private final class PromisePasteboard: DragPasteboardReading, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  private var drag = DraggedImages()
  private var tally = 0

  var reads: Int { lock.withLock { tally } }
  var changeCount: Int { lock.withLock { count } }
  func fileURLs() -> [URL] { [] }
  func draggedImages() -> DraggedImages {
    lock.withLock {
      tally += 1
      return drag
    }
  }
  func advance(_ drag: DraggedImages) {
    lock.withLock {
      count += 1
      self.drag = drag
    }
  }
}

private final class DragInfo: NSObject, NSDraggingInfo {
  let draggingPasteboard: NSPasteboard
  var draggingSourceOperationMask: NSDragOperation = .every
  init(_ pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }

  var draggingDestinationWindow: NSWindow? { nil }
  var draggingLocation: NSPoint { .zero }
  var draggedImageLocation: NSPoint { .zero }
  var draggedImage: NSImage? { nil }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 1 }
  var draggingFormation: NSDraggingFormation = .default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}

private final class UploadStub: DropZoneService, @unchecked Sendable {
  private let lock = NSLock()
  private var sent: [PreparedDrop] = []
  var failsOnce = false

  var uploads: [PreparedDrop] { lock.withLock { sent } }
  func projects() throws -> [Project] { [] }
  func prepare(_ fileURL: URL, projectSlug: String?) async throws -> PreparedDrop {
    PreparedDrop(fileURL: fileURL, projectSlug: projectSlug)
  }
  func upload(_ prepared: PreparedDrop, useOriginal: Bool) async throws -> UploadOutcome {
    let fails = lock.withLock {
      sent.append(prepared)
      defer { failsOnce = false }
      return failsOnce
    }
    if fails { throw URLError(.timedOut) }
    let name = prepared.fileURL.lastPathComponent
    return UploadOutcome(
      sha256: Hashing.sha256(of: try Data(contentsOf: prepared.fileURL)), key: name,
      url: "https://img.example.com/\(name)", mime: "image/jpeg", originalFilename: name,
      byteSize: 1, width: 1, height: 1, uploadedAt: "2026-08-22T00:00:00Z", deduplicated: false,
      dryRun: false)
  }
  func moveAsset(sha256: String, fromProject: String?, toProject: String?, confirmed: Bool)
    async throws
  {}
}

/// An image on its way, and the file that will settle it.
private struct Arrival {
  let image: PendingImage
  let file: URL
  func arrive() { image.settle(.success(file)) }
}

/// A temporary folder with the received images' folder, the backups and the
/// temporary files in it.
@MainActor
private final class IntakeBox {
  enum Item {
    case photo(type: String, preview: URL)
    case promise(String)
    case file(URL)
    case data([(NSPasteboard.PasteboardType, Data)])
  }

  let root: URL
  let images: URL
  let received: URL
  let temporary: URL
  let preferences: LocalCompressPreferences
  private let suite = "image-intake-\(UUID().uuidString)"
  private var pasteboards: [NSPasteboard] = []
  private var arrivals: [URL] = []

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-image-intake-\(UUID().uuidString)", isDirectory: true)
    images = root.appendingPathComponent("images", isDirectory: true)
    received = root.appendingPathComponent("Received", isDirectory: true)
    temporary = root.appendingPathComponent("tmp", isDirectory: true)
    for folder in [images, temporary] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    preferences = LocalCompressPreferences(defaults: UserDefaults(suiteName: suite)!)
    preferences.receivedChosenFolder = received
    preferences.received = .folder
  }

  func remove() {
    for pasteboard in pasteboards { pasteboard.releaseGlobally() }
    UserDefaults.standard.removePersistentDomain(forName: suite)
    for folder in [root] + arrivals { try? FileManager.default.removeItem(at: folder) }
  }

  var savedFiles: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: received.path)) ?? []).sorted()
  }

  var temporaryFiles: [URL] {
    (FileManager.default.enumerator(at: temporary, includingPropertiesForKeys: nil)?.allObjects
      as? [URL] ?? []).filter { !$0.hasDirectoryPath }
  }

  private var compressor: LocalCompressor {
    LocalCompressor(
      store: LocalBackupStore(root: root.appendingPathComponent("Originals", isDirectory: true))
    ) { try FileManager.default.removeItem(at: $0) }
  }

  func model() -> CompressZoneModel {
    CompressZoneModel(preferences: preferences, compressor: compressor)
  }

  func batchModel() -> BatchCompressModel {
    let preferences = self.preferences
    let model = BatchCompressModel(compressor: compressor, defaults: { preferences.settings })
    model.receivedFolder = { preferences.receivedFolder }
    return model
  }

  func uploadModel(_ service: UploadStub) -> DropZoneModel {
    let model = DropZoneModel(
      service: service,
      thumbnails: ThumbnailCache(
        cacheDirectory: root.appendingPathComponent("thumbnails", isDirectory: true),
        fetcher: { _ in throw URLError(.unsupportedURL) }))
    model.urlCopier = { _ in }
    return model
  }

  func pasteboard(_ items: [Item]) -> NSPasteboard {
    let pasteboard = NSPasteboard(name: .init("pinax-image-intake-\(UUID().uuidString)"))
    pasteboards.append(pasteboard)
    pasteboard.clearContents()
    let promised = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")
    pasteboard.writeObjects(
      items.map { item in
        let entry = NSPasteboardItem()
        switch item {
        case .photo(let type, let preview):
          entry.setData(Data(), forType: ImageDropReader.photosAsset)
          entry.setString(type, forType: promised)
          entry.setString(preview.absoluteString, forType: .fileURL)
        case .promise(let type): entry.setString(type, forType: promised)
        case .file(let url): entry.setString(url.absoluteString, forType: .fileURL)
        case .data(let values): for (type, data) in values { entry.setData(data, forType: type) }
        }
        return entry
      })
    return pasteboard
  }

  func drop(_ pasteboard: NSPasteboard, _ promises: [FakePromise]) -> ImageDrop? {
    ImageDropReader.read(pasteboard, temporaryDirectory: temporary) { _ in promises }
  }

  func read(_ pasteboard: NSPasteboard, _ promises: [FakePromise]) -> [PendingImage] {
    guard case .images(let images)? = drop(pasteboard, promises) else { return [] }
    return images
  }

  /// An image another app has yet to hand over, with its bytes.
  func pending(
    _ name: String, seed: UInt64, type: UTType = .jpeg, origin: ImageOrigin = .otherApp
  ) throws -> (Arrival, Data) {
    // Under the real temporary folder, as a drop writes them there.
    let file = try ImageIntakeFolder.make(in: FileManager.default.temporaryDirectory)
      .appendingPathComponent(name)
    arrivals.append(file.deletingLastPathComponent())
    try FileManager.default.moveItem(at: photo("\(seed).image", seed: seed, type: type), to: file)
    return (
      Arrival(image: PendingImage(name: name, origin: origin), file: file),
      try Data(contentsOf: file)
    )
  }

  /// A noisy photo at the highest quality, which always shrinks.
  func photo(
    _ name: String, seed: UInt64, type: UTType = .jpeg, width: Int = 600, height: Int = 450
  ) throws -> URL {
    let url = images.appendingPathComponent(name)
    var state = seed &* 6_364_136_223_846_793_005 &+ 1
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for index in 0..<width * height {
      for channel in 0..<3 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let base = (index % width * 200) / width + channel * 10
        pixels[index * 4 + channel] = UInt8(base) &+ UInt8(truncatingIfNeeded: state >> 60)
      }
    }
    let context = try #require(
      CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let destination = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      destination, try #require(context.makeImage()),
      [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return url
  }
}

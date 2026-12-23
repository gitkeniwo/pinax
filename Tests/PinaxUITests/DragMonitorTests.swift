import AppKit
import Foundation
import Testing

@testable import PinaxUI

@MainActor
@Suite struct DragMonitorTests {
  @Test("An unchanged changeCount reads the pasteboard at most once per drag")
  func changeCountGate() async throws {
    let pasteboard = FakeDragPasteboard()
    let samples = SampleBox()
    let monitor = DragMonitor(
      pasteboard: pasteboard,
      onSample: { urls, _ in samples.append(urls.fileURLs) },
      onDragEnded: {}
    )
    monitor.baselinePasteboard()

    pasteboard.advance(dropping: [URL(fileURLWithPath: "/tmp/a.png")])
    for _ in 0..<10 {
      monitor.dragEventOccurred()
    }
    await waitUntil { samples.values.count >= 1 }

    #expect(pasteboard.readCount == 1)
    #expect(samples.values.first == [URL(fileURLWithPath: "/tmp/a.png")])

    // Drag events for the same session keep arriving: still one read.
    for _ in 0..<10 {
      monitor.dragEventOccurred()
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(pasteboard.readCount == 1)
  }

  @Test("A new drag session re-reads; a non-file drag samples empty")
  func newSessionsReread() async throws {
    let pasteboard = FakeDragPasteboard()
    let samples = SampleBox()
    let monitor = DragMonitor(
      pasteboard: pasteboard,
      onSample: { urls, _ in samples.append(urls.fileURLs) },
      onDragEnded: {}
    )
    monitor.baselinePasteboard()

    pasteboard.advance(dropping: [URL(fileURLWithPath: "/tmp/a.png")])
    monitor.dragEventOccurred()
    await waitUntil { samples.values.count >= 1 }

    pasteboard.advance(dropping: [])
    monitor.dragEventOccurred()
    await waitUntil { samples.values.count == 2 }
    #expect(samples.values.last?.isEmpty == true)
    #expect(pasteboard.readCount == 2)
  }

  @Test("A slow read never queues a second one behind it")
  func inFlightGuard() async throws {
    let pasteboard = FakeDragPasteboard()
    pasteboard.readDelay = 0.15
    let samples = SampleBox()
    let monitor = DragMonitor(
      pasteboard: pasteboard,
      onSample: { urls, _ in samples.append(urls.fileURLs) },
      onDragEnded: {}
    )
    monitor.baselinePasteboard()

    pasteboard.advance(dropping: [URL(fileURLWithPath: "/tmp/slow.png")])
    monitor.dragEventOccurred()
    try await Task.sleep(nanoseconds: 40_000_000)
    // 60 events/second arrive while the slow read is still in flight.
    for _ in 0..<5 {
      monitor.dragEventOccurred()
    }
    try await Task.sleep(nanoseconds: 40_000_000)
    #expect(pasteboard.readCount == 1)

    await waitUntil { samples.values.count >= 1 }
    // The queued events after completion see an unchanged count: no re-read.
    try await Task.sleep(nanoseconds: 50_000_000)
    #expect(pasteboard.readCount == 1)
  }

  @Test("A drag that predates the monitor never shows the zone")
  func baselineSwallowsStaleDrag() async throws {
    let pasteboard = FakeDragPasteboard()
    pasteboard.advance(dropping: [URL(fileURLWithPath: "/tmp/stale.png")])
    let samples = SampleBox()
    let monitor = DragMonitor(
      pasteboard: pasteboard,
      onSample: { urls, _ in samples.append(urls.fileURLs) },
      onDragEnded: {}
    )
    monitor.baselinePasteboard()

    for _ in 0..<5 {
      monitor.dragEventOccurred()
    }
    try await Task.sleep(nanoseconds: 150_000_000)
    #expect(samples.values.isEmpty)
    #expect(pasteboard.readCount == 0)
  }

  @Test("Mouse up reports the drag as ended")
  func mouseUpEndsDrag() async throws {
    let ended = CounterBox()
    let monitor = DragMonitor(
      pasteboard: FakeDragPasteboard(),
      onSample: { _, _ in },
      onDragEnded: { ended.increment() }
    )
    monitor.mouseUpOccurred()
    #expect(ended.value == 1)
  }

  @Test("Within one drag session every event re-samples the flags without a new pasteboard read")
  func sameSessionFlagsResampling() async throws {
    let pasteboard = FakeDragPasteboard()
    let samples = FlaggedSampleBox()
    let monitor = DragMonitor(
      pasteboard: pasteboard,
      onSample: { samples.append(($0.fileURLs, $1)) },
      onDragEnded: {}
    )
    monitor.baselinePasteboard()
    pasteboard.advance(dropping: [URL(fileURLWithPath: "/tmp/a.png")])

    monitor.dragEventOccurred(flags: [])
    await waitUntil { samples.values.count >= 1 }

    // Same session, pasteboard untouched: each event samples with the flags
    // held *now* (a mid-drag modifier press must reach the model), and none of them reads the pasteboard again. Real drag events
    // arrive ~16 ms apart, which is what lets each detached gate check finish
    // before the next; the sleeps reproduce that cadence instead of firing
    // events back-to-back into the in-flight guard.
    monitor.dragEventOccurred(flags: .option)
    try await Task.sleep(nanoseconds: 40_000_000)
    monitor.dragEventOccurred(flags: .option)
    try await Task.sleep(nanoseconds: 40_000_000)
    monitor.dragEventOccurred(flags: [])
    await waitUntil { samples.values.count >= 4 }
    let flagHistory = samples.values.map { $0.1 }
    #expect(flagHistory.suffix(3) == [.option, .option, []])
    #expect(samples.values.allSatisfy { $0.0 == [URL(fileURLWithPath: "/tmp/a.png")] })
    #expect(pasteboard.readCount == 1)

    // The session ends; a later mouse drag with an untouched pasteboard must
    // not resurrect this session's sample.
    monitor.mouseUpOccurred()
    monitor.dragEventOccurred(flags: .option)
    try await Task.sleep(nanoseconds: 150_000_000)
    #expect(samples.values.count == 4)
    #expect(pasteboard.readCount == 1)
  }

  /// No pasteboard access on the main thread is a property of *threads*, not call counts: both the
  /// gate (`changeCount`) and the read (`fileURLs`) are XPC round trips, and
  /// either one on the main thread during a drag can freeze the app for
  /// 30 seconds. The only sanctioned main-thread pasteboard access is the
  /// one-time baseline at startup.
  @Test("The pasteboard gate itself runs off the main thread")
  func gateRunsOffMainThread() async throws {
    let pasteboard = FakeDragPasteboard()
    let samples = SampleBox()
    let monitor = DragMonitor(
      pasteboard: pasteboard,
      onSample: { urls, _ in samples.append(urls.fileURLs) },
      onDragEnded: {}
    )
    monitor.baselinePasteboard()

    pasteboard.advance(dropping: [URL(fileURLWithPath: "/tmp/a.png")])
    for _ in 0..<10 {
      monitor.dragEventOccurred()
    }
    await waitUntil { samples.values.count >= 1 }
    // Let any trailing bail-out tasks finish before tallying threads.
    try await Task.sleep(nanoseconds: 100_000_000)

    let tally = pasteboard.threadTally()
    #expect(tally.changeCountMain == 1)
    #expect(tally.changeCountBackground >= 1)
    #expect(tally.fileURLsMain == 0)
    #expect(tally.fileURLsBackground >= 1)
  }

  @Test("SystemDragPasteboard matches ImageDropReader without fulfilling promises")
  func systemDragPasteboardParity() throws {
    let name = NSPasteboard.Name("pinax-drag-parity-\(UUID().uuidString)")
    let nspb = NSPasteboard(name: name)
    defer { nspb.releaseGlobally() }
    let reader = SystemDragPasteboard(name: name)

    let initialCount = reader.changeCount
    #expect(reader.changeCount == initialCount)
    #expect(reader.fileURLs().isEmpty)
    #expect(reader.draggedImages().isEmpty)

    let fileA = URL(fileURLWithPath: "/tmp/pinax-a space.png")
    let fileB = URL(fileURLWithPath: "/tmp/pinax-b.jpg")
    nspb.clearContents()
    nspb.writeObjects([fileA as NSURL, fileB as NSURL])
    let filesCount = changeCount(of: reader, after: initialCount)
    #expect(filesCount > initialCount)
    #expect(reader.changeCount == filesCount)
    #expect(reader.fileURLs() == [fileA, fileB])
    #expect(reader.draggedImages() == ImageDropReader.draggedImages(on: nspb))

    // Photos image: promise wins alongside preview file URL.
    nspb.clearContents()
    let photo = NSPasteboardItem()
    photo.setData(Data(), forType: ImageDropReader.photosAsset)
    photo.setString("public.jpeg", forType: ImageDropReader.promisedType)
    photo.setString(fileA.absoluteString, forType: .fileURL)
    nspb.writeObjects([photo])
    let photoCount = changeCount(of: reader, after: filesCount)
    #expect(photoCount > filesCount)
    #expect(
      reader.draggedImages()
        == DraggedImages(fileURLs: [fileA], promisedImages: 1, isFromPhotos: true))
    #expect(reader.draggedImages() == ImageDropReader.draggedImages(on: nspb))

    // Photos video: asset marker without image promise yields empty.
    nspb.clearContents()
    let video = NSPasteboardItem()
    video.setData(Data(), forType: ImageDropReader.photosAsset)
    video.setString("com.apple.quicktime-movie", forType: ImageDropReader.promisedType)
    video.setString(fileA.absoluteString, forType: .fileURL)
    nspb.writeObjects([video])
    let videoCount = changeCount(of: reader, after: photoCount)
    #expect(videoCount > photoCount)
    #expect(reader.draggedImages().isEmpty)
    #expect(reader.draggedImages() == ImageDropReader.draggedImages(on: nspb))

    // Real NSFilePromiseProvider: reads type without asking for promised bytes.
    let delegate = UnfulfilledPromiseDelegate()
    nspb.clearContents()
    nspb.writeObjects([NSFilePromiseProvider(fileType: "public.png", delegate: delegate)])
    let providerCount = changeCount(of: reader, after: videoCount)
    #expect(providerCount > videoCount)
    #expect(reader.draggedImages() == ImageDropReader.draggedImages(on: nspb))
    #expect(reader.draggedImages().promisedImages == 1)
    #expect(delegate.writeCount == 0)

    // Property-list promise metadata fallback.
    nspb.clearContents()
    let plistPromise = NSPasteboardItem()
    plistPromise.setPropertyList(
      ["public.jpeg"], forType: .init("com.apple.NSFilePromiseItemMetaData"))
    nspb.writeObjects([plistPromise])
    let plistCount = changeCount(of: reader, after: providerCount)
    #expect(plistCount > providerCount)
    #expect(reader.draggedImages() == ImageDropReader.draggedImages(on: nspb))
    #expect(reader.draggedImages().promisedImages == 1)

    // Non-file URLs yield empty.
    nspb.clearContents()
    nspb.writeObjects([NSURL(string: "https://example.com/a.jpg")!])
    let webCount = changeCount(of: reader, after: plistCount)
    #expect(webCount > plistCount)
    #expect(reader.fileURLs().isEmpty)
    #expect(reader.draggedImages().isEmpty)
    #expect(reader.draggedImages() == ImageDropReader.draggedImages(on: nspb))

    // Clearing advances changeCount and empties results.
    nspb.clearContents()
    #expect(changeCount(of: reader, after: webCount) > webCount)
    #expect(reader.fileURLs().isEmpty)
    #expect(reader.draggedImages().isEmpty)
  }

  @Test("SystemDragPasteboard survives concurrent background reads and main-thread mutations")
  func systemDragPasteboardConcurrentAccessIsThreadSafe() {
    let name = NSPasteboard.Name("pinax-drag-stress-\(UUID().uuidString)")
    let nspb = NSPasteboard(name: name)
    defer { nspb.releaseGlobally() }
    let reader = SystemDragPasteboard(name: name)
    let delegate = UnfulfilledPromiseDelegate()
    let state = StressState()

    let group = DispatchGroup()
    let queue = DispatchQueue(label: "pinax.drag-pasteboard.stress", attributes: .concurrent)

    for _ in 0..<4 {
      group.enter()
      queue.async {
        var lastCount = reader.changeCount
        var reads = 0
        var mainViolations = 0
        var monoViolations = 0
        while !state.shouldStop {
          autoreleasepool {
            if Thread.isMainThread { mainViolations += 1 }
            let current = reader.changeCount
            if current < lastCount { monoViolations += 1 }
            lastCount = current
            _ = reader.draggedImages()
            _ = reader.fileURLs()
            reads += 1
          }
        }
        state.record(
          reads: reads, mainThreadViolations: mainViolations,
          monotonicityViolations: monoViolations)
        group.leave()
      }
    }

    for i in 0..<1000 {
      autoreleasepool {
        switch i % 4 {
        case 0:
          nspb.clearContents()
          let items = (0..<(1 + i % 4)).map { j -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setString("file:///tmp/f\(i)-\(j).png", forType: .fileURL)
            item.setString("public.jpeg", forType: ImageDropReader.promisedType)
            return item
          }
          nspb.writeObjects(items)
        case 1:
          nspb.clearContents()
          nspb.writeObjects([NSFilePromiseProvider(fileType: "public.png", delegate: delegate)])
        case 2:
          _ = nspb.changeCount
          _ = nspb.pasteboardItems?.map(\.types)
          _ = nspb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        default:
          nspb.clearContents()
        }
      }
    }

    state.stop()
    group.wait()

    let summary = state.summary()
    #expect(summary.totalBackgroundReads > 0)
    #expect(summary.mainThreadViolations == 0)
    #expect(summary.monotonicityViolations == 0)
    #expect(delegate.writeCount == 0)
  }

  /// The reader can learn of a write a moment after the call that made it has
  /// returned, so reads the count until it passes `previous` or a deadline does.
  private func changeCount(of reader: SystemDragPasteboard, after previous: Int) -> Int {
    let deadline = Date().addingTimeInterval(2)
    var count = reader.changeCount
    while count <= previous, Date() < deadline {
      count = reader.changeCount
    }
    return count
  }

  private func waitUntil(_ condition: @escaping () -> Bool) async {
    for _ in 0..<200 {
      if condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}

private final class FakeDragPasteboard: DragPasteboardReading, @unchecked Sendable {
  struct ThreadTally {
    let changeCountMain: Int
    let changeCountBackground: Int
    let fileURLsMain: Int
    let fileURLsBackground: Int
  }

  private let lock = NSLock()
  private var count = 0
  private var urls: [URL] = []
  private var delay: TimeInterval = 0
  private var fileURLsReads = 0
  private var changeCountMain = 0
  private var changeCountBackground = 0
  private var fileURLsMain = 0
  private var fileURLsBackground = 0

  var readCount: Int {
    lock.withLock { fileURLsReads }
  }

  var changeCount: Int {
    lock.withLock {
      if Thread.isMainThread {
        changeCountMain += 1
      } else {
        changeCountBackground += 1
      }
      return count
    }
  }

  var readDelay: TimeInterval {
    get { lock.withLock { delay } }
    set { lock.withLock { delay = newValue } }
  }

  func advance(dropping urls: [URL]) {
    lock.withLock {
      count += 1
      self.urls = urls
    }
  }

  func fileURLs() -> [URL] {
    let captured = lock.withLock { () -> ([URL], TimeInterval) in
      if Thread.isMainThread {
        fileURLsMain += 1
      } else {
        fileURLsBackground += 1
      }
      fileURLsReads += 1
      return (urls, delay)
    }
    if captured.1 > 0 {
      Thread.sleep(forTimeInterval: captured.1)
    }
    return captured.0
  }

  func threadTally() -> ThreadTally {
    lock.withLock {
      ThreadTally(
        changeCountMain: changeCountMain,
        changeCountBackground: changeCountBackground,
        fileURLsMain: fileURLsMain,
        fileURLsBackground: fileURLsBackground
      )
    }
  }
}

private final class SampleBox: @unchecked Sendable {
  private let lock = NSLock()
  private var backing: [[URL]] = []

  var values: [[URL]] {
    lock.withLock { backing }
  }

  func append(_ value: [URL]) {
    lock.withLock { backing.append(value) }
  }
}

private final class FlaggedSampleBox: @unchecked Sendable {
  private let lock = NSLock()
  private var backing: [([URL], NSEvent.ModifierFlags)] = []

  var values: [([URL], NSEvent.ModifierFlags)] {
    lock.withLock { backing }
  }

  func append(_ value: ([URL], NSEvent.ModifierFlags)) {
    lock.withLock { backing.append(value) }
  }
}

private final class CounterBox: @unchecked Sendable {
  private let lock = NSLock()
  private var backing = 0

  var value: Int {
    lock.withLock { backing }
  }

  func increment() {
    lock.withLock { backing += 1 }
  }
}

private final class StressState: @unchecked Sendable {
  struct Summary {
    let totalBackgroundReads: Int
    let mainThreadViolations: Int
    let monotonicityViolations: Int
  }

  private let lock = NSLock()
  private var stopped = false
  private var totalBackgroundReads = 0
  private var mainThreadViolations = 0
  private var monotonicityViolations = 0

  var shouldStop: Bool {
    lock.withLock { stopped }
  }

  func stop() {
    lock.withLock { stopped = true }
  }

  func record(reads: Int, mainThreadViolations: Int, monotonicityViolations: Int) {
    lock.withLock {
      totalBackgroundReads += reads
      self.mainThreadViolations += mainThreadViolations
      self.monotonicityViolations += monotonicityViolations
    }
  }

  func summary() -> Summary {
    lock.withLock {
      Summary(
        totalBackgroundReads: totalBackgroundReads,
        mainThreadViolations: mainThreadViolations,
        monotonicityViolations: monotonicityViolations)
    }
  }
}

private final class UnfulfilledPromiseDelegate: NSObject, NSFilePromiseProviderDelegate,
  @unchecked Sendable
{
  private let lock = NSLock()
  private var count = 0

  var writeCount: Int {
    lock.withLock { count }
  }

  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String)
    -> String
  { "a.png" }

  func filePromiseProvider(
    _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
    completionHandler: @escaping ((any Error)?) -> Void
  ) {
    lock.withLock { count += 1 }
    completionHandler(nil)
  }
}

import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import PinaxUI

@Suite("BatchThumbnails bounded decode & cancellation")
@MainActor
struct BatchThumbnailsTests {
  private func waitUntil(_ condition: @MainActor () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if await condition() { return true }
      try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return await condition()
  }

  @Test("Decodes are bounded to 4 concurrent operations via ThumbnailDecodePool")
  func boundedDecodeConcurrency() async throws {
    let gate = BatchDecodeGate()
    let counter = DecodeCounter()
    let thumbnails = BatchThumbnails(
      decodeConcurrency: BatchThumbnails.defaultDecodeConcurrency,
      beforeDecode: gate.pass,
      decode: { _, pixels in
        counter.increment()
        return makeSolidCGImage(size: pixels)
      })
    #expect(BatchThumbnails.defaultDecodeConcurrency == 4)
    #expect(thumbnails.decodePool.limit == 4)

    let urls = (1...10).map { URL(fileURLWithPath: "/tmp/batch-bound-\($0).jpg") }
    gate.close()

    let tasks = urls.map { url in
      Task { await thumbnails.load(url, size: .row) }
    }

    let settled = await waitUntil {
      let running = await thumbnails.decodePool.running
      let queued = await thumbnails.decodePool.queued
      return running == 4 && queued == 6
    }
    #expect(settled)
    #expect(gate.entered == 4)
    #expect(gate.peak == 4)
    #expect(thumbnails.inFlightRequestCount == 10)

    gate.open()
    for (url, task) in zip(urls, tasks) {
      let image = await task.value
      #expect(image != nil)
      #expect(thumbnails.cached(url, size: .row) != nil)
    }
    #expect(gate.peak == 4)
    #expect(gate.entered == 10)
    #expect(counter.count == 10)
    #expect(thumbnails.inFlightRequestCount == 0)
  }

  @Test("Cancelling queued tasks prevents their decode from running and drops in-flight tracking")
  func cancellationSkipsQueuedDecodes() async throws {
    let gate = BatchDecodeGate()
    let counter = DecodeCounter()
    let thumbnails = BatchThumbnails(
      decodeConcurrency: 4,
      beforeDecode: gate.pass,
      decode: { _, pixels in
        counter.increment()
        return makeSolidCGImage(size: pixels)
      })

    let urls = (1...8).map { URL(fileURLWithPath: "/tmp/batch-cancel-\($0).jpg") }
    gate.close()

    let activeTasks = urls.prefix(4).map { url in
      Task { await thumbnails.load(url, size: .cell) }
    }
    #expect(await waitUntil { gate.entered == 4 })

    let queuedTasks = urls.dropFirst(4).map { url in
      Task { await thumbnails.load(url, size: .cell) }
    }
    #expect(await waitUntil { await thumbnails.decodePool.queued == 4 })
    #expect(thumbnails.inFlightRequestCount == 8)

    // Cancel two of the queued tasks before a decode slot opens.
    queuedTasks[0].cancel()
    queuedTasks[1].cancel()

    #expect(await waitUntil { await thumbnails.decodePool.queued == 2 })
    #expect(thumbnails.inFlightRequestCount == 6)
    #expect(await queuedTasks[0].value == nil)
    #expect(await queuedTasks[1].value == nil)

    gate.open()

    for task in activeTasks {
      #expect(await task.value != nil)
    }
    #expect(await queuedTasks[2].value != nil)
    #expect(await queuedTasks[3].value != nil)

    #expect(counter.count == 6)
    #expect(thumbnails.cached(urls[4], size: .cell) == nil)
    #expect(thumbnails.cached(urls[5], size: .cell) == nil)
    #expect(thumbnails.cached(urls[6], size: .cell) != nil)
    #expect(thumbnails.cached(urls[7], size: .cell) != nil)
    #expect(thumbnails.inFlightRequestCount == 0)

    // Pre-cancelled caller returns nil immediately without queuing a decode.
    let preCancelled = Task { () -> NSImage? in
      withUnsafeCurrentTask { $0?.cancel() }
      return await thumbnails.load(URL(fileURLWithPath: "/tmp/batch-precancel.jpg"), size: .row)
    }
    #expect(await preCancelled.value == nil)
    #expect(counter.count == 6)
    #expect(thumbnails.inFlightRequestCount == 0)
  }

  @Test("Duplicate (URL, Size) requests coalesce and survive cancelling a single waiter")
  func coalescingAndPartialCancellation() async throws {
    let gate = BatchDecodeGate()
    let counter = DecodeCounter()
    let thumbnails = BatchThumbnails(
      decodeConcurrency: 4,
      beforeDecode: gate.pass,
      decode: { _, pixels in
        counter.increment(for: pixels)
        return makeSolidCGImage(size: pixels)
      })

    let url = URL(fileURLWithPath: "/tmp/batch-coalesce.jpg")
    gate.close()

    let cellWaiterA = Task { await thumbnails.load(url, size: .cell) }
    let cellWaiterB = Task { await thumbnails.load(url, size: .cell) }
    let rowWaiter = Task { await thumbnails.load(url, size: .row) }

    #expect(await waitUntil { gate.entered == 2 })
    #expect(thumbnails.inFlightRequestCount == 2)

    // Cancelling one waiter leaves the shared cell decode running for waiter B.
    cellWaiterA.cancel()
    #expect(await cellWaiterA.value == nil)
    #expect(thumbnails.inFlightRequestCount == 2)

    gate.open()

    let cellImage = try #require(await cellWaiterB.value)
    let rowImage = try #require(await rowWaiter.value)
    #expect(cellImage.size == NSSize(width: 160, height: 160))
    #expect(rowImage.size == NSSize(width: 24, height: 24))
    #expect(counter.count == 2)
    #expect(counter.count(for: BatchThumbnails.Size.cell.pixels) == 1)
    #expect(counter.count(for: BatchThumbnails.Size.row.pixels) == 1)
    #expect(thumbnails.inFlightRequestCount == 0)
  }

  @Test("Real ImageIO decode loads and caches row (48 px) and cell (320 px) thumbnails")
  func realImageIODecodeAndCache() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-batch-thumbs-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let file = directory.appendingPathComponent("photo.jpg")
    let jpeg = try #require(makeJPEGData(width: 640, height: 480))
    try jpeg.write(to: file)

    let thumbnails = BatchThumbnails()
    let row = try #require(await thumbnails.load(file, size: .row))
    let cell = try #require(await thumbnails.load(file, size: .cell))

    // The loader always decodes at 48 / 320 px and labels the image at half
    // that in points. Check the decoder's pixels and the point size directly:
    // NSImage representations re-report pixel sizes per screen scale.
    let rowPixels = try #require(BatchThumbnails.thumbnail(file, pixels: BatchThumbnails.Size.row.pixels))
    let cellPixels = try #require(BatchThumbnails.thumbnail(file, pixels: BatchThumbnails.Size.cell.pixels))
    #expect(max(rowPixels.width, rowPixels.height) == 48)
    #expect(max(cellPixels.width, cellPixels.height) == 320)
    #expect(row.size == NSSize(width: 24, height: 18))
    #expect(cell.size == NSSize(width: 160, height: 120))
    #expect(thumbnails.cached(file, size: .row) === row)
    #expect(thumbnails.cached(file, size: .cell) === cell)
  }
}

private func makeSolidCGImage(size: Int) -> CGImage? {
  CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
  )?.makeImage()
}

private final class BatchDecodeGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var closed = false
  private var active = 0
  private var enteredCount = 0
  private var peakCount = 0

  var entered: Int { condition.withLock { enteredCount } }
  var peak: Int { condition.withLock { peakCount } }

  func close() { condition.withLock { closed = true } }

  func open() {
    condition.withLock {
      closed = false
      condition.broadcast()
    }
  }

  var pass: @Sendable () -> Void {
    { [self] in
      condition.withLock {
        enteredCount += 1
        active += 1
        peakCount = max(peakCount, active)
        while closed { condition.wait() }
        active -= 1
      }
    }
  }
}

private final class DecodeCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var total = 0
  private var byPixels: [Int: Int] = [:]

  var count: Int { lock.withLock { total } }

  func count(for pixels: Int) -> Int {
    lock.withLock { byPixels[pixels] ?? 0 }
  }

  func increment(for pixels: Int = 0) {
    lock.withLock {
      total += 1
      byPixels[pixels, default: 0] += 1
    }
  }
}

import CatalogCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public typealias ThumbnailFetcher = @Sendable (URL) async throws -> Data

/// A remote image answered with a non-2xx status; the sentence is the
/// status and its standard phrase, "404 · not found".
public struct RemoteImageStatusError: LocalizedError, Equatable, Sendable {
  public let statusCode: Int

  public init(statusCode: Int) {
    self.statusCode = statusCode
  }

  public var errorDescription: String? {
    "\(statusCode) · \(HTTPURLResponse.localizedString(forStatusCode: statusCode))"
  }

  /// The response's body, or this error for a status outside 2xx.
  static func check(_ data: Data, _ response: URLResponse) throws -> Data {
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    guard (200..<300).contains(http.statusCode) else {
      throw RemoteImageStatusError(statusCode: http.statusCode)
    }
    return data
  }
}

/// What a Load read off the original it fetched —
/// its size in bytes, its pixels and its type. Never asked for on its own:
/// it rides along with the thumbnail's one download.
public struct RemoteImageInfo: Codable, Equatable, Sendable {
  public let bytes: Int64
  public let pixelWidth: Int
  public let pixelHeight: Int
  /// The type ImageIO read from the bytes, as a UTI.
  public let typeIdentifier: String

  public init(bytes: Int64, pixelWidth: Int, pixelHeight: Int, typeIdentifier: String) {
    self.bytes = bytes
    self.pixelWidth = pixelWidth
    self.pixelHeight = pixelHeight
    self.typeIdentifier = typeIdentifier
  }

  public var type: UTType? { UTType(typeIdentifier) }

  /// "JPEG", "PNG", "WEBP": the type's own extension, upper case.
  public var typeName: String {
    type?.preferredFilenameExtension?.uppercased() ?? "Image"
  }

  /// At or over `PinaxFormat.largeImageBytes`.
  public var isLarge: Bool { PinaxFormat.isLarge(bytes) }

  /// The facts of `data`, or nil when ImageIO can't read it as an image.
  public static func read(_ data: Data) -> RemoteImageInfo? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let type = CGImageSourceGetType(source) as String?,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    return RemoteImageInfo(
      bytes: Int64(data.count), pixelWidth: width, pixelHeight: height, typeIdentifier: type)
  }
}

public enum ThumbnailTier: Int, Sendable, Comparable {
  case compact = 256
  case full = 512

  public var maxPixelSize: Int { rawValue }

  public static func < (lhs: ThumbnailTier, rhs: ThumbnailTier) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  public static func forGrid(columns: Int) -> ThumbnailTier {
    columns >= 5 ? .compact : .full
  }
}

/// A thumbnail and, when its original came through a Load, the original's
/// facts; nil for an entry cached before them.
public struct ThumbnailLoad: Sendable {
  public let image: CGImage
  public let info: RemoteImageInfo?
}

public struct ThumbnailRequest: Sendable, Hashable {
  public let sha256: String
  public let sourceURL: URL
  public let backendSlug: String?
  public let objectKey: String?

  public init(
    sha256: String,
    sourceURL: URL,
    backendSlug: String? = nil,
    objectKey: String? = nil
  ) {
    self.sha256 = sha256
    self.sourceURL = sourceURL
    self.backendSlug = backendSlug
    self.objectKey = objectKey
  }

  public var cachePathComponent: String {
    "\(sha256.prefix(2))/\(sha256).jpg"
  }
}

/// Owns the on-disk thumbnail cache and the bounded download pipeline.
///
/// Two bounds, each guarding its own resource: a download slot covers only
/// fetching an original's bytes, and the decode pool covers every ImageIO
/// step — reading a cached file, downscaling, writing the JPEG. The actor
/// itself does bookkeeping only, so a memory hit never waits behind pixels.
///
/// The cache directory is pure derived data: deleting it at any moment is harmless,
/// it is never referenced from SQLite, and every entry is rebuildable from the
/// original object. A failed download is never recorded — the next appearance of a
/// cell retries, and because loads are driven by cell appearance they cannot loop
/// tightly.
public actor ThumbnailCache {
  public static let maxPixelSize: Int = 512
  /// Upper bound on the decoded pixels held in memory; each entry costs
  /// `bytesPerRow × height`. The entry count limit stays as well — whichever
  /// is reached first evicts.
  static let memoryCostLimit = 64 * 1024 * 1024
  static let memoryCountLimit = 256
  static let defaultDecodeConcurrency = 3
  static var recommendedDecodeConcurrency: Int {
    min(6, max(3, ProcessInfo.processInfo.activeProcessorCount / 2))
  }
  static let defaultDiskCapacity: Int64 = 512 * 1024 * 1024
  static let maxInfoCount = 2048

  private final class MemoryEntry: NSObject, @unchecked Sendable {
    let image: CGImage
    let tier: ThumbnailTier

    init(image: CGImage, tier: ThumbnailTier) {
      self.image = image
      self.tier = tier
    }
  }

  private final class InfoBox: NSObject, @unchecked Sendable {
    let info: RemoteImageInfo
    init(_ info: RemoteImageInfo) { self.info = info }
  }

  private struct SlotWaiter {
    let id: UInt64
    let continuation: CheckedContinuation<Void, Error>
  }

  private struct CoalescedWaiter {
    let id: UInt64
    let keepingInfo: Bool
    let continuation: CheckedContinuation<ThumbnailLoad?, Error>
  }

  private final class CoalescedFetch {
    var wantsInfo: Bool
    var tier: ThumbnailTier
    var waiters: [CoalescedWaiter] = []
    var task: Task<Void, Never>?

    init(wantsInfo: Bool, tier: ThumbnailTier) {
      self.wantsInfo = wantsInfo
      self.tier = tier
    }
  }

  private let directory: URL
  private let fetcher: ThumbnailFetcher
  private let signedFallback: (@Sendable (_ backendSlug: String, _ objectKey: String) async throws -> Data)?
  private let onFallback: (@Sendable (_ request: ThumbnailRequest, _ result: Result<Void, Error>) -> Void)?
  private let maxConcurrentDownloads: Int
  private let diskCapacity: Int64
  nonisolated let decodePool: ThumbnailDecodePool
  /// `NSCache` is documented thread-safe, and isolating it would force the
  /// reflow peek (below) through an actor hop it cannot afford; the unsafe
  /// opt-out is exactly this one constant, whose every use is a cache call.
  private nonisolated(unsafe) let memory = NSCache<NSString, MemoryEntry>()
  /// Bounded cache of the originals' facts by request key; on disk beside each
  /// thumbnail as `<sha>.json`, so a cache hit has them without a request.
  private let infos = NSCache<NSString, InfoBox>()
  private var inFlightCount = 0
  private var nextWaiterID: UInt64 = 0
  private var waiting: [SlotWaiter] = []
  private var inFlight: [String: CoalescedFetch] = [:]
  private var hasScheduledDiskSweep = false

  var waitingDownloadCount: Int { waiting.count }
  var inFlightRequestCount: Int { inFlight.count }

  public init(
    cacheDirectory: URL? = nil,
    fetcher: ThumbnailFetcher? = nil,
    signedFallback: (@Sendable (_ backendSlug: String, _ objectKey: String) async throws -> Data)? = nil,
    onFallback: (@Sendable (_ request: ThumbnailRequest, _ result: Result<Void, Error>) -> Void)? = nil,
    maxConcurrentDownloads: Int = 4
  ) {
    self.init(
      cacheDirectory: cacheDirectory,
      fetcher: fetcher,
      signedFallback: signedFallback,
      onFallback: onFallback,
      maxConcurrentDownloads: maxConcurrentDownloads,
      decodeConcurrency: Self.recommendedDecodeConcurrency,
      diskCapacity: Self.defaultDiskCapacity,
      beforeDecode: nil
    )
  }

  /// `beforeDecode` runs on the decode thread ahead of each pooled job.
  init(
    cacheDirectory: URL?,
    fetcher: ThumbnailFetcher?,
    signedFallback: (@Sendable (_ backendSlug: String, _ objectKey: String) async throws -> Data)? = nil,
    onFallback: (@Sendable (_ request: ThumbnailRequest, _ result: Result<Void, Error>) -> Void)? = nil,
    maxConcurrentDownloads: Int,
    decodeConcurrency: Int,
    diskCapacity: Int64 = ThumbnailCache.defaultDiskCapacity,
    beforeDecode: (@Sendable () -> Void)?
  ) {
    let base =
      cacheDirectory
      ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("tech.gitkeniwo.pinax/thumbs", isDirectory: true)
    self.directory = base ?? FileManager.default.temporaryDirectory.appendingPathComponent("thumbs")
    self.fetcher = fetcher ?? ThumbnailCache.defaultFetcher
    self.signedFallback = signedFallback
    self.onFallback = onFallback
    self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
    self.diskCapacity = max(0, diskCapacity)
    self.decodePool = ThumbnailDecodePool(limit: decodeConcurrency, beforeWork: beforeDecode)
    memory.countLimit = Self.memoryCountLimit
    memory.totalCostLimit = Self.memoryCostLimit
    infos.countLimit = Self.maxInfoCount
  }

  /// What an image costs against `memoryCostLimit`.
  static func memoryCost(of image: CGImage) -> Int {
    image.bytesPerRow * image.height
  }

  nonisolated var memoryTotalCostLimit: Int { memory.totalCostLimit }

  private func remember(_ image: CGImage, for sha256: String, tier: ThumbnailTier = .full) {
    if let existing = memory.object(forKey: sha256 as NSString), existing.tier > tier {
      return
    }
    memory.setObject(
      MemoryEntry(image: image, tier: tier),
      forKey: sha256 as NSString,
      cost: Self.memoryCost(of: image))
  }

  public static let defaultFetcher: ThumbnailFetcher = { url in
    let (data, response) = try await PinaxHTTP.session.data(from: url)
    return try RemoteImageStatusError.check(data, response)
  }

  /// Cached file URL for a request, whether or not it exists yet.
  public nonisolated func fileURL(for request: ThumbnailRequest) -> URL {
    directory.appendingPathComponent(request.cachePathComponent)
  }

  public func cachedImage(
    for request: ThumbnailRequest, tier: ThumbnailTier = .full
  ) async -> CGImage? {
    if let hit = memory.object(forKey: request.sha256 as NSString), hit.tier >= tier {
      return hit.image
    }
    let url = fileURL(for: request)
    guard FileManager.default.fileExists(atPath: url.path),
      let image = try? await decodePool.run({ Self.decode(url, tier: tier) })
    else { return nil }
    if let existing = memory.object(forKey: request.sha256 as NSString), existing.tier >= tier {
      return existing.image
    }
    remember(image, for: request.sha256, tier: tier)
    return image
  }

  /// A synchronous peek at the in-memory layer only. A cell
  /// `LazyVGrid` discards during a reflow comes back as a brand-new identity
  /// whose first frame used to be the placeholder — even with the image
  /// sitting in this cache — because loading was only reachable through an
  /// `await`. `NSCache` is documented thread-safe, so this reads it without
  /// hopping the actor; it must not block, touch disk, or download — a miss
  /// is a miss and the async path stays the only loader.
  public nonisolated func peekMemoryImage(
    for sha256: String, tier: ThumbnailTier = .full
  ) -> CGImage? {
    guard let hit = memory.object(forKey: sha256 as NSString), hit.tier >= tier else {
      return nil
    }
    return hit.image
  }

  /// Quick Look needs a file URL synchronously for its first frame. Normal
  /// thumbnail loads already write this file; if only the memory seed
  /// survived a grid reflow, materialize those same 512px pixels without a
  /// network request so the preview panel still never opens empty.
  public nonisolated func previewFileURL(for request: ThumbnailRequest) -> URL? {
    let destination = fileURL(for: request)
    if FileManager.default.fileExists(atPath: destination.path) { return destination }
    guard let image = memory.object(forKey: request.sha256 as NSString)?.image else { return nil }
    Self.writeAtomically(image, to: destination)
    return FileManager.default.fileExists(atPath: destination.path) ? destination : nil
  }

  /// The `.json` beside a thumbnail that holds its original's facts.
  nonisolated func infoURL(for request: ThumbnailRequest) -> URL {
    fileURL(for: request).deletingPathExtension().appendingPathExtension("json")
  }

  /// The original's facts for a cached thumbnail; nil when they were never
  /// recorded. Reads memory, then disk — never the network.
  public func cachedInfo(for request: ThumbnailRequest) -> RemoteImageInfo? {
    if let hit = infos.object(forKey: request.sha256 as NSString) { return hit.info }
    guard let data = try? Data(contentsOf: infoURL(for: request)),
      let info = try? JSONDecoder().decode(RemoteImageInfo.self, from: data)
    else { return nil }
    infos.setObject(InfoBox(info), forKey: request.sha256 as NSString)
    return info
  }

  /// Clears decoded thumbnails from memory synchronously (safe from `@MainActor`
  /// lifecycle hooks) while leaving the on-disk cache intact.
  public nonisolated func clearMemoryCache() {
    memory.removeAllObjects()
  }

  public func invalidateMemoryCache() {
    clearMemoryCache()
  }

  /// A permanently deleted image: its thumbnail leaves
  /// memory and disk.
  public func forget(sha256: String) {
    memory.removeObject(forKey: sha256 as NSString)
    infos.removeObject(forKey: sha256 as NSString)
    let request = ThumbnailRequest(sha256: sha256, sourceURL: directory)
    try? FileManager.default.removeItem(at: fileURL(for: request))
    try? FileManager.default.removeItem(at: infoURL(for: request))
  }

  /// Stores a thumbnail generated from bytes already in hand — the upload
  /// path, where the original is local and must never cost a download. This
  /// is the one place upload and cache legitimately touch.
  public func store(data: Data, for request: ThumbnailRequest) async -> CGImage? {
    let destination = fileURL(for: request)
    guard let image = try? await decodePool.run({ () -> CGImage? in
      guard let image = Self.thumbnail(from: data) else { return nil }
      Self.writeAtomically(image, to: destination)
      return image
    }) else { return nil }
    remember(image, for: request.sha256)
    scheduleDiskSweepIfNeeded()
    return image
  }

  /// Stores a thumbnail decoded directly from a local file URL via ImageIO,
  /// avoiding loading multi-megabyte originals into a duplicate `Data` buffer.
  public func store(fileAt fileURL: URL, for request: ThumbnailRequest) async -> CGImage? {
    if let hit = memory.object(forKey: request.sha256 as NSString), hit.tier == .full {
      return hit.image
    }
    let destination = self.fileURL(for: request)
    guard let image = try? await decodePool.run({ () -> CGImage? in
      guard let image = Self.thumbnail(fromFileAt: fileURL) else { return nil }
      Self.writeAtomically(image, to: destination)
      return image
    }) else { return nil }
    remember(image, for: request.sha256, tier: .full)
    scheduleDiskSweepIfNeeded()
    return image
  }

  /// Returns the thumbnail for `request`, downloading and caching it on miss.
  /// Cancellation propagates into the download; a cancelled call leaves no state.
  public func image(
    for request: ThumbnailRequest, tier: ThumbnailTier = .full
  ) async throws -> CGImage? {
    try await fetch(request, keepingInfo: false, tier: tier)?.image
  }

  /// As `image(for:)`, with the original's bytes,
  /// pixels and type read from the same download — and, on a cache hit,
  /// from the record that download left. A thumbnail cached before those
  /// records existed has none: its original is asked for once more, the
  /// record written, and the cached image kept; a failed ask leaves the
  /// image without facts.
  public func load(
    for request: ThumbnailRequest, tier: ThumbnailTier = .full
  ) async throws -> ThumbnailLoad? {
    let wasCached = await cachedImage(for: request, tier: tier) != nil
    guard let load = try await fetch(request, keepingInfo: true, tier: tier) else { return nil }
    guard load.info == nil, wasCached else { return load }
    try await acquireSlot()
    defer { releaseSlot() }
    if let info = cachedInfo(for: request) { return ThumbnailLoad(image: load.image, info: info) }
    guard let data = try? await fetcher(request.sourceURL), let info = RemoteImageInfo.read(data)
    else { return load }
    keep(info, for: request)
    return ThumbnailLoad(image: load.image, info: info)
  }

  private func keep(_ info: RemoteImageInfo, for request: ThumbnailRequest) {
    infos.setObject(InfoBox(info), forKey: request.sha256 as NSString)
    Self.writeInfo(info, to: infoURL(for: request))
  }

  private nonisolated static func writeInfo(_ info: RemoteImageInfo, to url: URL) {
    if let json = try? JSONEncoder().encode(info) {
      try? json.write(to: url, options: .atomic)
    }
  }

  private func fetch(
    _ request: ThumbnailRequest, keepingInfo: Bool, tier: ThumbnailTier
  ) async throws -> ThumbnailLoad? {
    try Task.checkCancellation()
    if let hit = memory.object(forKey: request.sha256 as NSString), hit.tier >= tier {
      return ThumbnailLoad(image: hit.image, info: keepingInfo ? cachedInfo(for: request) : nil)
    }
    let sha256 = request.sha256
    let entry: CoalescedFetch
    if let existing = inFlight[sha256] {
      entry = existing
      if keepingInfo { entry.wantsInfo = true }
      if tier > entry.tier { entry.tier = tier }
    } else {
      let created = CoalescedFetch(wantsInfo: keepingInfo, tier: tier)
      inFlight[sha256] = created
      entry = created
      created.task = Task { [weak self] in
        await self?.runCoalescedFetch(request, sha256: sha256, entry: created)
      }
    }

    nextWaiterID &+= 1
    let waiterID = nextWaiterID
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        enqueueCoalescedWaiter(
          sha256: sha256, entry: entry, id: waiterID, keepingInfo: keepingInfo,
          continuation: continuation)
      }
    } onCancel: {
      Task { await self.cancelCoalescedWaiter(sha256: sha256, entry: entry, id: waiterID) }
    }
  }

  private func enqueueCoalescedWaiter(
    sha256: String,
    entry: CoalescedFetch,
    id: UInt64,
    keepingInfo: Bool,
    continuation: CheckedContinuation<ThumbnailLoad?, Error>
  ) {
    if Task.isCancelled {
      continuation.resume(throwing: CancellationError())
      if entry.waiters.isEmpty, inFlight[sha256] === entry {
        inFlight[sha256] = nil
        entry.task?.cancel()
      }
      return
    }
    entry.waiters.append(
      CoalescedWaiter(id: id, keepingInfo: keepingInfo, continuation: continuation))
  }

  private func cancelCoalescedWaiter(sha256: String, entry: CoalescedFetch, id: UInt64) {
    guard let index = entry.waiters.firstIndex(where: { $0.id == id }) else { return }
    let waiter = entry.waiters.remove(at: index)
    waiter.continuation.resume(throwing: CancellationError())
    if entry.waiters.isEmpty, inFlight[sha256] === entry {
      inFlight[sha256] = nil
      entry.task?.cancel()
    }
  }

  private func runCoalescedFetch(
    _ request: ThumbnailRequest, sha256: String, entry: CoalescedFetch
  ) async {
    let result: Result<ThumbnailLoad?, Error>
    do {
      let loaded = try await performFetch(request, entry: entry)
      result = .success(loaded)
    } catch {
      result = .failure(error)
    }
    finishCoalesced(sha256: sha256, entry: entry, result: result)
  }

  private func finishCoalesced(
    sha256: String, entry: CoalescedFetch, result: Result<ThumbnailLoad?, Error>
  ) {
    if inFlight[sha256] === entry {
      inFlight[sha256] = nil
    }
    let waiters = entry.waiters
    entry.waiters.removeAll()
    for waiter in waiters {
      switch result {
      case let .success(load):
        if let load {
          waiter.continuation.resume(
            returning: ThumbnailLoad(
              image: load.image, info: waiter.keepingInfo ? load.info : nil))
        } else {
          waiter.continuation.resume(returning: nil)
        }
      case let .failure(error):
        waiter.continuation.resume(throwing: error)
      }
    }
  }

  private func cachedImageForEntry(
    _ request: ThumbnailRequest, entry: CoalescedFetch
  ) async -> CGImage? {
    var targetTier = entry.tier
    guard var image = await cachedImage(for: request, tier: targetTier) else { return nil }
    while entry.tier > targetTier {
      targetTier = entry.tier
      if let upgraded = await cachedImage(for: request, tier: targetTier) {
        image = upgraded
      }
    }
    return image
  }

  private func performFetch(
    _ request: ThumbnailRequest, entry: CoalescedFetch
  ) async throws -> ThumbnailLoad? {
    try Task.checkCancellation()
    if let cached = await cachedImageForEntry(request, entry: entry) {
      return ThumbnailLoad(image: cached, info: entry.wantsInfo ? cachedInfo(for: request) : nil)
    }
    try Task.checkCancellation()
    let data: Data
    do {
      try await acquireSlot()
      defer { releaseSlot() }
      try Task.checkCancellation()
      if let raced = await cachedImageForEntry(request, entry: entry) {
        return ThumbnailLoad(image: raced, info: entry.wantsInfo ? cachedInfo(for: request) : nil)
      }
      try Task.checkCancellation()
      do {
        data = try await fetcher(request.sourceURL)
      } catch is CancellationError {
        throw CancellationError()
      } catch let publicError {
        guard let signedFallback,
          let backendSlug = request.backendSlug,
          let objectKey = request.objectKey
        else {
          throw publicError
        }
        do {
          data = try await signedFallback(backendSlug, objectKey)
          onFallback?(request, .success(()))
        } catch is CancellationError {
          throw CancellationError()
        } catch let fallbackError {
          onFallback?(request, .failure(fallbackError))
          throw fallbackError
        }
      }
    }
    try Task.checkCancellation()
    // The slot is back in the pool; everything below is ImageIO and disk.
    // On disk we always persist 512px so QuickLook and zoom-in never re-download;
    // in memory we retain the tier requested by the active callers.
    let destination = fileURL(for: request)
    let infoDestination = infoURL(for: request)
    let wantsInfoNow = entry.wantsInfo
    let requestedTier = entry.tier
    var made: (image: CGImage, tier: ThumbnailTier, info: RemoteImageInfo?)? = try await decodePool.run {
      guard let fullImage = Self.thumbnail(from: data) else { return nil }
      Self.writeAtomically(fullImage, to: destination)
      let info: RemoteImageInfo?
      if wantsInfoNow, let parsed = RemoteImageInfo.read(data) {
        Self.writeInfo(parsed, to: infoDestination)
        info = parsed
      } else {
        info = nil
      }
      if requestedTier == .compact,
        max(fullImage.width, fullImage.height) > ThumbnailTier.compact.maxPixelSize
      {
        let compact =
          Self.downscale(fullImage, maxPixelSize: ThumbnailTier.compact.maxPixelSize)
          ?? Self.decode(destination, tier: .compact)
          ?? fullImage
        let tier: ThumbnailTier = compact === fullImage ? .full : .compact
        return (compact, tier, info)
      }
      return (fullImage, .full, info)
    }
    if let current = made, current.info == nil, entry.wantsInfo,
      let info = try await decodePool.run({ () -> RemoteImageInfo? in
        guard let info = RemoteImageInfo.read(data) else { return nil }
        Self.writeInfo(info, to: infoDestination)
        return info
      })
    {
      made = (current.image, current.tier, info)
    }
    if let current = made, current.tier < entry.tier,
      let upgraded = try? await decodePool.run({ Self.decode(destination, tier: entry.tier) })
    {
      made = (upgraded, entry.tier, current.info)
    }
    guard let made else { return nil }
    remember(made.image, for: request.sha256, tier: made.tier)
    if let info = made.info { infos.setObject(InfoBox(info), forKey: request.sha256 as NSString) }
    scheduleDiskSweepIfNeeded()
    return ThumbnailLoad(image: made.image, info: made.info)
  }

  /// The slot count is the number of holders; a queued caller receives its slot
  /// by hand-off on resume rather than re-taking it. Releasing and re-acquiring
  /// separately would open a window where a fresh caller sees a temporarily low
  /// count and overshoots the bound.
  private func acquireSlot() async throws {
    try Task.checkCancellation()
    if inFlightCount < maxConcurrentDownloads {
      inFlightCount += 1
      return
    }
    nextWaiterID &+= 1
    let waiterID = nextWaiterID
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        enqueueSlotWaiter(id: waiterID, continuation: continuation)
      }
    } onCancel: {
      Task { await self.cancelSlotWaiter(id: waiterID) }
    }
  }

  private func enqueueSlotWaiter(id: UInt64, continuation: CheckedContinuation<Void, Error>) {
    if Task.isCancelled {
      continuation.resume(throwing: CancellationError())
      return
    }
    if inFlightCount < maxConcurrentDownloads {
      inFlightCount += 1
      continuation.resume()
      return
    }
    waiting.append(SlotWaiter(id: id, continuation: continuation))
  }

  private func cancelSlotWaiter(id: UInt64) {
    guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
    let waiter = waiting.remove(at: index)
    waiter.continuation.resume(throwing: CancellationError())
  }

  private func releaseSlot() {
    if waiting.isEmpty {
      inFlightCount -= 1
    } else {
      waiting.removeLast().continuation.resume()
    }
  }

  private func scheduleDiskSweepIfNeeded() {
    guard diskCapacity > 0, !hasScheduledDiskSweep else { return }
    hasScheduledDiskSweep = true
    Task.detached(priority: .background) { [weak self] in
      self?.pruneDiskCacheIfNeeded()
    }
  }

  /// Sweeps oldest cached thumbnails if the disk cache exceeds `diskCapacity`.
  nonisolated func pruneDiskCacheIfNeeded() {
    guard diskCapacity > 0 else { return }
    let dir = directory
    let cap = diskCapacity
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
    guard
      let enumerator = FileManager.default.enumerator(
        at: dir, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
    else { return }
    var entries: [(url: URL, size: Int64, date: Date)] = []
    var total: Int64 = 0
    for case let url as URL in enumerator {
      guard let values = try? url.resourceValues(forKeys: keys),
        values.isRegularFile == true
      else { continue }
      let size = Int64(values.fileSize ?? 0)
      total += size
      entries.append((url, size, values.contentModificationDate ?? .distantPast))
    }
    guard total > cap else { return }
    entries.sort { $0.date < $1.date }
    for entry in entries where total > cap {
      do {
        try FileManager.default.removeItem(at: entry.url)
        total -= entry.size
      } catch {}
    }
  }

  private nonisolated static func writeAtomically(_ image: CGImage, to destinationPath: URL) {
    let temporaryPath = destinationPath.deletingLastPathComponent()
      .appendingPathComponent(UUID().uuidString + ".tmp")
    do {
      try FileManager.default.createDirectory(
        at: destinationPath.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      guard let destination = CGImageDestinationCreateWithURL(
        temporaryPath as CFURL,
        UTType.jpeg.identifier as CFString,
        1,
        nil
      ) else {
        return
      }
      let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
      CGImageDestinationAddImage(destination, image, options as CFDictionary)
      guard CGImageDestinationFinalize(destination) else {
        try? FileManager.default.removeItem(at: temporaryPath)
        return
      }
      try FileManager.default.moveItem(at: temporaryPath, to: destinationPath)
    } catch {
      try? FileManager.default.removeItem(at: temporaryPath)
    }
  }

  public static func decode(_ url: URL) -> CGImage? {
    decode(url, tier: .full)
  }

  public static func decode(_ url: URL, tier: ThumbnailTier) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      return nil
    }
    switch tier {
    case .full:
      let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
      return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    case .compact:
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: tier.maxPixelSize,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
  }

  private static func downscale(_ image: CGImage, maxPixelSize: Int) -> CGImage? {
    let width = image.width
    let height = image.height
    let longest = max(width, height)
    guard longest > maxPixelSize, width > 0, height > 0 else { return image }
    let scale = Double(maxPixelSize) / Double(longest)
    let targetWidth = max(1, Int((Double(width) * scale).rounded()))
    let targetHeight = max(1, Int((Double(height) * scale).rounded()))
    let hasAlpha: Bool = {
      switch image.alphaInfo {
      case .none, .noneSkipFirst, .noneSkipLast: return false
      default: return true
      }
    }()
    let colorSpace =
      (image.colorSpace?.model == .rgb ? image.colorSpace : nil)
      ?? CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo =
      hasAlpha
      ? CGImageAlphaInfo.premultipliedLast.rawValue
      : CGImageAlphaInfo.noneSkipLast.rawValue
    guard
      let context = CGContext(
        data: nil,
        width: targetWidth,
        height: targetHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo
      )
    else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    return context.makeImage()
  }

  /// Decodes a downscaled thumbnail from arbitrary image bytes. Both transform
  /// flags are load-bearing: without `…FromImageAlways` ImageIO prefers the
  /// often-stale EXIF thumbnail, and without `…WithTransform` portrait photos
  /// render sideways. `…CacheImmediately` decodes the pixels here, off the
  /// main thread, instead of at the first draw.
  public static func thumbnail(from data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
      return nil
    }
    return thumbnail(from: source)
  }

  /// Decodes a downscaled thumbnail directly from a file URL without loading
  /// the entire file into an intermediate `Data` buffer.
  public static func thumbnail(fromFileAt url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      return nil
    }
    return thumbnail(from: source)
  }

  private static func thumbnail(from source: CGImageSource) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }
}

/// Runs ImageIO jobs on a private dispatch queue, at most `limit` at a time.
/// Decoding blocks a thread for its whole run, so it stays off both the
/// cache's actor and Swift's cooperative pool; a queued job receives its
/// place by hand-off, as the download slots do.
actor ThumbnailDecodePool {
  private struct Waiter {
    let id: UInt64
    let continuation: CheckedContinuation<Void, Error>
  }

  private final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.withLock { cancelled = true } }
    var isCancelled: Bool { lock.withLock { cancelled } }
  }

  nonisolated let limit: Int
  private nonisolated let queue = DispatchQueue(
    label: "PinaxUI.ThumbnailDecodePool", qos: .userInitiated, attributes: .concurrent)
  private nonisolated let beforeWork: (@Sendable () -> Void)?
  private(set) var running = 0
  private var nextWaiterID: UInt64 = 0
  private var waiting: [Waiter] = []

  init(limit: Int, beforeWork: (@Sendable () -> Void)? = nil) {
    self.limit = max(1, limit)
    self.beforeWork = beforeWork
  }

  /// Jobs waiting for a place.
  var queued: Int { waiting.count }

  nonisolated func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async throws -> T {
    try Task.checkCancellation()
    try await acquire()
    if Task.isCancelled {
      await release()
      throw CancellationError()
    }
    let flag = CancellationFlag()
    do {
      let result: T = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          queue.async { [beforeWork] in
            if flag.isCancelled {
              continuation.resume(throwing: CancellationError())
              return
            }
            beforeWork?()
            if flag.isCancelled {
              continuation.resume(throwing: CancellationError())
              return
            }
            continuation.resume(returning: work())
          }
        }
      } onCancel: {
        flag.cancel()
      }
      await release()
      return result
    } catch {
      await release()
      throw error
    }
  }

  private func acquire() async throws {
    try Task.checkCancellation()
    if running < limit {
      running += 1
      return
    }
    nextWaiterID &+= 1
    let waiterID = nextWaiterID
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        enqueueWaiter(id: waiterID, continuation: continuation)
      }
    } onCancel: {
      Task { await self.cancelWaiter(id: waiterID) }
    }
  }

  private func enqueueWaiter(id: UInt64, continuation: CheckedContinuation<Void, Error>) {
    if Task.isCancelled {
      continuation.resume(throwing: CancellationError())
      return
    }
    if running < limit {
      running += 1
      continuation.resume()
      return
    }
    waiting.append(Waiter(id: id, continuation: continuation))
  }

  private func cancelWaiter(id: UInt64) {
    guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
    let waiter = waiting.remove(at: index)
    waiter.continuation.resume(throwing: CancellationError())
  }

  private func release() {
    if waiting.isEmpty {
      running -= 1
    } else {
      waiting.removeLast().continuation.resume()
    }
  }
}

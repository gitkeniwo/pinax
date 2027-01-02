import Foundation
import ImageIO

/// The outcome of one `compress` call.
public struct LocalCompressRun: Sendable {
  /// Names the run's backup folder; nothing exists under it unless a file
  /// was written.
  public let runID: String
  /// In the order the files were given; a cancelled run has fewer.
  public let results: [LocalCompressResult]
  public let cancelled: Bool

  public var totals: LocalCompressTotals { LocalCompressTotals(results) }
}

/// Compresses image files on the person's disk, keeping a verified backup
/// of every original it overwrites or removes, and restores them.
///
/// The one place Pinax changes local files (see the safety rules in
/// CONTRIBUTING). Only `ImageCompressor.compress` makes the new bytes.
/// An original is touched only after its backup read back with the same
/// sha256 and the run's manifest names it; the new bytes go to a temporary
/// file in the same folder that `FileManager.replaceItemAt` swaps in.
public struct LocalCompressor: Sendable {
  public let store: LocalBackupStore
  /// How many files are compressed at once.
  public let concurrency: Int
  /// Moves a copy Pinax wrote out of the way when restoring.
  public let trash: @Sendable (URL) throws -> Void

  /// One core fewer than the machine has, between 2 and 4.
  public static let defaultConcurrency = min(
    4, max(2, ProcessInfo.processInfo.activeProcessorCount - 1))

  /// At most two files in the process hold a decoded bitmap at once, however
  /// many are compressed: they take much more memory than the rest.
  private static let decodeGate = DispatchSemaphore(value: 2)

  /// Where copies are made. `makeCopy` blocks its thread while it waits for
  /// an encoder, which Swift's cooperative pool must not do.
  private static let copyQueue = DispatchQueue(
    label: "app.pinax.local-compress", attributes: .concurrent, autoreleaseFrequency: .workItem)

  public init(
    store: LocalBackupStore = LocalBackupStore(),
    concurrency: Int = LocalCompressor.defaultConcurrency,
    trash: @escaping @Sendable (URL) throws -> Void = LocalCompressor.moveToTrash
  ) {
    self.store = store
    self.concurrency = max(1, concurrency)
    self.trash = trash
  }

  /// The Finder's Trash.
  @Sendable public static func moveToTrash(_ url: URL) throws {
    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
  }

  // MARK: Inputs

  /// File extensions a folder is searched for.
  public static let imageExtensions: Set<String> = [
    "jpg", "jpeg", "jpe", "png", "heic", "heif", "webp", "avif", "jxl", "bmp", "tif", "tiff",
  ]

  /// The files to compress: each file as given, and the images inside each
  /// folder, recursively, without hidden files or packages. Duplicates and
  /// anything inside `excluding` (the backup folder) are left out.
  public static func collect(_ urls: [URL], excluding: URL? = nil) -> [URL] {
    var seen = Set<String>()
    var files: [URL] = []
    let excludedPath = excluding.map { $0.standardizedFileURL.path + "/" }
    func add(_ url: URL) {
      let path = url.standardizedFileURL.path
      if let excludedPath, path.hasPrefix(excludedPath) { return }
      if seen.insert(path).inserted { files.append(url.standardizedFileURL) }
    }
    for url in urls {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
        add(url)
        continue
      }
      guard isDirectory.boolValue else {
        add(url)
        continue
      }
      guard
        let enumerator = FileManager.default.enumerator(
          at: url, includingPropertiesForKeys: [.isRegularFileKey],
          options: [.skipsHiddenFiles, .skipsPackageDescendants])
      else { continue }
      var found: [URL] = []
      for case let file as URL in enumerator
      where imageExtensions.contains(file.pathExtension.lowercased())
        && (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
      {
        found.append(file)
      }
      found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }.forEach(add)
    }
    return files
  }

  // MARK: Compressing

  /// Compresses `files` with `settings`, at most `concurrency` at a time.
  ///
  /// - Parameters:
  ///   - skipsMarked: Leave files Pinax wrote before alone, as already
  ///     compressed. Off for an explicit redo.
  ///   - recompressesSame: With `skipsMarked`, also redo a marked file made
  ///     with the settings now in force, from its original when there is
  ///     one. Without it such a file is skipped; one made with other
  ///     settings is always redone.
  ///   - replacing: Files whose copies take their place whatever
  ///     `settings.placement` says.
  ///   - additions: Files whose copies go to Photos, and how.
  ///   - dryRun: Compress in memory and report where each copy would go;
  ///     nothing on disk changes.
  ///   - activity: Where the run is recorded, if anywhere.
  ///   - source: Where the run was started, kept in its manifest.
  ///   - onResult: Called as each file finishes, with its place in `files`.
  public func compress(
    _ files: [URL],
    settings: LocalCompressSettings = .default,
    skipsMarked: Bool = true,
    recompressesSame: Bool = false,
    replacing: Set<URL> = [],
    additions: LocalCompressAdditions? = nil,
    dryRun: Bool = false,
    activity: LocalCompressActivity? = nil,
    source: LocalCompressSource? = nil,
    onResult: (@Sendable (Int, LocalCompressResult) -> Void)? = nil
  ) async -> LocalCompressRun {
    let runID = LocalBackupStore.newRunID()
    let state = LocalRunState(
      store: store, runID: runID, source: source, parameters: LocalCompressParameters(settings))
    let log = dryRun ? nil : activity?.begin(files: files.count, runID: runID)
    var results = [LocalCompressResult?](repeating: nil, count: files.count)
    var cancelled = false

    await withTaskGroup(of: (Int, LocalCompressResult).self) { group in
      var next = 0
      func start(_ group: inout TaskGroup<(Int, LocalCompressResult)>) {
        let index = next
        next += 1
        let file = files[index]
        group.addTask {
          if let additions, !dryRun, additions.files.contains(file) {
            return (
              index, await self.add(file, settings: settings, state: state, additions: additions)
            )
          }
          let result = await self.process(
            file, settings: replacing.contains(file) ? settings.replacingOriginals : settings,
            state: state, skipsMarked: skipsMarked,
            recompressesSame: recompressesSame, dryRun: dryRun, redoing: nil)
          return (index, result)
        }
      }
      while next < min(concurrency, files.count) { start(&group) }
      for await (index, result) in group {
        results[index] = result
        if !dryRun { await state.note(result) }
        log?.record(result)
        onResult?(index, result)
        if Task.isCancelled {
          cancelled = true
        } else if next < files.count {
          start(&group)
        }
      }
    }
    let finished = results.compactMap { $0 }
    if !dryRun { await state.flush() }
    log?.finish(LocalCompressTotals(finished), cancelled: cancelled)
    return LocalCompressRun(runID: runID, results: finished, cancelled: cancelled)
  }

  /// Puts one file back as it was, then compresses it again with
  /// `settings` and the same backup, ignoring the marker. For changing a
  /// card's format or applying new settings to a finished run.
  public func redo(_ ref: LocalBackupRef, settings: LocalCompressSettings) async
    -> LocalCompressResult
  {
    let manifest: LocalCompressManifest
    do {
      manifest = try store.manifest(of: ref.runID)
    } catch {
      return LocalCompressResult(
        source: URL(fileURLWithPath: "/"), outcome: .failed(Self.message(.backupExpired)),
        sourceBytes: 0)
    }
    guard let entry = manifest.entries.first(where: { $0.index == ref.index }) else {
      return LocalCompressResult(
        source: URL(fileURLWithPath: "/"), outcome: .failed("Not in this run."), sourceBytes: 0)
    }
    let original = URL(fileURLWithPath: entry.originalPath)
    if entry.isInPhotos {
      return LocalCompressResult(
        source: original, outcome: .failed(Self.message(.addedToPhotos)),
        sourceBytes: entry.originalSize)
    }
    if entry.outputPath != nil && entry.restoredAt == nil {
      let restored = restore(ref)
      guard restored.outcome == .restored else {
        return LocalCompressResult(
          source: original, outcome: .failed(Self.message(restored.outcome)),
          sourceBytes: entry.originalSize)
      }
    }
    let state = LocalRunState(
      store: store, runID: ref.runID, parameters: LocalCompressParameters(settings))
    return await process(
      original, settings: settings, state: state, skipsMarked: false, recompressesSame: false,
      dryRun: false, redoing: entry)
  }

  /// `redo` for every written file of a run, or those at `indices`.
  public func redo(
    run runID: String, settings: LocalCompressSettings, indices: Set<Int>? = nil,
    activity: LocalCompressActivity? = nil,
    onResult: (@Sendable (LocalBackupRef, LocalCompressResult) -> Void)? = nil
  ) async throws -> [LocalCompressResult] {
    let manifest = try store.manifest(of: runID)
    let entries = manifest.entries.filter {
      $0.outputPath != nil && (indices?.contains($0.index) ?? true)
    }
    let log = activity?.begin(files: entries.count, runID: runID)
    var results: [LocalCompressResult] = []
    for entry in entries {
      if Task.isCancelled { break }
      let ref = LocalBackupRef(runID: runID, index: entry.index)
      // Each file in a task of its own, as `compress` does: what ImageIO
      // holds for one file goes when its task ends, not with the run.
      let result = await withTaskGroup(of: LocalCompressResult.self) { group in
        group.addTask { await self.redo(ref, settings: settings) }
        return await group.next()!
      }
      log?.record(result)
      onResult?(ref, result)
      results.append(result)
    }
    log?.finish(LocalCompressTotals(results), cancelled: Task.isCancelled)
    return results
  }

  // MARK: One file

  private func process(
    _ source: URL, settings: LocalCompressSettings, state: LocalRunState, skipsMarked: Bool,
    recompressesSame: Bool, dryRun: Bool, redoing previous: LocalCompressManifest.Entry?
  ) async -> LocalCompressResult {
    let attributes = LocalFileAttributes.read(source)
    let fileSize = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    if skipsMarked, let marker = LocalFileWriter.extendedAttribute(
      LocalFileWriter.markerName, of: source)
    {
      let known = knownOutput(of: source, marker: marker)
      let now = LocalCompressParameters(settings)
      if let known, known.parameters == now, !recompressesSame {
        return LocalCompressResult(
          source: source, outcome: .skipped(.alreadyCompressed), sourceBytes: fileSize)
      }
      if let known, !dryRun, hasOriginal(known) {
        let ref = LocalBackupRef(runID: known.runID, index: known.entry.index)
        let result = await RecompressGate.shared.run { await self.redo(ref, settings: settings) }
        return result
      }
      // No original to go back to, a copy of a copy, or a record that is
      // gone: the dropped file is compressed as it is.
    }

    let compressed: CompressedImage
    let sourceSHA256: String
    switch await Self.makeCopy(of: source, settings: settings, fileSize: fileSize) {
    case .image(let image, let sha256): (compressed, sourceSHA256) = (image, sha256)
    case .finished(let result): return result
    }

    let changesFormat =
      LocalCompressResult.normalized(compressed.mime)
      != LocalCompressResult.normalized(compressed.sourceMime)
    let replacesOriginal: Bool
    let destination: URL
    if !changesFormat, settings.placement.sameFormat == .replace {
      replacesOriginal = true
      destination = source
    } else {
      replacesOriginal = changesFormat && settings.placement.changedFormat == .replace
      destination = await state.claim(
        Self.candidate(
          for: source, image: compressed, changesFormat: changesFormat,
          placement: settings.placement))
    }

    func result(_ outcome: LocalCompressResult.Outcome, backup: LocalBackupRef? = nil)
      -> LocalCompressResult
    {
      let written = outcome == .compressed
      return LocalCompressResult(
        source: source, outcome: outcome, output: written ? destination : nil,
        sourceBytes: compressed.sourceByteSize, outputBytes: written ? compressed.byteSize : nil,
        sourceSize: LocalPixelSize(width: compressed.sourceWidth, height: compressed.sourceHeight),
        outputSize: LocalPixelSize(width: compressed.width, height: compressed.height),
        sourceFormat: compressed.sourceMime, outputFormat: compressed.mime,
        replacedOriginal: replacesOriginal, backup: backup)
    }

    if dryRun { return result(.compressed) }

    // Record the original before anything else.
    var entry = LocalCompressManifest.Entry(
      index: previous?.index ?? 0, originalPath: source.path,
      backupPath: previous?.originalSHA256 == sourceSHA256 ? previous?.backupPath : nil,
      originalSHA256: sourceSHA256, originalSize: compressed.sourceByteSize,
      originalCreated: attributes.created, originalModified: attributes.modified,
      outputPath: nil, outputSHA256: nil, outputSize: nil, replacedOriginal: false,
      restoredAt: nil, parameters: LocalCompressParameters(settings))
    do {
      entry = try await state.save(entry, isNew: previous == nil)
      if replacesOriginal && entry.backupPath == nil {
        entry.backupPath = try store.backUp(
          source, runID: state.runID, index: entry.index, sha256: sourceSHA256
        ).path
        entry = try await state.save(entry, isNew: false)
      }
      if let backupPath = entry.backupPath, replacesOriginal,
        (try? Hashing.sha256(ofFileAt: URL(fileURLWithPath: backupPath))) != sourceSHA256
      {
        throw LocalBackupError.backupMismatch(path: source.path)
      }
    } catch {
      return result(.failed(Self.describe(error)))
    }

    let ref = LocalBackupRef(runID: state.runID, index: entry.index)
    do {
      if replacesOriginal,
        (try? Hashing.sha256(ofFileAt: source)) != sourceSHA256
      {
        return result(.failed("Changed while compressing."))
      }
      if destination == source {
        try LocalFileWriter.replace(
          source, with: compressed.data, attributes: attributes, marker: state.runID)
      } else {
        try LocalFileWriter.create(
          destination, with: compressed.data, attributes: attributes, marker: state.runID)
        if replacesOriginal { try FileManager.default.removeItem(at: source) }
      }
      entry.outputPath = destination.path
      entry.outputSHA256 = Hashing.sha256(of: compressed.data)
      entry.outputSize = compressed.byteSize
      entry.replacedOriginal = replacesOriginal
      _ = try await state.save(entry, isNew: false)
    } catch {
      return result(.failed(Self.describe(error)))
    }
    return result(.compressed, backup: ref)
  }

  /// `makeCopyBlocking` on `copyQueue`. Task-local values do not reach it.
  private static func makeCopy(
    of source: URL, settings: LocalCompressSettings, fileSize: Int
  ) async -> MadeCopy {
    await withCheckedContinuation { continuation in
      copyQueue.async {
        continuation.resume(
          returning: makeCopyBlocking(of: source, settings: settings, fileSize: fileSize))
      }
    }
  }

  /// Reads, hashes and compresses inside a pool, so ImageIO's buffers go as
  /// soon as the copy is made, then lets the source bytes go too.
  private static func makeCopyBlocking(
    of source: URL, settings: LocalCompressSettings, fileSize: Int
  ) -> MadeCopy {
    autoreleasepool {
      do {
        if let mime = try MimeDetector.mimeType(ofFileAt: source) {
          switch mime {
          case "image/svg+xml", "application/pdf":
            return .finished(
              LocalCompressResult(
                source: source, outcome: .skipped(.compressor(.unsupportedFormat)),
                sourceBytes: fileSize))
          case "image/gif":
            let cgSource = CGImageSourceCreateWithURL(
              source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            let reason: SkipReason =
              cgSource.map { CGImageSourceGetCount($0) > 1 } == true
              ? .animated : .unsupportedFormat
            return .finished(
              LocalCompressResult(
                source: source, outcome: .skipped(.compressor(reason)), sourceBytes: fileSize))
          default:
            break
          }
        } else {
          return .finished(
            LocalCompressResult(
              source: source, outcome: .skipped(.compressor(.unsupportedFormat)),
              sourceBytes: fileSize))
        }
        let data = try Data(contentsOf: source)
        let sha256 = Hashing.sha256(of: data)
        let options = settings.compressorOptions(
          sourceLongestEdge: settings.downscale == nil ? nil : Self.longestEdge(of: data))
        switch ImageCompressor.compress(
          data, options: options, rules: settings.formatRules,
          decodeGate: decodeGate, notSmallerSize: nil)
        {
        case .skipped(let reason):
          return .finished(
            LocalCompressResult(
              source: source, outcome: .skipped(.compressor(reason)), sourceBytes: data.count))
        case .compressed(let image):
          return .image(image, sha256: sha256)
        }
      } catch {
        return .finished(
          LocalCompressResult(
            source: source, outcome: .failed(error.localizedDescription), sourceBytes: fileSize))
      }
    }
  }

  /// Compresses one photo and adds the copy to Photos. The run finishes a
  /// file it started, so a photo is added once or not at all. When Photos
  /// does not take it, it is compressed in the folder like any other image.
  private func add(
    _ source: URL, settings: LocalCompressSettings, state: LocalRunState,
    additions: LocalCompressAdditions
  ) async -> LocalCompressResult {
    let fileSize = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    if additions.isAllowed() {
      switch await Self.makeCopy(of: source, settings: settings, fileSize: fileSize) {
      case .finished(var result):
        result.photos = .notAdded
        if result.skip != nil { additions.discard(source) }
        return result
      case .image(let image, let sha256):
        if let name = try? await add(image, of: source, additions: additions) {
          // Added already: a record that cannot be written changes nothing.
          _ = try? await state.save(
            LocalCompressManifest.Entry(
              index: 0, originalPath: source.lastPathComponent, backupPath: nil,
              originalSHA256: sha256, originalSize: image.sourceByteSize,
              outputSHA256: Hashing.sha256(of: image.data), outputSize: image.byteSize,
              replacedOriginal: false, parameters: LocalCompressParameters(settings),
              photosName: name),
            isNew: true)
          additions.discard(source)
          return LocalCompressResult(
            source: source, outcome: .compressed, sourceBytes: image.sourceByteSize,
            outputBytes: image.byteSize,
            sourceSize: LocalPixelSize(width: image.sourceWidth, height: image.sourceHeight),
            outputSize: LocalPixelSize(width: image.width, height: image.height),
            sourceFormat: image.sourceMime, outputFormat: image.mime, photos: .added)
        }
      }
    }
    let saved: URL
    do {
      saved = try additions.saveInstead(source)
    } catch {
      return LocalCompressResult(
        source: source, outcome: .failed(error.localizedDescription), sourceBytes: fileSize,
        photos: .notAdded)
    }
    var result = await process(
      saved, settings: settings.replacingOriginals, state: state, skipsMarked: false,
      recompressesSame: false, dryRun: false, redoing: nil)
    result.photos = .savedToFolder
    return result
  }

  /// Writes the copy to a temporary folder of its own, adds it, and returns
  /// its name there.
  private func add(
    _ image: CompressedImage, of source: URL, additions: LocalCompressAdditions
  ) async throws -> String {
    let changesFormat =
      LocalCompressResult.normalized(image.mime) != LocalCompressResult.normalized(image.sourceMime)
    let name = Self.candidate(
      for: source, image: image, changesFormat: changesFormat, placement: .replacingOriginals
    ).lastPathComponent
    let folder = source.deletingLastPathComponent()
      .appendingPathComponent("copy-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let copy = folder.appendingPathComponent(name)
    try LocalFileWriter.create(
      copy, with: image.data, attributes: LocalFileAttributes.read(source), marker: nil)
    // Photos reads the date from a copy that still has it.
    let taken = ImageCaptureDate.read(source)
    try await additions.add(copy, taken == ImageCaptureDate.read(image.data) ? nil : taken)
    return name
  }

  /// The entry of a finished run that wrote exactly `source`, and what it
  /// was made with (nil for a run recorded without them). Nil when the
  /// marker names no run, the run or entry is gone, or `source` is another file than the one the run
  /// wrote (a copy that carries the marker) or has changed since.
  private func knownOutput(of source: URL, marker: Data)
    -> (runID: String, entry: LocalCompressManifest.Entry, parameters: LocalCompressParameters?)?
  {
    guard let runID = String(data: marker, encoding: .utf8),
      let manifest = try? store.manifest(of: runID),
      manifest.recordDeleted != true,
      let entry = manifest.entries.first(where: {
        $0.outputPath == source.path && $0.restoredAt == nil && $0.recordDeleted != true
      }),
      let sha = entry.outputSHA256,
      (try? Hashing.sha256(ofFileAt: source)) == sha
    else { return nil }
    return (runID, entry, entry.parameters ?? manifest.parameters)
  }

  /// Whether the entry's original can be put back: its verified backup, or
  /// the untouched original left beside the copy.
  private func hasOriginal(
    _ known: (runID: String, entry: LocalCompressManifest.Entry, parameters: LocalCompressParameters?)
  ) -> Bool {
    let entry = known.entry
    if entry.replacedOriginal {
      guard let backup = entry.backupPath,
        (try? Hashing.sha256(ofFileAt: URL(fileURLWithPath: backup))) == entry.originalSHA256
      else { return false }
      return true
    }
    return (try? Hashing.sha256(ofFileAt: URL(fileURLWithPath: entry.originalPath)))
      == entry.originalSHA256
  }

  /// The longest side of the image in `data`, read from its header.
  static func longestEdge(of data: Data) -> Int? {
    guard
      let source = CGImageSourceCreateWithData(
        data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    return max(width, height)
  }

  /// Where a copy goes when it does not overwrite the source, before
  /// taken names are avoided.
  static func candidate(
    for source: URL, image: CompressedImage, changesFormat: Bool, placement: LocalPlacement
  ) -> URL {
    let folder = source.deletingLastPathComponent()
    let stem = source.deletingPathExtension().lastPathComponent
    if changesFormat {
      let name = "\(stem).\(image.fileExtension)"
      switch placement.changedFormat {
      case .nextTo, .replace: return folder.appendingPathComponent(name)
      case .folder(let target): return target.appendingPathComponent(name)
      }
    }
    switch placement.sameFormat {
    case .replace: return source
    case .suffix(let suffix):
      let ext = source.pathExtension
      return folder.appendingPathComponent(ext.isEmpty ? stem + suffix : "\(stem)\(suffix).\(ext)")
    case .folder(let target): return target.appendingPathComponent(source.lastPathComponent)
    }
  }

  // MARK: Restoring

  /// Restores every written file of a run that is not restored yet.
  public func restore(run runID: String) throws -> [LocalRestoreResult] {
    let manifest = try store.manifest(of: runID)
    return manifest.entries.filter { $0.outputPath != nil && $0.restoredAt == nil }.map {
      restore(LocalBackupRef(runID: runID, index: $0.index))
    }
  }

  /// Puts one original back, byte for byte and with its dates, unless the
  /// copy changed since Pinax wrote it.
  public func restore(_ ref: LocalBackupRef) -> LocalRestoreResult {
    guard var manifest = try? store.manifest(of: ref.runID),
      manifest.imported != true,
      let position = manifest.entries.firstIndex(where: { $0.index == ref.index })
    else {
      return LocalRestoreResult(ref: ref, original: nil, outcome: .backupExpired)
    }
    let entry = manifest.entries[position]
    let original = URL(fileURLWithPath: entry.originalPath)
    func done(_ outcome: LocalRestoreOutcome) -> LocalRestoreResult {
      LocalRestoreResult(ref: ref, original: original, outcome: outcome)
    }
    guard let outputPath = entry.outputPath, let outputSHA256 = entry.outputSHA256 else {
      return done(entry.isInPhotos ? .addedToPhotos : .failed("Nothing was written."))
    }
    if entry.restoredAt != nil { return done(.alreadyRestored) }
    let output = URL(fileURLWithPath: outputPath)
    guard FileManager.default.fileExists(atPath: output.path) else { return done(.outputMissing) }
    guard (try? Hashing.sha256(ofFileAt: output)) == outputSHA256 else {
      return done(.outputChanged)
    }

    do {
      if entry.replacedOriginal {
        guard let backupPath = entry.backupPath,
          FileManager.default.fileExists(atPath: backupPath)
        else { return done(.backupExpired) }
        let backup = URL(fileURLWithPath: backupPath)
        guard (try? Hashing.sha256(ofFileAt: backup)) == entry.originalSHA256 else {
          return done(.backupDamaged)
        }
        var attributes = LocalFileAttributes.read(backup)
        attributes.created = entry.originalCreated
        attributes.modified = entry.originalModified
        let temporary = original.deletingLastPathComponent()
          .appendingPathComponent(
            ".\(original.lastPathComponent).pinax-\(UUID().uuidString.prefix(8)).tmp")
        if output == original {
          try LocalBackupStore.cloneOrCopy(backup, to: temporary)
          do {
            _ = try FileManager.default.replaceItemAt(
              original, withItemAt: temporary, backupItemName: nil,
              options: [.usingNewMetadataOnly])
          } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
          }
        } else {
          guard !FileManager.default.fileExists(atPath: original.path) else {
            return done(.originalPathTaken)
          }
          try LocalBackupStore.cloneOrCopy(backup, to: temporary)
          do {
            try FileManager.default.moveItem(at: temporary, to: original)
          } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
          }
          try trash(output)
        }
        LocalFileWriter.removeMarker(original)
        attributes.apply(to: original)
        guard (try? Hashing.sha256(ofFileAt: original)) == entry.originalSHA256 else {
          return done(.failed("The restored file does not match the original."))
        }
      } else {
        try trash(output)
      }
      manifest.entries[position].restoredAt = Date()
      try store.write(manifest)
    } catch {
      return done(.failed(Self.describe(error)))
    }
    return done(.restored)
  }

  // MARK: Messages

  static func describe(_ error: Error) -> String {
    if let error = error as? LocalBackupError { return error.description }
    return error.localizedDescription
  }

  static func message(_ outcome: LocalRestoreOutcome) -> String {
    switch outcome {
    case .restored: return "Restored."
    case .alreadyRestored: return "Already restored."
    case .outputChanged: return "The file changed after it was compressed."
    case .outputMissing: return "The compressed file is gone."
    case .backupExpired: return "The backup has expired."
    case .backupDamaged: return "The backup no longer matches the original."
    case .originalPathTaken: return "Another file is where the original was."
    case .addedToPhotos: return "Added to Photos. The original is still there."
    case .failed(let message): return message
    }
  }
}

extension LocalRestoreOutcome {
  /// A sentence for a card or the command line.
  public var message: String { LocalCompressor.message(self) }
}

/// What reading and compressing one file gave.
private enum MadeCopy {
  case image(CompressedImage, sha256: String)
  case finished(LocalCompressResult)
}

/// One run's manifest and the names its copies took, shared by the files
/// compressed at once.
actor LocalRunState {
  let store: LocalBackupStore
  let runID: String
  let source: LocalCompressSource?
  let parameters: LocalCompressParameters?
  private var manifest: LocalCompressManifest?
  private var claimed = Set<String>()
  /// Files left as they were, waiting for the manifest: a run that writes
  /// nothing leaves no folder.
  private var pending: [LocalCompressManifest.Unwritten] = []

  init(store: LocalBackupStore, runID: String, source: LocalCompressSource? = nil,
    parameters: LocalCompressParameters? = nil
  ) {
    self.store = store
    self.runID = runID
    self.source = source
    self.parameters = parameters
  }

  /// Records a file that was not written: on its entry when it failed
  /// after being recorded, otherwise among the run's unwritten files.
  func note(_ result: LocalCompressResult) {
    let failed: Bool
    let code: String?
    let reason: String
    switch result.outcome {
    case .compressed: return
    case .skipped(let skip): (failed, code, reason) = (false, skip.code, skip.title)
    case .failed(let message): (failed, code, reason) = (true, nil, message)
    }
    if failed, manifest != nil,
      let position = manifest!.entries.lastIndex(where: {
        $0.originalPath == result.source.path && $0.outputPath == nil
      })
    {
      manifest!.entries[position].failure = reason
      try? store.write(manifest!)
      return
    }
    pending.append(
      .init(
        path: result.recordedPath, size: result.sourceBytes, failed: failed, code: code,
        reason: reason))
  }

  /// Writes what is still pending, if the run has a manifest.
  func flush() {
    guard manifest != nil, !pending.isEmpty else { return }
    manifest!.unwritten = (manifest!.unwritten ?? []) + pending
    pending = []
    try? store.write(manifest!)
  }

  /// `candidate`, or with ` 2`, ` 3`… before the extension when that name
  /// is taken on disk or by another file of this run.
  func claim(_ candidate: URL) -> URL {
    let folder = candidate.deletingLastPathComponent()
    let ext = candidate.pathExtension
    let stem = candidate.deletingPathExtension().lastPathComponent
    var url = candidate
    var number = 2
    while claimed.contains(url.path) || FileManager.default.fileExists(atPath: url.path) {
      let name = "\(stem) \(number)"
      url = folder.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
      number += 1
    }
    claimed.insert(url.path)
    return url
  }

  /// Adds or updates `entry` and writes the manifest. A new entry gets the
  /// next index.
  func save(_ entry: LocalCompressManifest.Entry, isNew: Bool) throws
    -> LocalCompressManifest.Entry
  {
    if manifest == nil {
      manifest =
        (try? store.manifest(of: runID))
        ?? LocalCompressManifest(runID: runID, createdAt: Date(), entries: [], source: source,
          parameters: parameters)
    }
    if !pending.isEmpty {
      manifest!.unwritten = (manifest!.unwritten ?? []) + pending
      pending = []
    }
    var entry = entry
    if isNew {
      entry.index = (manifest!.entries.map(\.index).max() ?? -1) + 1
      manifest!.entries.append(entry)
    } else if let position = manifest!.entries.firstIndex(where: { $0.index == entry.index }) {
      manifest!.entries[position] = entry
    } else {
      manifest!.entries.append(entry)
    }
    try store.write(manifest!)
    return entry
  }
}

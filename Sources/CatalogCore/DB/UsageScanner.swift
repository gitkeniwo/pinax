import Foundation
import GRDB

public enum UsageScanError: Error, Equatable, CustomStringConvertible {
  case noSources(String)
  case sourceNotFound(label: String, path: String)
  case unreadable(path: String, reason: String)

  public var description: String {
    switch self {
    case let .noSources(slug):
      return "Project '\(slug)' has no source folders to scan."
    case let .sourceNotFound(label, path):
      return "Source '\(label)' folder not found: \(path)"
    case let .unreadable(path, reason):
      return "Could not read \(path): \(reason)"
    }
  }
}

/// How a usage scan was initiated.
public enum ScanTrigger: Equatable, Sendable {
  case manual
  case automatic
}

/// What one scan produced: the usage document, plus how many files it read
/// and how many it skipped (too large, or binary).
public struct UsageScanResult: Equatable, Sendable {
  public let document: UsageDocument
  public let files: Int
  public let skipped: Int
}

/// Combined result of scanning sources and syncing the usage document.
public struct UsageScanSyncResult: Equatable, Sendable {
  public let scan: UsageScanResult
  public let sync: UsageSyncResult
  public let runID: Int64?

  public init(scan: UsageScanResult, sync: UsageSyncResult, runID: Int64? = nil) {
    self.scan = scan
    self.sync = sync
    self.runID = runID
  }
}

/// The prefixes a scanned URL is resolved against: one backend's current
/// prefix and its retired ones.
public struct UsageScanBackend: Sendable {
  public var backend: Backend
  public var retiredPrefixes: [String]

  public init(backend: Backend, retiredPrefixes: [String]) {
    self.backend = backend
    self.retiredPrefixes = retiredPrefixes
  }
}

/// Reads a project's sources and produces the usage document
/// `CatalogUsage.sync` ingests. Only reads; never writes inside a source
/// folder. Any missing folder, unreadable file or failed command fails the
/// whole scan, so an incomplete scan never replaces a complete one.
public enum UsageScanner {
  /// Files larger than this are skipped.
  public static let maximumFileSize = 5 * 1024 * 1024
  /// A NUL byte within this many leading bytes marks a file as binary.
  public static let binaryProbeLength = 8 * 1024

  static let imageExtensions: Set<String> = [
    "png", "jpg", "jpeg", "gif", "webp", "avif", "svg", "heic", "heif", "bmp", "tif", "tiff", "ico",
  ]

  private struct SourceScanStat: Sendable {
    let label: String
    let files: Int
    let refs: Int
  }

  /// Scans and ingests a project's sources, recording a `.scan` run when
  /// appropriate (`manual` always records; `automatic` suppresses runs that
  /// have 0 changes and 0 warnings/errors).
  public static func scanAndSync(
    project slug: String,
    in database: CatalogDatabasePool,
    allowEmpty: Bool = false,
    trigger: ScanTrigger = .manual,
    commands: CommandSourcePolicy = .deny,
    runner: CommandSourceRunning = ShellCommandRunner(),
    now: Date = Date(),
    recordRun: Bool = true,
    progress: (@Sendable (Int) -> Void)? = nil
  ) throws -> UsageScanSyncResult {
    let (settings, backends, previousScanID, previousIdentities) = try database.read { db in
      guard let project = try Project.filter(Column("slug") == slug).fetchOne(db),
        let projectID = project.id
      else {
        throw CatalogConfigurationError.projectNotFound(slug)
      }
      let backends = try Backend.order(Column("id")).fetchAll(db).map { backend in
        UsageScanBackend(
          backend: backend,
          retiredPrefixes: try CatalogDomains.oldPrefixes(backendID: backend.id ?? -1, in: db))
      }
      let prevID = project.lastScanID
      var prevSet = Set<UsageReference.Identity>()
      if let prevID {
        let rows = try Row.fetchAll(
          db,
          sql: "SELECT source_ref, raw_url, kind FROM usage WHERE project_id = ? AND last_scan_id = ?",
          arguments: [projectID, prevID])
        for row in rows {
          prevSet.insert(
            UsageReference.Identity(
              sourceReference: row["source_ref"],
              rawURL: row["raw_url"],
              kind: row["kind"]))
        }
      }
      return (ProjectSettings(meta: project.meta), backends, prevID, prevSet)
    }

    var sourceStats: [SourceScanStat] = []
    var failingSource: String?
    let scanResult: UsageScanResult
    do {
      let detailed = try scanWithStats(
        project: slug,
        sources: settings.sources,
        backends: backends,
        databasePath: DBLocation.path(of: database),
        commands: commands,
        runner: runner,
        progress: progress,
        onSourceCompleted: { sourceStats.append($0) },
        onSourceFailed: { failingSource = $0 }
      )
      scanResult = detailed
    } catch let error as CommandSourceError {
      if case let .commandNotAllowed(label) = error {
        if recordRun, trigger == .automatic {
          _ = try? recordScanWarning(
            project: slug,
            source: "\(slug)/\(label)",
            message: "command needs approval",
            files: 0,
            stats: sourceStats,
            in: database,
            now: now
          )
        }
        throw error
      }
      if recordRun {
        _ = try? recordScanFailure(
          project: slug,
          failingSource: failingSource.map { "\(slug)/\($0)" } ?? slug,
          error: error.description,
          files: sourceStats.reduce(0) { $0 + $1.files },
          stats: sourceStats,
          in: database,
          now: now
        )
      }
      throw error
    } catch {
      if recordRun {
        _ = try? recordScanFailure(
          project: slug,
          failingSource: failingSource.map { "\(slug)/\($0)" } ?? slug,
          error: String(describing: error),
          files: sourceStats.reduce(0) { $0 + $1.files },
          stats: sourceStats,
          in: database,
          now: now
        )
      }
      throw error
    }

    let syncResult: UsageSyncResult
    do {
      syncResult = try CatalogUsage.sync(
        scanResult.document,
        project: slug,
        in: database,
        now: now,
        allowEmpty: allowEmpty,
        recordRun: false
      )
    } catch let UsageCatalogError.emptyScanRejected(previousFoundCount) {
      if recordRun {
        _ = try? recordScanWarning(
          project: slug,
          source: slug,
          message: "found nothing where previous scan found \(previousFoundCount) refs",
          files: scanResult.files,
          stats: sourceStats,
          in: database,
          now: now
        )
      }
      throw UsageCatalogError.emptyScanRejected(previousFoundCount: previousFoundCount)
    } catch {
      if recordRun {
        _ = try? recordScanFailure(
          project: slug,
          failingSource: slug,
          error: String(describing: error),
          files: scanResult.files,
          stats: sourceStats,
          in: database,
          now: now
        )
      }
      throw error
    }

    guard recordRun else {
      return UsageScanSyncResult(scan: scanResult, sync: syncResult, runID: nil)
    }

    let newIdentities = Set(
      scanResult.document.refs.map {
        UsageReference.Identity(
          sourceReference: $0.sourceReference, rawURL: $0.rawURL, kind: $0.kind)
      })
    let hasChanges = (previousScanID == nil) || (previousIdentities != newIdentities)
    if trigger == .automatic && !hasChanges {
      return UsageScanSyncResult(scan: scanResult, sync: syncResult, runID: nil)
    }

    let runID = try RunLog.start(
      kind: .scan,
      dryRun: false,
      params: ActivityRunParams(subject: slug),
      in: database,
      now: now
    )
    var events: [RunEvent] = [.activityStarted(ActivityStartedEvent(subject: slug))]
    events.reserveCapacity(sourceStats.count + 2)
    for stat in sourceStats {
      events.append(
        .scanSourceFinished(
          ScanSourceFinishedEvent(source: "\(slug)/\(stat.label)", files: stat.files, refs: stat.refs)))
    }
    let detail =
      "\(scanCountLabel(scanResult.files, "file")), \(scanCountLabel(syncResult.foundCount, "ref"))"
    events.append(.activityFinished(ActivityFinishedEvent(detail: detail)))
    try RunLog.append(events, to: runID, in: database, now: now)
    try RunLog.finish(
      runID,
      state: .finished,
      summary: ScanRunSummary(files: scanResult.files, refs: syncResult.foundCount, warnings: 0, errors: 0),
      in: database,
      now: now
    )
    return UsageScanSyncResult(scan: scanResult, sync: syncResult, runID: runID)
  }

  /// Runs a single command source as a Test Run without writing usage,
  /// recording a `.commandTest` run.
  public static func testCommand(
    project slug: String,
    source: ProjectSource,
    in database: CatalogDatabasePool,
    commands: CommandSourcePolicy = .deny,
    runner: CommandSourceRunning = ShellCommandRunner(),
    now: Date = Date(),
    recordRun: Bool = true
  ) throws -> Int {
    let sourceName = "\(slug)/\(source.label)"
    let runID: Int64? =
      recordRun
      ? try RunLog.start(
        kind: .commandTest,
        dryRun: false,
        params: ActivityRunParams(subject: sourceName, project: slug),
        in: database,
        now: now
      )
      : nil
    if let runID {
      try RunLog.append(
        .activityStarted(ActivityStartedEvent(subject: sourceName)), to: runID, in: database, now: now)
    }
    do {
      let result = try scan(
        project: slug, in: database, only: source, commands: commands, runner: runner)
      let refs = result.document.refs.count
      if let runID {
        try RunLog.append(
          [
            .scanSourceFinished(
              ScanSourceFinishedEvent(source: sourceName, files: result.files, refs: refs)),
            .activityFinished(ActivityFinishedEvent(detail: scanCountLabel(refs, "ref"))),
          ],
          to: runID,
          in: database,
          now: now
        )
        try RunLog.finish(
          runID,
          state: .finished,
          summary: ScanRunSummary(files: result.files, refs: refs, warnings: 0, errors: 0),
          in: database,
          now: now
        )
      }
      return refs
    } catch {
      if let runID {
        let message = String(describing: error)
        _ = try? RunLog.append(
          [
            .scanFailed(ScanFailedEvent(source: sourceName, error: message)),
            .activityFinished(ActivityFinishedEvent(detail: message, failed: true)),
          ],
          to: runID,
          in: database,
          now: now
        )
        try? RunLog.finish(
          runID,
          state: .failed,
          summary: ScanRunSummary(errors: 1),
          in: database,
          now: now
        )
      }
      throw error
    }
  }

  private static func recordScanWarning(
    project slug: String,
    source: String,
    message: String,
    files: Int,
    stats: [SourceScanStat],
    in database: CatalogDatabasePool,
    now: Date
  ) throws -> Int64 {
    let runID = try RunLog.start(
      kind: .scan, dryRun: false, params: ActivityRunParams(subject: slug), in: database, now: now)
    var events: [RunEvent] = [.activityStarted(ActivityStartedEvent(subject: slug))]
    events.reserveCapacity(stats.count + 3)
    for stat in stats {
      events.append(
        .scanSourceFinished(
          ScanSourceFinishedEvent(source: "\(slug)/\(stat.label)", files: stat.files, refs: stat.refs)))
    }
    events.append(.scanWarning(ScanWarningEvent(source: source, message: message)))
    events.append(.activityFinished(ActivityFinishedEvent(detail: message, hasIssues: true)))
    try RunLog.append(events, to: runID, in: database, now: now)
    try RunLog.finish(
      runID,
      state: .finished,
      summary: ScanRunSummary(files: files, refs: 0, warnings: 1, errors: 0),
      in: database,
      now: now
    )
    return runID
  }

  private static func recordScanFailure(
    project slug: String,
    failingSource: String,
    error: String,
    files: Int,
    stats: [SourceScanStat],
    in database: CatalogDatabasePool,
    now: Date
  ) throws -> Int64 {
    let runID = try RunLog.start(
      kind: .scan, dryRun: false, params: ActivityRunParams(subject: slug), in: database, now: now)
    var events: [RunEvent] = [.activityStarted(ActivityStartedEvent(subject: slug))]
    events.reserveCapacity(stats.count + 3)
    for stat in stats {
      events.append(
        .scanSourceFinished(
          ScanSourceFinishedEvent(source: "\(slug)/\(stat.label)", files: stat.files, refs: stat.refs)))
    }
    events.append(.scanFailed(ScanFailedEvent(source: failingSource, error: error)))
    events.append(.activityFinished(ActivityFinishedEvent(detail: error, failed: true)))
    try RunLog.append(events, to: runID, in: database, now: now)
    try RunLog.finish(
      runID,
      state: .failed,
      summary: ScanRunSummary(files: files, refs: 0, warnings: 0, errors: 1),
      in: database,
      now: now
    )
    return runID
  }

  private static func scanCountLabel(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
  }

  /// Scans the project's sources against every backend's current and
  /// retired prefixes.
  /// `progress` gets the running count of files read, after each one.
  /// Command sources run only when `commands` allows them; by default none
  /// is, and a project that has one fails with `commandNotAllowed`.
  /// `only` reads that one source in place of the project's stored ones, to
  /// try it out.
  public static func scan(
    project slug: String,
    in database: CatalogDatabasePool,
    only source: ProjectSource? = nil,
    commands: CommandSourcePolicy = .deny,
    runner: CommandSourceRunning = ShellCommandRunner(),
    progress: (@Sendable (Int) -> Void)? = nil
  ) throws -> UsageScanResult {
    let (settings, backends) = try database.read { db in
      guard let project = try Project.filter(Column("slug") == slug).fetchOne(db) else {
        throw CatalogConfigurationError.projectNotFound(slug)
      }
      let backends = try Backend.order(Column("id")).fetchAll(db).map { backend in
        UsageScanBackend(
          backend: backend,
          retiredPrefixes: try CatalogDomains.oldPrefixes(backendID: backend.id ?? -1, in: db))
      }
      return (ProjectSettings(meta: project.meta), backends)
    }
    return try scan(
      project: slug, sources: source.map { [$0] } ?? settings.sources, backends: backends,
      databasePath: DBLocation.path(of: database), commands: commands,
      runner: runner, progress: progress)
  }

  /// `databasePath` is the open catalog's, for command sources.
  public static func scan(
    project slug: String,
    sources: [ProjectSource],
    backends: [UsageScanBackend],
    databasePath: String? = nil,
    commands: CommandSourcePolicy = .deny,
    runner: CommandSourceRunning = ShellCommandRunner(),
    progress: (@Sendable (Int) -> Void)? = nil
  ) throws -> UsageScanResult {
    try scanWithStats(
      project: slug,
      sources: sources,
      backends: backends,
      databasePath: databasePath,
      commands: commands,
      runner: runner,
      progress: progress
    )
  }

  private static func scanWithStats(
    project slug: String,
    sources: [ProjectSource],
    backends: [UsageScanBackend],
    databasePath: String?,
    commands: CommandSourcePolicy,
    runner: CommandSourceRunning,
    progress: (@Sendable (Int) -> Void)?,
    onSourceCompleted: ((SourceScanStat) -> Void)? = nil,
    onSourceFailed: ((String) -> Void)? = nil
  ) throws -> UsageScanResult {
    guard !sources.isEmpty else { throw UsageScanError.noSources(slug) }
    // Asked before anything is read or run, so one command that is not
    // allowed keeps the others from running too.
    for source in sources where source.kind == .command && !commands.allows(source, in: slug) {
      onSourceFailed?(source.label)
      throw CommandSourceError.commandNotAllowed(label: source.label)
    }

    let compiledDomains = URLResolver.CompiledDomains(backends: backends)
    var references = Set<UsageReference.Identity>()
    var files = 0
    var skipped = 0
    var revisions: [String] = []
    let progressCounter = progress.map { ProgressCounter($0) }

    for source in sources {
      if source.kind == .command {
        let output: CommandSourceOutput
        do {
          output = try commandOutput(
            of: source, project: slug, backends: backends, databasePath: databasePath,
            runner: runner)
        } catch {
          onSourceFailed?(source.label)
          throw error
        }
        let prefix = source.label + "/"
        var sourceRefs = Set<UsageReference.Identity>()
        for item in output.references where keeps(item.rawURL, compiledDomains: compiledDomains) {
          let identity = UsageReference.Identity(
            sourceReference: prefix + item.sourceReference.precomposedStringWithCanonicalMapping,
            rawURL: item.rawURL, kind: item.kind)
          references.insert(identity)
          sourceRefs.insert(identity)
        }
        if let revision = output.sourceRevision {
          revisions.append("\(source.label):\(revision)")
        }
        onSourceCompleted?(SourceScanStat(label: source.label, files: 0, refs: sourceRefs.count))
        continue
      }
      let root = URL(fileURLWithPath: source.path, isDirectory: true)
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        onSourceFailed?(source.label)
        throw UsageScanError.sourceNotFound(label: source.label, path: source.path)
      }

      var sourceFiles = 0
      var sourceRefs = Set<UsageReference.Identity>()
      do {
        let walked = try walkFiles(root, source: source)
        let cacheURL = UsageScanCache.cacheFileURL(
          sourceRootPath: root.path,
          include: source.effectiveInclude,
          exclude: source.exclude)
        var cache = cacheURL.map(UsageScanCache.load(from:)) ?? UsageScanCache()
        let existingEntries = cache.entries

        let workerCount: Int
        if walked.count >= 16 {
          workerCount = min(
            min(8, max(2, ProcessInfo.processInfo.activeProcessorCount)),
            walked.count)
        } else {
          workerCount = 1
        }

        let resultsLock = NSLock()
        var workerResults = [WorkerScanResult?](repeating: nil, count: workerCount)

        if workerCount == 1 {
          workerResults[0] = scanChunk(
            walked[...],
            sourceLabel: source.label,
            compiledDomains: compiledDomains,
            existingCache: existingEntries,
            progressCounter: progressCounter)
        } else {
          let chunkSize = (walked.count + workerCount - 1) / workerCount
          DispatchQueue.concurrentPerform(iterations: workerCount) { workerIndex in
            let start = workerIndex * chunkSize
            guard start < walked.count else { return }
            let end = min(start + chunkSize, walked.count)
            let chunkResult = scanChunk(
              walked[start..<end],
              sourceLabel: source.label,
              compiledDomains: compiledDomains,
              existingCache: existingEntries,
              progressCounter: progressCounter)
            resultsLock.withLock {
              workerResults[workerIndex] = chunkResult
            }
          }
        }

        for result in workerResults {
          if let error = result?.error {
            throw error
          }
        }

        var cacheDirty = false
        var newCacheEntries: [String: UsageScanCache.CachedFileEntry]? =
          cacheURL != nil ? Dictionary(minimumCapacity: walked.count) : nil

        for case let result? in workerResults {
          files += result.files
          sourceFiles += result.files
          skipped += result.skipped
          for identity in result.identities {
            references.insert(identity)
            sourceRefs.insert(identity)
          }
          if result.hadMiss {
            cacheDirty = true
          }
          if var dict = newCacheEntries {
            for (path, entry) in result.cacheEntries {
              dict[path] = entry
            }
            newCacheEntries = dict
          }
        }

        if let cacheURL, let newCacheEntries {
          if !cacheDirty && newCacheEntries.count != existingEntries.count {
            cacheDirty = true
          }
          if cacheDirty {
            cache.entries = newCacheEntries
            cache.save(to: cacheURL)
          }
        }
      } catch {
        onSourceFailed?(source.label)
        throw error
      }
      if let revision = gitRevision(root) {
        revisions.append("\(source.label):\(revision)")
      }
      onSourceCompleted?(SourceScanStat(label: source.label, files: sourceFiles, refs: sourceRefs.count))
    }
    let refs = references.sorted {
      ($0.sourceReference, $0.rawURL, $0.kind) < ($1.sourceReference, $1.rawURL, $1.kind)
    }.map { UsageReference(rawURL: $0.rawURL, sourceReference: $0.sourceReference, kind: $0.kind) }
    let coverage = sources.flatMap { source in
      source.kind == .command
        ? ["\(source.label)/*"] : source.effectiveInclude.map { "\(source.label)/\($0)" }
    }
    return UsageScanResult(
      document: UsageDocument(
        project: slug,
        sourceRevision: revisions.isEmpty ? nil : revisions.joined(separator: ","),
        coverage: coverage,
        refs: refs),
      files: files,
      skipped: skipped)
  }

  private final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let callback: @Sendable (Int) -> Void

    init(_ callback: @escaping @Sendable (Int) -> Void) {
      self.callback = callback
    }

    func increment() {
      let current = lock.withLock {
        count += 1
        return count
      }
      callback(current)
    }
  }

  private struct WorkerScanResult: Sendable {
    var files: Int = 0
    var skipped: Int = 0
    var identities: [UsageReference.Identity] = []
    var cacheEntries: [(String, UsageScanCache.CachedFileEntry)] = []
    var hadMiss: Bool = false
    var error: Error?
  }

  private static func scanChunk(
    _ filesSlice: ArraySlice<WalkedFile>,
    sourceLabel: String,
    compiledDomains: URLResolver.CompiledDomains,
    existingCache: [String: UsageScanCache.CachedFileEntry],
    progressCounter: ProgressCounter?
  ) -> WorkerScanResult {
    var result = WorkerScanResult()
    result.cacheEntries.reserveCapacity(filesSlice.count)

    for file in filesSlice {
      var st = stat()
      guard lstat(file.url.path, &st) == 0 else {
        let code = Int(errno)
        let posixError = NSError(domain: NSPOSIXErrorDomain, code: code)
        result.error = UsageScanError.unreadable(
          path: file.url.path, reason: posixError.localizedDescription)
        return result
      }
      let mtimeSec = Int64(st.st_mtimespec.tv_sec)
      let mtimeNsec = Int64(st.st_mtimespec.tv_nsec)
      let byteSize = Int64(st.st_size)
      let inode = UInt64(st.st_ino)

      let entry: UsageScanCache.CachedFileEntry
      if let cached = existingCache[file.relativePath],
        cached.matches(mtimeSec: mtimeSec, mtimeNsec: mtimeNsec, byteSize: byteSize, inode: inode)
      {
        entry = cached
      } else {
        result.hadMiss = true
        if byteSize > Int64(maximumFileSize) {
          entry = UsageScanCache.CachedFileEntry(
            mtimeSec: mtimeSec, mtimeNsec: mtimeNsec, byteSize: byteSize, inode: inode,
            skipped: true, urls: [])
        } else {
          let data: Data
          do {
            data = try Data(contentsOf: file.url)
          } catch {
            result.error = UsageScanError.unreadable(
              path: file.url.path, reason: error.localizedDescription)
            return result
          }
          let isBinary = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            let probe = min(raw.count, binaryProbeLength)
            return probe > 0 && memchr(base, 0, probe) != nil
          }
          if isBinary {
            entry = UsageScanCache.CachedFileEntry(
              mtimeSec: mtimeSec, mtimeNsec: mtimeNsec, byteSize: byteSize, inode: inode,
              skipped: true, urls: [])
          } else {
            let extracted = extractURLsFromUTF8Bytes(data)
            entry = UsageScanCache.CachedFileEntry(
              mtimeSec: mtimeSec, mtimeNsec: mtimeNsec, byteSize: byteSize, inode: inode,
              skipped: false, urls: extracted)
          }
        }
      }

      result.cacheEntries.append((file.relativePath, entry))
      if entry.skipped {
        result.skipped += 1
        continue
      }
      result.files += 1
      progressCounter?.increment()
      if !entry.urls.isEmpty {
        let kind = kind(forPath: file.relativePath)
        let prefix = "\(sourceLabel)/\(file.relativePath.precomposedStringWithCanonicalMapping)#L"
        for item in entry.urls where keeps(item.rawURL, compiledDomains: compiledDomains) {
          result.identities.append(
            UsageReference.Identity(
              sourceReference: prefix + String(item.line),
              rawURL: item.rawURL,
              kind: kind))
        }
      }
    }
    return result
  }

  /// Extracts `(1-based line, rawURL)` pairs directly from raw UTF-8 bytes,
  /// skipping decoding and line splitting entirely on files/lines without `//`.
  static func extractURLsFromUTF8Bytes(_ data: Data) -> [UsageScanCache.CachedURL] {
    guard data.count >= 2 else { return [] }
    return data.withUnsafeBytes { raw -> [UsageScanCache.CachedURL] in
      guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
      let count = raw.count
      guard let firstHit = findDoubleSlash(in: base, count: count, from: 0) else {
        return []
      }
      var results: [UsageScanCache.CachedURL] = []
      var pos = 0
      var lineNumber = 1
      var hit = firstHit
      while true {
        var lineStart = pos
        var scan = pos
        while scan < hit {
          let remaining = hit - scan
          guard let nlPtr = memchr(base.advanced(by: scan), 0x0A, remaining) else { break }
          let nlOffset = base.distance(to: nlPtr.assumingMemoryBound(to: UInt8.self))
          lineNumber += 1
          lineStart = nlOffset + 1
          scan = lineStart
        }
        let rawLineEnd: Int
        if let nlPtr = memchr(base.advanced(by: hit), 0x0A, count - hit) {
          rawLineEnd = base.distance(to: nlPtr.assumingMemoryBound(to: UInt8.self))
        } else {
          rawLineEnd = count
        }
        let contentEnd =
          (rawLineEnd > lineStart && base[rawLineEnd - 1] == 0x0D) ? rawLineEnd - 1 : rawLineEnd
        let slice = UnsafeBufferPointer(
          start: base.advanced(by: lineStart), count: contentEnd - lineStart)
        let lineString = String(decoding: slice, as: UTF8.self)
        for url in urls(in: lineString[...]) {
          results.append(UsageScanCache.CachedURL(line: lineNumber, rawURL: url))
        }
        guard rawLineEnd < count else { break }
        pos = rawLineEnd + 1
        lineNumber += 1
        guard pos < count - 1, let nextHit = findDoubleSlash(in: base, count: count, from: pos)
        else {
          break
        }
        hit = nextHit
      }
      return results
    }
  }

  static func containsDoubleSlash(_ data: Data) -> Bool {
    guard data.count >= 2 else { return false }
    return data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
      return findDoubleSlash(in: base, count: raw.count, from: 0) != nil
    }
  }

  static func findDoubleSlash(
    in base: UnsafePointer<UInt8>, count: Int, from start: Int
  ) -> Int? {
    var idx = start
    while idx < count - 1 {
      let remaining = (count - 1) - idx
      guard let ptr = memchr(base.advanced(by: idx), 0x2F, remaining) else { return nil }
      let found = base.distance(to: ptr.assumingMemoryBound(to: UInt8.self))
      if base[found + 1] == 0x2F {
        return found
      }
      idx = found + 1
    }
    return nil
  }

  // MARK: - Commands

  /// Every backend's current and retired prefixes, once each.
  static func urlPrefixes(_ backends: [UsageScanBackend]) -> [String] {
    var seen = Set<String>()
    return backends.flatMap { [$0.backend.urlPrefix] + $0.retiredPrefixes }
      .filter { seen.insert($0).inserted }
  }

  private static func commandOutput(
    of source: ProjectSource, project: String, backends: [UsageScanBackend],
    databasePath: String?, runner: CommandSourceRunning
  ) throws -> CommandSourceOutput {
    var environment = [
      "PINAX_PROJECT": project,
      "PINAX_SOURCE": source.label,
      "PINAX_URL_PREFIXES": urlPrefixes(backends).joined(separator: "\n"),
    ]
    // So that a `pinax` in the command opens this catalog, not the default.
    if let databasePath { environment["PINAX_DB"] = databasePath }
    let data = try runner.run(
      CommandSourceRequest(
        label: source.label, command: source.command,
        workingDirectory: source.workingDirectory,
        environment: environment))
    return try CommandSourceOutput.parse(data, label: source.label, project: project)
  }

  // MARK: - Walking

  struct WalkedFile: Sendable {
    let relativePath: String
    let url: URL
    let fileSize: Int?
  }

  /// The relative paths of the regular files under `root` that the source
  /// includes, sorted. Symbolic links are never followed, to files or to
  /// folders; a segment starting with `.`, `node_modules`, `dist` and
  /// `build` are always left out.
  static func walk(_ root: URL, source: ProjectSource) throws -> [String] {
    try walkFiles(root, source: source).map(\.relativePath)
  }

  static func walkFiles(_ root: URL, source: ProjectSource) throws -> [WalkedFile] {
    let includeSet = PathGlobSet(patterns: source.effectiveInclude)
    let excludeSet = PathGlobSet(patterns: source.exclude)
    var result: [WalkedFile] = []
    var pending: [String] = [""]
    let keys: [URLResourceKey] = [
      .isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey,
    ]
    let keySet = Set(keys)
    while let relative = pending.popLast() {
      let directory = relative.isEmpty ? root : root.appendingPathComponent(relative)
      let children: [URL]
      do {
        children = try FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: keys, options: [])
      } catch {
        throw UsageScanError.unreadable(path: directory.path, reason: error.localizedDescription)
      }
      var subdirs: [String] = []
      for child in children {
        let name = child.lastPathComponent
        if isBuiltInExclusion(name) { continue }
        let values = try? child.resourceValues(forKeys: keySet)
        if values?.isSymbolicLink == true { continue }
        let path = relative.isEmpty ? name : relative + "/" + name
        if values?.isDirectory == true {
          if !excludeSet.definitelyExcludesDirectory(path) {
            subdirs.append(path)
          }
        } else if values?.isRegularFile == true,
          includeSet.matches(path),
          !excludeSet.matches(path)
        {
          result.append(WalkedFile(relativePath: path, url: child, fileSize: values?.fileSize))
        }
      }
      if !subdirs.isEmpty {
        subdirs.sort()
        pending.append(contentsOf: subdirs.reversed())
      }
    }
    return result.sorted { $0.relativePath < $1.relativePath }
  }

  /// A file or folder name a source never includes, whatever its patterns.
  public static func isBuiltInExclusion(_ name: String) -> Bool {
    name.hasPrefix(".") || name == "node_modules" || name == "dist" || name == "build"
  }

  /// The file's text, decoded leniently as UTF-8, or nil when it is too
  /// large or looks binary.
  static func readText(_ url: URL) throws -> String? {
    try readData(url).map { String(decoding: $0, as: UTF8.self) }
  }

  /// The file's bytes, or nil when it is too large or looks binary.
  static func readData(_ url: URL, knownSize: Int? = nil) throws -> Data? {
    do {
      let size = try knownSize ?? (url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
      if size > maximumFileSize { return nil }
      let data = try Data(contentsOf: url)
      if data.count > maximumFileSize { return nil }
      let hasNul = data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return false }
        return memchr(base, 0, min(raw.count, binaryProbeLength)) != nil
      }
      if hasNul { return nil }
      return data
    } catch {
      throw UsageScanError.unreadable(path: url.path, reason: error.localizedDescription)
    }
  }

  public static func kind(forPath path: String) -> String {
    switch (path as NSString).pathExtension.lowercased() {
    case "md", "mdx", "markdown": return "markdown"
    case "html", "htm", "astro", "vue", "svelte", "jsx", "tsx": return "html"
    case "css", "scss": return "css"
    case "yml", "yaml": return "yaml"
    default: return "text"
    }
  }

  // MARK: - Extraction

  /// `text` split into lines at `\n` and `\r\n`, terminators left out.
  static func lines(of text: String) -> [Substring] {
    text.split(
      omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
  }

  private static let terminators: Set<Character> = ["\"", "'", "<", ">", "`", "]", "|"]
  private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?"]

  /// Every `http://`, `https://` and protocol-relative `//host/…` URL in
  /// `line`, in order.
  public static func urls(in line: Substring) -> [String] {
    urlSpans(in: line).map(\.url)
  }

  /// The URLs of `urls(in:)`, each with where it sits in the line as
  /// written.
  public static func urlSpans(in line: Substring) -> [URLSpan] {
    var result: [URLSpan] = []
    var rest = line[...]
    while let start = nextURL(in: rest, of: line) {
      // A `<…>` destination (CommonMark) runs to its `>`, spaces included,
      // and is reported as written. Unclosed, the bare rule below applies.
      if start > rest.startIndex, rest[rest.index(before: start)] == "<",
        let close = rest[start...].firstIndex(where: { $0 == ">" || $0 == "<" }),
        rest[close] == ">"
      {
        result.append(URLSpan(range: start..<close, literal: rest[start..<close], angled: true))
        rest = rest[close...]
        continue
      }
      var end = start
      var depth = 0
      while end < rest.endIndex {
        let character = rest[end]
        if character.isWhitespace || terminators.contains(character) { break }
        if character == "(" { depth += 1 }
        if character == ")" {
          if depth == 0 { break }
          depth -= 1
        }
        end = rest.index(after: end)
      }
      var url = rest[start..<end]
      while let last = url.last, trailingPunctuation.contains(last) { url = url.dropLast() }
      result.append(URLSpan(range: url.startIndex..<url.endIndex, literal: url, angled: false))
      rest = rest[end...]
    }
    return result
  }

  /// Where the next URL in `rest`, a tail of `line`, starts.
  private static func nextURL(in rest: Substring, of line: Substring) -> Substring.Index? {
    let scheme = nextScheme(in: rest)
    return nextProtocolRelative(in: rest[..<(scheme ?? rest.endIndex)], of: line) ?? scheme
  }

  /// What may stand right before a protocol-relative URL, besides
  /// whitespace and the start of the line.
  private static let openers: Set<Character> = ["\"", "'", "(", "=", "<", "[", "`"]

  /// The next `//host/` that starts a URL: after the start of the line,
  /// whitespace or an opener, with a dotted host. The `//` of `https://`, of
  /// a `// comment` and of `a//b` is none of these.
  private static func nextProtocolRelative(
    in text: Substring, of line: Substring
  ) -> Substring.Index? {
    let utf8 = text.utf8
    var idx = utf8.startIndex
    let end = utf8.endIndex
    while idx < end {
      let next = utf8.index(after: idx)
      guard next < end else { break }
      if utf8[idx] == 0x2F, utf8[next] == 0x2F {
        let start = idx
        let afterSlashes = utf8.index(after: next)
        var opens = start == line.startIndex
        if !opens {
          let before = line[line.index(before: start)]
          opens = before.isWhitespace || openers.contains(before)
        }
        // The host may run past `text`, but never past the line.
        if opens, startsWithHost(line[afterSlashes...]) { return start }
      }
      idx = next
    }
    return nil
  }

  /// Whether `text` begins with a host name that has a dot, then an
  /// optional port, then `/`.
  private static func startsWithHost(_ text: Substring) -> Bool {
    func isHostCharacter(_ character: Character) -> Bool {
      character.isASCII && (character.isLetter || character.isNumber || character == "-")
        || character == "."
    }
    let host = text.prefix(while: isHostCharacter)
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count > 1,
      labels.allSatisfy({ !$0.isEmpty && $0.first != "-" && $0.last != "-" })
    else { return false }
    var after = text[host.endIndex...]
    if after.first == ":" {
      let port = after.dropFirst().prefix(while: { $0.isASCII && $0.isNumber })
      guard !port.isEmpty else { return false }
      after = after[port.endIndex...]
    }
    return after.first == "/"
  }

  private static func nextScheme(in text: Substring) -> Substring.Index? {
    // Pure UTF-8 ASCII scan for `://` checking preceding `http`/`https`
    // case-insensitively (`HTTPS://…`) without Foundation/ICU bridging.
    let utf8 = text.utf8
    var idx = utf8.startIndex
    let end = utf8.endIndex
    var countFromStart = 0
    while idx < end {
      if utf8[idx] == 0x3A {  // ':'
        let slash1 = utf8.index(after: idx)
        if slash1 < end, utf8[slash1] == 0x2F {
          let slash2 = utf8.index(after: slash1)
          if slash2 < end, utf8[slash2] == 0x2F {
            if countFromStart >= 5 {
              let i4 = utf8.index(before: idx)
              let i3 = utf8.index(before: i4)
              let i2 = utf8.index(before: i3)
              let i1 = utf8.index(before: i2)
              let i0 = utf8.index(before: i1)
              if (utf8[i0] | 0x20) == 0x68,
                (utf8[i1] | 0x20) == 0x74,
                (utf8[i2] | 0x20) == 0x74,
                (utf8[i3] | 0x20) == 0x70,
                (utf8[i4] | 0x20) == 0x73
              {
                return i0
              }
            }
            if countFromStart >= 4 {
              let i3 = utf8.index(before: idx)
              let i2 = utf8.index(before: i3)
              let i1 = utf8.index(before: i2)
              let i0 = utf8.index(before: i1)
              if (utf8[i0] | 0x20) == 0x68,
                (utf8[i1] | 0x20) == 0x74,
                (utf8[i2] | 0x20) == 0x74,
                (utf8[i3] | 0x20) == 0x70
              {
                return i0
              }
            }
          }
        }
      }
      idx = utf8.index(after: idx)
      countFromStart += 1
    }
    return nil
  }

  /// The keep rule: the URL resolves under a backend's current or
  /// retired prefix, or its path ends in an image extension.
  public static func keeps(_ url: String, backends: [UsageScanBackend]) -> Bool {
    keeps(url, compiledDomains: URLResolver.CompiledDomains(backends: backends))
  }

  static func keeps(_ url: String, compiledDomains: URLResolver.CompiledDomains) -> Bool {
    if compiledDomains.contains(url) {
      return true
    }
    return hasImageExtension(url)
  }

  private static func hasImageExtension(_ url: String) -> Bool {
    let utf8 = url.utf8
    return utf8.withContiguousStorageIfAvailable { buf -> Bool in
      let count = buf.count
      guard count >= 5 else { return false }
      var afterScheme: Int?
      if buf[0] == 0x2F, buf[1] == 0x2F {
        afterScheme = 2
      } else {
        var i = 0
        while i + 2 < count {
          if buf[i] == 0x3A, buf[i + 1] == 0x2F, buf[i + 2] == 0x2F {
            afterScheme = i + 3
            break
          }
          i += 1
        }
      }
      guard let bodyStart = afterScheme else { return false }
      var end = count
      var firstSlash: Int?
      for idx in bodyStart..<count {
        let b = buf[idx]
        if b == 0x3F || b == 0x23 {  // '?' or '#'
          end = idx
          break
        }
        if firstSlash == nil, b == 0x2F {
          firstSlash = idx
        }
      }
      guard let slash = firstSlash, slash + 1 < end else { return false }
      var last = end
      while last > slash + 1, buf[last - 1] == 0x2F {
        last -= 1
      }
      guard last > slash + 1 || buf[last - 1] != 0x2F else { return false }
      var dot: Int?
      var scan = last - 1
      while scan > slash {
        let b = buf[scan]
        if b == 0x2F { break }
        if b == 0x2E {
          dot = scan
          break
        }
        scan -= 1
      }
      guard let dotIdx = dot else { return false }
      let extStart = dotIdx + 1
      let extLen = last - extStart
      guard extLen > 0, extLen <= 8 else { return false }
      var lowered = [UInt8]()
      lowered.reserveCapacity(extLen)
      for i in extStart..<last {
        let b = buf[i]
        lowered.append((b >= 0x41 && b <= 0x5A) ? (b + 32) : b)
      }
      return imageExtensions.contains(String(decoding: lowered, as: UTF8.self))
    } ?? hasImageExtensionFallback(url)
  }

  private static func hasImageExtensionFallback(_ url: String) -> Bool {
    let separator = URLResolver.isProtocolRelative(url) ? "//" : "://"
    guard let scheme = url.range(of: separator) else { return false }
    let afterScheme = url[scheme.upperBound...]
    let beforeQuery = afterScheme.prefix { $0 != "?" && $0 != "#" }
    guard let slash = beforeQuery.firstIndex(of: "/") else { return false }
    let name = beforeQuery[beforeQuery.index(after: slash)...].split(separator: "/").last ?? ""
    guard let dot = name.lastIndex(of: ".") else { return false }
    return imageExtensions.contains(name[name.index(after: dot)...].lowercased())
  }

  // MARK: - Revision

  /// The commit `HEAD` names in `root/.git`, read from the files directly
  /// (no `git` process): a detached sha, a loose ref, or a `packed-refs`
  /// line. Nil when `.git` is not a folder (a worktree) or nothing resolves.
  public static func gitRevision(_ root: URL) -> String? {
    let git = root.appendingPathComponent(".git", isDirectory: true)
    guard let head = try? String(contentsOf: git.appendingPathComponent("HEAD"), encoding: .utf8)
    else { return nil }
    let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("ref: ") else { return isSHA(trimmed) ? trimmed : nil }
    let ref = String(trimmed.dropFirst("ref: ".count))
    if let loose = try? String(contentsOf: git.appendingPathComponent(ref), encoding: .utf8) {
      let sha = loose.trimmingCharacters(in: .whitespacesAndNewlines)
      if isSHA(sha) { return sha }
    }
    guard
      let packed = try? String(
        contentsOf: git.appendingPathComponent("packed-refs"), encoding: .utf8)
    else { return nil }
    for line in packed.split(separator: "\n") {
      let parts = line.split(separator: " ")
      if parts.count == 2, parts[1] == ref, isSHA(String(parts[0])) { return String(parts[0]) }
    }
    return nil
  }

  private static func isSHA(_ text: String) -> Bool {
    (text.count == 40 || text.count == 64) && text.allSatisfy(\.isHexDigit)
  }
}

/// One URL as `UsageScanner.urlSpans(in:)` found it: where it sits in the
/// line, the text as written, and the URL that text decodes to (`&amp;`
/// read as `&`). `angled` marks a `<…>` destination; `range` and `literal`
/// leave the brackets out. `protocolRelative` marks a URL written without
/// a scheme; `literal` and `url` keep it that way.
public struct URLSpan: Equatable, Sendable {
  public let range: Range<Substring.Index>
  public let literal: String
  public let url: String
  public let angled: Bool
  public var protocolRelative: Bool { URLResolver.isProtocolRelative(url) }

  init(range: Range<Substring.Index>, literal: Substring, angled: Bool) {
    self.range = range
    let raw = String(literal)
    self.literal = raw
    if raw.utf8.contains(UInt8(ascii: "&")) {
      self.url = raw.replacingOccurrences(of: "&amp;", with: "&")
    } else {
      self.url = raw
    }
    self.angled = angled
  }
}

extension UsageReference {
  struct Identity: Hashable {
    let sourceReference: String
    let rawURL: String
    let kind: String
  }
}

import CatalogCore
import CoreServices
import Foundation

/// Watches the source folders of the projects that rescan on changes, one
/// stream per project and folder source. A change counts only when the scan
/// would read the file; a burst of changes becomes one request to rescan the
/// whole project. A folder that is not there is not watched and is reported
/// once, until it has been seen again.
@MainActor
final class SourceWatcher {
  /// Everything that decides a stream and its filter.
  struct Watch: Hashable, Sendable {
    var project: String
    var label: String
    var path: String
    var include: [String]
    var exclude: [String]
  }

  private struct Running {
    var stream: FolderEventStream
    /// The folder as events spell it, with symbolic links resolved.
    var root: String
  }

  private final class DeliveryObserverState: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false

    func setEnabled(_ value: Bool) { lock.withLock { enabled = value } }
    var isEnabled: Bool { lock.withLock { enabled } }
  }

  private let clock: ScanClock
  private let onChange: (String) -> Void
  private let onMissing: (String, UsageScanError) -> Void
  private let filterQueue = DispatchQueue(label: "PinaxUI.SourceWatcher.filter", qos: .utility)
  private let deliveryObserverState = DeliveryObserverState()
  private var wanted: [Watch] = []
  private var running: [Watch: Running] = [:]
  private var reportedMissing: Set<Watch> = []
  private var debouncers: [String: ScanDebouncer] = [:]

  private(set) var streamStartCount = 0
  private(set) var mainActorForwardCount = 0

  /// The paths of every delivery, before filtering.
  var onDelivery: (([String]) -> Void)? {
    didSet { deliveryObserverState.setEnabled(onDelivery != nil) }
  }

  init(
    clock: ScanClock, onChange: @escaping (String) -> Void,
    onMissing: @escaping (String, UsageScanError) -> Void
  ) {
    self.clock = clock
    self.onChange = onChange
    self.onMissing = onMissing
  }

  var watched: Set<Watch> { Set(running.keys) }

  func isPending(project: String) -> Bool { debouncers[project]?.isPending == true }

  /// Brings the streams in line with the projects: unchanged watches keep
  /// theirs, and a folder that has come back is watched again.
  func update(_ projects: [AutoScanProject]) {
    let newWanted = projects.filter(\.autoScan.watch).flatMap { project in
      project.sources.filter { $0.kind == .folder }.map {
        Watch(
          project: project.slug, label: $0.label, path: $0.path, include: $0.effectiveInclude,
          exclude: $0.exclude)
      }
    }
    // Skip restarting/checking streams when watched folders and glob patterns haven't changed
    // and all expected streams are already running for existing folders.
    if newWanted == wanted,
      running.count == newWanted.count,
      reportedMissing.isEmpty,
      newWanted.allSatisfy({ running[$0] != nil && Self.folderExists($0.path) })
    {
      return
    }
    wanted = newWanted
    let keep = Set(wanted)
    running = running.filter { keep.contains($0.key) }
    reportedMissing.formIntersection(keep)
    let watchedProjects = Set(wanted.map(\.project))
    for (project, debouncer) in debouncers where !watchedProjects.contains(project) {
      debouncer.cancel()
      debouncers[project] = nil
    }
    for watch in wanted {
      if !Self.folderExists(watch.path) {
        lose(watch)
      } else if running[watch] == nil {
        start(watch)
      }
    }
  }

  private func start(_ watch: Watch) {
    let root = Self.resolved(watch.path)
    let includeSet = PathGlobSet(patterns: watch.include)
    let excludeSet = PathGlobSet(patterns: watch.exclude)
    let observerState = deliveryObserverState
    guard
      let stream = FolderEventStream(
        path: root, queue: filterQueue,
        deliver: { [weak self] events in
          let exists = Self.folderExists(watch.path)
          let rootChanged = events.contains { $0.has(kFSEventStreamEventFlagRootChanged) }
          let matched =
            exists
            && (rootChanged
              || events.contains {
                Self.isRelevant($0, under: root, includeSet: includeSet, excludeSet: excludeSet)
              })
          let reportsDelivery = observerState.isEnabled
          guard !exists || rootChanged || matched || reportsDelivery else { return }
          let deliveredPaths = reportsDelivery ? events.map(\.path) : []
          Task { @MainActor [weak self] in
            self?.receiveFiltered(
              deliveredPaths: deliveredPaths, exists: exists, rootChanged: rootChanged,
              matched: matched, for: watch)
          }
        })
    else { return }
    streamStartCount += 1
    running[watch] = Running(stream: stream, root: root)
    reportedMissing.remove(watch)
  }

  /// Stops watching a folder that is gone, and reports it the first time.
  /// A rescan still waiting out its quiet period is dropped with it:
  /// removing a folder reports its files too.
  private func lose(_ watch: Watch) {
    if running.removeValue(forKey: watch) != nil { debouncers[watch.project]?.cancel() }
    guard reportedMissing.insert(watch).inserted else { return }
    onMissing(watch.project, .sourceNotFound(label: watch.label, path: watch.path))
  }

  private func receiveFiltered(
    deliveredPaths: [String], exists: Bool, rootChanged: Bool, matched: Bool, for watch: Watch
  ) {
    mainActorForwardCount += 1
    defer {
      if !deliveredPaths.isEmpty { onDelivery?(deliveredPaths) }
    }
    guard running[watch] != nil else { return }
    guard exists else {
      lose(watch)
      return
    }
    if rootChanged {
      // Replaced by another folder at the same path.
      running[watch] = nil
      start(watch)
    }
    if rootChanged || matched {
      debouncer(for: watch.project).noteChange()
    }
  }

  private func debouncer(for project: String) -> ScanDebouncer {
    if let debouncer = debouncers[project] { return debouncer }
    let debouncer = ScanDebouncer(clock: clock) { [weak self] in self?.fire(project) }
    debouncers[project] = debouncer
    return debouncer
  }

  private func fire(_ project: String) {
    // A folder that vanished during the quiet period is reported as
    // missing rather than scanned.
    let vanished = wanted.filter {
      $0.project == project && running[$0] != nil && !Self.folderExists($0.path)
    }
    guard vanished.isEmpty else {
      vanished.forEach(lose)
      return
    }
    onChange(project)
  }

  /// Whether an event could change what a scan of the source reads: the
  /// scanner's own exclusions and the source's patterns decide, as they do
  /// when it walks the folder.
  static func isRelevant(_ event: FolderEvent, under root: String, watch: Watch) -> Bool {
    isRelevant(
      event, under: root,
      includeSet: PathGlobSet(patterns: watch.include),
      excludeSet: PathGlobSet(patterns: watch.exclude))
  }

  nonisolated static func isRelevant(
    _ event: FolderEvent, under root: String, includeSet: PathGlobSet, excludeSet: PathGlobSet
  ) -> Bool {
    // The system lost track of the details.
    if event.has(kFSEventStreamEventFlagMustScanSubDirs) { return true }
    let prefix = root.hasSuffix("/") ? root : root + "/"
    guard event.path.hasPrefix(prefix) else { return false }
    let relative = String(event.path.dropFirst(prefix.count))
    let names = relative.split(separator: "/").map(String.init)
    guard !names.isEmpty, !names.contains(where: UsageScanner.isBuiltInExclusion) else {
      return false
    }
    if event.has(kFSEventStreamEventFlagItemIsSymlink) { return false }
    if event.has(kFSEventStreamEventFlagItemIsDir) {
      // A folder moved in or out brings no events for its files.
      return
        (event.has(kFSEventStreamEventFlagItemRenamed)
        || event.has(kFSEventStreamEventFlagItemRemoved))
        && !excludeSet.matches(relative)
    }
    return includeSet.matches(relative)
      && !excludeSet.matches(relative)
  }

  nonisolated private static func folderExists(_ path: String) -> Bool {
    ProjectSettingsModel.folderExists(path)
  }

  private static func resolved(_ path: String) -> String {
    guard let pointer = realpath(path, nil) else { return path }
    defer { free(pointer) }
    return String(cString: pointer)
  }
}

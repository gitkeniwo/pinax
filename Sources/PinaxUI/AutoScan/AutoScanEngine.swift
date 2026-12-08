import Foundation
import GRDB

/// The watcher and the schedule over one catalog. Both only ask for scans;
/// `UsageSyncModel` runs them.
@MainActor
final class AutoScanEngine {
  private(set) var watcher: SourceWatcher!
  private var scheduler: ScanScheduler!
  private let database: DatabasePool
  private weak var usageSync: UsageSyncModel?
  /// What came up while paused, by project; nil while running.
  private var held: [String: UsageAutoScanReason]?

  init(
    database: DatabasePool, usageSync: UsageSyncModel, clock: ScanClock,
    wakeNotifications: NotificationCenter
  ) {
    self.database = database
    self.usageSync = usageSync
    watcher = SourceWatcher(
      clock: clock,
      onChange: { [weak self] project in self?.request(project, reason: .watch) },
      onMissing: { [weak usageSync] project, error in
        usageSync?.reportAutomaticFailure(project: project, message: error.description)
      })
    scheduler = ScanScheduler(
      clock: clock, wakeNotifications: wakeNotifications,
      // Each check also reads what changed outside the app, and watches a
      // folder that has come back.
      projects: { [weak self] in self?.reload() ?? [] },
      asyncProjects: { [weak self] in await self?.reloadAsync() ?? [] },
      onDue: { [weak self] project, reason in self?.request(project, reason: reason) })
  }

  func start() {
    Task { @MainActor [weak self] in
      await self?.startAsync()
    }
  }

  func startAsync() async {
    let projects = await reloadAsync()
    await scheduler.startAsync(initialProjects: projects)
  }

  var isPaused: Bool { held != nil }

  /// Asks for no scan until `resume`, which makes up for what came up
  /// meanwhile. A scan already running or in line goes on.
  func pause() {
    if held == nil { held = [:] }
  }

  func resume() {
    guard let held else { return }
    self.held = nil
    for (project, reason) in held.sorted(by: { $0.key < $1.key }) {
      request(project, reason: reason)
    }
  }

  private func request(_ project: String, reason: UsageAutoScanReason) {
    Task {
      // Asked here, not before the task: a pause may come in between.
      guard held == nil else {
        held?[project] = reason
        return
      }
      await usageSync?.scanAutomatically(project: project, reason: reason)
    }
  }

  /// Reads the projects again and rebuilds what is watched. A catalog that
  /// cannot be read leaves the watches as they are.
  @discardableResult
  func reload() -> [AutoScanProject] {
    guard let projects = try? AutoScanProject.load(from: database) else { return [] }
    watcher.update(projects)
    return projects
  }

  /// Asynchronous variant that loads `AutoScanProject` rows off `@MainActor`.
  @discardableResult
  func reloadAsync() async -> [AutoScanProject] {
    let database = self.database
    guard let projects = try? await Task.detached(priority: .utility, operation: {
      try AutoScanProject.load(from: database)
    }).value else { return [] }
    watcher.update(projects)
    return projects
  }
}

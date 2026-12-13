import AppKit
import CatalogCore
import Foundation

/// What the activity panel reads:
/// `ReadOnlyCatalog`, or a counting double in tests.
public protocol RunLogReading: Sendable {
  func runs(limit: Int) async throws -> [RunRecord]
  func runs(query: RunQuery) async throws -> [RunRecord]
  func runEvents(of runID: Int64, after seq: Int) async throws -> [RunEventRecord]
}

extension RunLogReading {
  public func runs(query: RunQuery) async throws -> [RunRecord] {
    try await runs(limit: query.limit ?? ActivityPanelModel.runLimit)
  }
}

extension ReadOnlyCatalog: RunLogReading {}

/// The panel's log view: Events or Raw.
public enum ActivityLogView: String, CaseIterable, Sendable {
  case events, raw

  public var title: String { self == .events ? "Events" : "Raw" }
}

/// Export format for a single run's log.
public enum ActivityExportFormat: String, CaseIterable, Sendable {
  case text
  case jsonl

  public var title: String {
    switch self {
    case .text: return "Text (.log)"
    case .jsonl: return "JSONL (.jsonl)"
    }
  }

  public var fileExtension: String {
    switch self {
    case .text: return "log"
    case .jsonl: return "jsonl"
    }
  }
}

/// Parameters passed to the export save-panel handler (and test doubles).
public struct ActivityExportRequest: Equatable, Sendable {
  public let run: RunRecord
  public let events: [RunEventRecord]
  public let initialFormat: ActivityExportFormat
  public let suggestedFilename: String

  public init(
    run: RunRecord,
    events: [RunEventRecord],
    initialFormat: ActivityExportFormat,
    suggestedFilename: String
  ) {
    self.run = run
    self.events = events
    self.initialFormat = initialFormat
    self.suggestedFilename = suggestedFilename
  }

  /// Renders the full run's content for `format`, ignoring any active log filters.
  public func renderedContent(for format: ActivityExportFormat, timeZone: TimeZone = .current) -> String {
    switch format {
    case .text: return RunLog.exportText(run: run, events: events, timeZone: timeZone)
    case .jsonl: return RunLog.exportJSONL(events: events)
    }
  }
}

/// One count of the log header, in place of metric cards.
public struct ActivityTally: Equatable, Sendable {
  public enum Kind: String, Sendable {
    case uploaded, reused, skipped, filesChanged, failed
    case checked, missing, inUse, unverified
    case deleted
    case files, refs, warnings
    case optimized
    case compressed

    public var help: String {
      switch self {
      case .uploaded: return "Uploaded"
      case .reused: return "Reused from the library"
      case .skipped: return "Skipped"
      case .filesChanged: return "Files changed"
      case .failed: return "Failed"
      case .checked: return "Checked"
      case .missing: return "Missing from bucket"
      case .inUse: return "In use: still linked from documents"
      case .unverified: return "Could not verify"
      case .deleted: return "Deleted from bucket"
      case .files: return "Files scanned"
      case .refs: return "References found"
      case .warnings: return "Warnings"
      case .optimized: return "Optimized"
      case .compressed: return "Compressed"
      }
    }
  }

  public let kind: Kind
  public let count: Int
}

/// Three-layer log header title without dot or dash separators:
/// Action (primary semibold), subject (secondary), subtitle (tertiary).
public struct ActivityHeaderTitle: Equatable, Sendable {
  public let action: String
  public let subject: String?
  public let subtitle: String?

  public var fullText: String {
    [action, subject, subtitle]
      .compactMap { $0?.isEmpty == false ? $0 : nil }
      .joined(separator: " ")
  }
}

/// Corner radii for a selected log row so adjacent selected rows merge
/// into a single continuous rounded block.
public struct SelectionCorners: Equatable, Sendable {
  public static let radius: CGFloat = 5

  public let top: CGFloat
  public let bottom: CGFloat

  public init(top: CGFloat, bottom: CGFloat) {
    self.top = top
    self.bottom = bottom
  }
}

/// A run-list row.
public struct ActivityRunRow: Equatable, Identifiable, Sendable {
  public let id: Int64
  public let action: String
  public let subject: String?
  /// Daily upload coalesced count capsule, nil for other runs.
  public let countBadge: Int?
  public let isPreview: Bool
  public let isCancelled: Bool
  public let time: String
  public let state: RunState
  /// Finished but with skips, failures or errors: the orange !.
  public let hasWarnings: Bool

  /// Full readable name for tooltips and accessibility (no `·` separators).
  public var name: String {
    var parts = [action]
    if let subject, !subject.isEmpty { parts.append(subject) }
    if let countBadge { parts.append("(\(countBadge))") }
    if isCancelled { parts.append("Cancelled") }
    else if isPreview { parts.append("Preview") }
    return parts.joined(separator: " ")
  }
}

/// A run of log rows under one heading; nil when the run
/// has none (no run selected or daily upload).
public struct ActivityLogSection: Equatable, Sendable {
  public let title: String?
  public var records: [RunEventRecord]
}

public struct ActivityRunGroup: Equatable, Sendable {
  public let title: String
  public let rows: [ActivityRunRow]
}

/// The activity panel, one per window. It reads the `run`
/// table; while open it polls every two seconds for runs other processes
/// write, and never while closed.
@MainActor
public final class ActivityPanelModel: ObservableObject {
  public nonisolated static let runLimit = 200
  public nonisolated static let eventPageSize = 200

  @Published public private(set) var runs: [RunRecord] = [] {
    didSet {
      decodedRuns = runs.map(Self.decodeRunMeta)
      runsRevision &+= 1
      cachedGroups = nil
    }
  }
  private var runsRevision = 0
  private var decodedRuns: [DecodedRunMeta] = []
  private var cachedGroups: (revision: Int, day: Date, groups: [ActivityRunGroup])?
  /// Whether at least one run exists in the database regardless of active run filters.
  @Published public private(set) var hasAnyRuns = false
  @Published public var selectedRunID: Int64? {
    didSet {
      guard oldValue != selectedRunID else { return }
      events = []
      visibleEventLimit = Self.eventPageSize
      invalidateEventCache()
      selectedLines = []
      lineAnchor = nil
      changesDiff = nil
      Task { await loadEvents() }
    }
  }
  @Published public private(set) var events: [RunEventRecord] = [] {
    didSet { invalidateEventCache() }
  }
  @Published public private(set) var visibleEventLimit = eventPageSize
  @Published public var logView: ActivityLogView = .events {
    didSet {
      guard oldValue != logView else { return }
      visibleEventLimit = Self.eventPageSize
    }
  }
  @Published public var warningsOnly = false {
    didSet {
      guard oldValue != warningsOnly else { return }
      visibleEventLimit = Self.eventPageSize
      invalidateEventCache()
    }
  }
  @Published public var filter = "" {
    didSet {
      guard oldValue != filter else { return }
      visibleEventLimit = Self.eventPageSize
      invalidateEventCache()
    }
  }
  @Published public var showsRunList = true
  @Published public var showsChangedFiles = false

  private var cachedVisibleEvents: [RunEventRecord]?
  private var cachedRawRows: [(seq: Int, line: String)]?

  private func invalidateEventCache() {
    cachedVisibleEvents = nil
    cachedRawRows = nil
  }

  // MARK: Run list filters (persisted per window via @SceneStorage in GalleryView)

  @Published public var runCategory: RunCategory? = nil {
    didSet {
      guard oldValue != runCategory else { return }
      scheduleFilterRefresh()
    }
  }
  @Published public var runWarningsOnly = false {
    didSet {
      guard oldValue != runWarningsOnly else { return }
      scheduleFilterRefresh()
    }
  }
  @Published public var showPreviews = true {
    didSet {
      guard oldValue != showPreviews else { return }
      scheduleFilterRefresh()
    }
  }
  private var suppressFilterRefresh = false
  private var filterRefreshTask: Task<Void, Never>?

  /// Last format chosen in the export save panel; context-menu `Export Log…` defaults to this.
  @Published public var lastExportFormat: ActivityExportFormat = .text

  /// The selected log rows, by event `seq` (Events and Raw share it).
  @Published public private(set) var selectedLines: Set<Int> = []
  private var lineAnchor: Int?
  /// Show Changes…'s unified diff for a migration preview; non-nil
  /// presents the sheet.
  @Published public var changesDiff: String?
  /// Polling runs only while this and `isVisible` are true.
  @Published public private(set) var isOpen = false
  /// Whether the gallery window is visible; polling pauses when closed without changing `isOpen`.
  public private(set) var isVisible = true

  private let reader: RunLogReading?
  private let pollInterval: Duration
  private var pollTask: Task<Void, Never>?
  private let now: () -> Date
  /// Copy Log, opening a changed file, Reveal in Finder; replaced in tests.
  public var copy: (String) -> Void = { text in
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  public var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
  public var reveal: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
  /// Replaces the modal `NSSavePanel` in unit tests; returns the chosen format if confirmed.
  public var exportHandler: (@MainActor (ActivityExportRequest) -> ActivityExportFormat?)?
  /// A migration preview's diff (the app's migrator); nil offers no Show
  /// Changes….
  public var diff: ((Int64) async throws -> String)?
  /// A `rewrite` or `domain_migrate` preview's
  /// diff (the core's `RewriteRuns.diff`); nil offers no Show Changes… for them.
  public var rewriteDiff: ((Int64) async throws -> String)?

  public init(reader: RunLogReading?, pollInterval: Duration = .seconds(2), now: @escaping () -> Date = Date.init) {
    self.reader = reader
    self.pollInterval = pollInterval
    self.now = now
  }

  // MARK: Open, close, poll

  /// The panel opened or closed: polling starts with it and stops with it.
  public func setOpen(_ open: Bool) {
    guard open != isOpen else { return }
    isOpen = open
    updatePolling()
  }

  /// Pauses polling while the gallery window is hidden and resumes it when visible again
  /// (only if `isOpen` is true), without altering `isOpen`.
  public func setVisible(_ visible: Bool) {
    guard visible != isVisible else { return }
    isVisible = visible
    updatePolling()
  }

  private func updatePolling() {
    pollTask?.cancel()
    pollTask = nil
    guard isOpen, isVisible, reader != nil else { return }
    let interval = pollInterval
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.refresh()
        try? await Task.sleep(for: interval)
      }
    }
  }

  /// Opens on `request`'s run (Show Log, Changed Files).
  public func show(_ request: ActivityPanelRequest) {
    selectedRunID = request.runID
    showsChangedFiles = request.showsChangedFiles
  }

  /// Restores per-window `@SceneStorage` filter state without triggering redundant refreshes.
  public func applyStoredRunFilters(category: RunCategory?, warningsOnly: Bool, showPreviews: Bool) {
    suppressFilterRefresh = true
    runCategory = category
    runWarningsOnly = warningsOnly
    self.showPreviews = showPreviews
    suppressFilterRefresh = false
    if isOpen, isVisible { scheduleFilterRefresh() }
  }

  private func scheduleFilterRefresh() {
    guard !suppressFilterRefresh, isOpen, isVisible, reader != nil else { return }
    filterRefreshTask?.cancel()
    filterRefreshTask = Task { [weak self] in
      await self?.refresh()
    }
  }

  // MARK: Run list filter helpers

  public var activeRunQuery: RunQuery {
    RunQuery(
      category: runCategory,
      warningsOnly: runWarningsOnly,
      includePreviews: showPreviews,
      limit: Self.runLimit
    )
  }

  public var hasActiveRunFilters: Bool {
    runCategory != nil || runWarningsOnly || !showPreviews
  }

  public func clearRunFilters() {
    suppressFilterRefresh = true
    runCategory = nil
    runWarningsOnly = false
    showPreviews = true
    suppressFilterRefresh = false
    if isOpen, isVisible { scheduleFilterRefresh() }
  }

  /// Active-state label in the bottom bar's run-list filter control, or `nil` when unfiltered.
  public var runFilterLabel: String? {
    Self.runFilterLabel(category: runCategory, warningsOnly: runWarningsOnly, showPreviews: showPreviews)
  }

  public static func runFilterLabel(
    category: RunCategory?, warningsOnly: Bool, showPreviews: Bool
  ) -> String? {
    let extra = (warningsOnly ? 1 : 0) + (!showPreviews ? 1 : 0)
    if let category {
      return extra == 0 ? category.title : "\(category.title) +\(extra)"
    }
    if warningsOnly && !showPreviews { return "2 Filters" }
    if warningsOnly { return "Warnings Only" }
    if !showPreviews { return "No Previews" }
    return nil
  }

  /// Tooltip for the bottom bar's run-list filter control.
  public var runFilterHelp: String {
    Self.runFilterHelp(category: runCategory, warningsOnly: runWarningsOnly, showPreviews: showPreviews)
  }

  public static func runFilterHelp(
    category: RunCategory?, warningsOnly: Bool, showPreviews: Bool
  ) -> String {
    var parts: [String] = []
    if let category { parts.append(category.title) }
    if warningsOnly { parts.append("Warnings & Errors Only") }
    if !showPreviews { parts.append("Hide Previews") }
    return parts.isEmpty ? "Filter Runs" : parts.joined(separator: ", ")
  }

  /// Explanation text for the left column's filtered empty state.
  public var emptyFilteredRunsMessage: String {
    Self.emptyFilteredRunsMessage(
      category: runCategory, warningsOnly: runWarningsOnly, showPreviews: showPreviews)
  }

  public static func emptyFilteredRunsMessage(
    category: RunCategory?, warningsOnly: Bool, showPreviews: Bool
  ) -> String {
    let subject = category.map { "\($0.title) runs" } ?? "runs"
    if warningsOnly && !showPreviews {
      return "No \(subject) with warnings or errors besides previews."
    }
    if warningsOnly {
      return "No \(subject) with warnings or errors."
    }
    if !showPreviews {
      return "No \(subject) besides previews."
    }
    return "No \(subject)."
  }

  /// Rereads the runs and the selected run's new events. In-process
  /// runs call this from their progress callbacks; the poll calls it
  /// every two seconds while the panel is open.
  public func refresh() async {
    guard let reader else { return }
    let query = activeRunQuery
    if let fresh = try? await reader.runs(query: query) {
      if fresh != runs {
        runs = fresh
      }
      if !fresh.isEmpty {
        hasAnyRuns = true
      } else if hasActiveRunFilters {
        let any = try? await reader.runs(query: RunQuery(limit: 1))
        hasAnyRuns = !(any?.isEmpty ?? true)
      } else {
        hasAnyRuns = false
      }
    }
    if selectedRunID == nil {
      selectedRunID = runs.first?.id
    } else if !hasActiveRunFilters && !runs.contains(where: { $0.id == selectedRunID }) {
      selectedRunID = runs.first?.id
    }
    await loadEvents()
  }

  private func loadEvents() async {
    guard let reader, let runID = selectedRun?.id else { return }
    let after = events.last?.seq ?? 0
    guard let fresh = try? await reader.runEvents(of: runID, after: after), !fresh.isEmpty,
      runID == selectedRun?.id, (events.last?.seq ?? 0) == after
    else { return }
    events += fresh
  }

  // MARK: Run list

  /// The selected run if it is present in the currently visible (filtered) run list.
  public var selectedRun: RunRecord? { runs.first { $0.id == selectedRunID } }

  /// Show in History on a compress entry: opens the history at its runs.
  public var onShowCompressHistory: (([String]) -> Void)?

  /// The backup runs of the selected compress entry; empty for any other.
  public var selectedCompressBackupRuns: [String] {
    guard let run = selectedRun, run.kind == .localCompress || run.kind == .localCompressDaily
    else { return [] }
    return Self.localCompressSummary(of: run)?.allBackupRuns ?? []
  }

  private struct DecodedRunMeta {
    let runID: Int64
    let action: String
    let subject: String?
    let countBadge: Int?
    let isPreview: Bool
    let isCancelled: Bool
    let timestamp: Date?
    let time: String
    let state: RunState
    let hasWarnings: Bool
  }

  /// Today, Yesterday, then "27 Oct".
  public var groups: [ActivityRunGroup] {
    let currentNow = now()
    let calendar = Calendar.current
    let day = calendar.startOfDay(for: currentNow)
    if let cached = cachedGroups, cached.revision == runsRevision, cached.day == day {
      return cached.groups
    }
    let built = Self.buildGroups(from: decodedRuns, now: currentNow, calendar: calendar)
    cachedGroups = (runsRevision, day, built)
    return built
  }

  static func groups(_ runs: [RunRecord], now: Date, calendar: Calendar = .current) -> [ActivityRunGroup] {
    buildGroups(from: runs.map(decodeRunMeta), now: now, calendar: calendar)
  }

  private static func decodeRunMeta(_ run: RunRecord) -> DecodedRunMeta {
    let activityStamp = run.kind.isDaily ? (run.finishedAt ?? run.startedAt) : run.startedAt
    let timestamp = Self.date(activityStamp)
    let (action, subject) = actionAndSubject(of: run)
    let countBadge: Int?
    let warnings: Bool
    if run.kind == .uploadDaily {
      let summary = dailyUploadSummary(of: run)
      let total = summary?.total ?? 0
      countBadge = total > 0 ? total : nil
      warnings = run.state == .finished && (run.hasWarnings || (summary?.failed ?? 0) > 0)
    } else if run.kind == .localCompressDaily {
      let summary = localCompressSummary(of: run)
      let total = summary?.total ?? 0
      countBadge = total > 0 ? total : nil
      warnings = run.state == .finished && (run.hasWarnings || (summary?.failed ?? 0) > 0)
    } else {
      countBadge = nil
      warnings = hasWarnings(run)
    }
    return DecodedRunMeta(
      runID: run.id,
      action: action,
      subject: subject,
      countBadge: countBadge,
      isPreview: run.dryRun && run.state != .cancelled,
      isCancelled: run.state == .cancelled,
      timestamp: timestamp,
      time: timestamp.map { format($0, "HH:mm") } ?? "",
      state: run.state,
      hasWarnings: warnings
    )
  }

  private static func buildGroups(
    from items: [DecodedRunMeta], now: Date, calendar: Calendar
  ) -> [ActivityRunGroup] {
    var groups: [ActivityRunGroup] = []
    var title: String?
    var rows: [ActivityRunRow] = []
    for meta in items {
      let heading = meta.timestamp.map { dayTitle($0, now: now, calendar: calendar) } ?? "Earlier"
      if heading != title {
        if let title { groups.append(ActivityRunGroup(title: title, rows: rows)) }
        title = heading
        rows = []
      }
      rows.append(
        ActivityRunRow(
          id: meta.runID,
          action: meta.action,
          subject: meta.subject,
          countBadge: meta.countBadge,
          isPreview: meta.isPreview,
          isCancelled: meta.isCancelled,
          time: meta.time,
          state: meta.state,
          hasWarnings: meta.hasWarnings))
    }
    if let title { groups.append(ActivityRunGroup(title: title, rows: rows)) }
    return groups
  }

  static func dayTitle(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    if calendar.isDate(date, inSameDayAs: now) { return "Today" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      return "Yesterday"
    }
    return format(date, "d MMM")
  }

  /// Plain readable name without `·` separators.
  public static func name(of run: RunRecord) -> String {
    let (action, subject) = actionAndSubject(of: run)
    var parts = [action]
    if let subject, !subject.isEmpty { parts.append(subject) }
    if run.state == .cancelled { parts.append("Cancelled") }
    else if run.dryRun { parts.append("Preview") }
    return parts.joined(separator: " ")
  }

  private static let jsonDecoder = JSONDecoder()

  /// Returns `(action, subject)` for a run row.
  public static func actionAndSubject(of run: RunRecord) -> (action: String, subject: String?) {
    let decoder = Self.jsonDecoder
    let data = Data(run.params.utf8)
    let action: String
    let subjects: [String]
    switch run.kind {
    case .externalMigrate:
      action = "Migrate"
      subjects = (try? decoder.decode(ExternalMigrationParams.self, from: data))?.targets.map(\.project) ?? []
    case .rewrite:
      action = "Rewrite"
      subjects = (try? decoder.decode(RewriteRunParams.self, from: data))?.targets.map(\.project) ?? []
    case .domainMigrate:
      action = "Domain move"
      subjects = [(try? decoder.decode(RewriteRunParams.self, from: data))?.domain?.backend].compactMap { $0 }
    case .optimize:
      action = "Optimize"
      subjects = [(try? decoder.decode(OptimizeRunParams.self, from: data))?.backend].compactMap { $0 }
    case .uploadDaily:
      action = "Uploads"
      subjects = [(try? decoder.decode(DailyUploadRunParams.self, from: data))?.backend].compactMap { $0 }
    case .scan:
      action = "Scan"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.project ?? params?.backend].compactMap { $0 }
    case .usageSync:
      action = "Usage sync"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.project ?? params?.backend].compactMap { $0 }
    case .missing:
      action = "Missing"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.backend ?? params?.project].compactMap { $0 }
    case .doctor:
      action = "Doctor"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.backend ?? params?.project].compactMap { $0 }
    case .reindex:
      action = "Reindex"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.backend ?? params?.project].compactMap { $0 }
    case .backup:
      action = "Backup"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.backend ?? params?.project].compactMap { $0 }
    case .restore:
      action = "Restore"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.backend ?? params?.project].compactMap { $0 }
    case .commandTest:
      action = "Command test"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.project ?? params?.backend].compactMap { $0 }
    case .dbUpgrade:
      action = "Upgrade"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.backend ?? params?.project].compactMap { $0 }
    case .upload:
      action = "Upload"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.project ?? params?.backend].compactMap { $0 }
    case .import:
      action = "Import"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.backend ?? params?.project].compactMap { $0 }
    case .delete:
      action = "Delete"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject ?? params?.backend ?? params?.project].compactMap { $0 }
    case .localCompress:
      action = "Compress"
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      subjects = [params?.subject].compactMap { $0 }
    case .localCompressDaily:
      action = "Compressed"
      subjects = []
    }
    var seen = Set<String>()
    let unique = subjects.filter { !$0.isEmpty && seen.insert($0).inserted }
    return (action, unique.isEmpty ? nil : unique.joined(separator: ", "))
  }

  /// Three-layer header title for the selected run.
  public var headerTitle: ActivityHeaderTitle? {
    selectedRun.map { Self.headerTitle(of: $0, now: now()) }
  }

  /// Flat string form of `headerTitle`.
  public var title: String? { headerTitle?.fullText }

  public static func headerTitle(
    of run: RunRecord, now: Date = Date(), calendar: Calendar = .current
  ) -> ActivityHeaderTitle {
    let (action, baseSubject) = actionAndSubject(of: run)
    let decoder = Self.jsonDecoder
    let data = Data(run.params.utf8)

    switch run.kind {
    case .uploadDaily, .localCompressDaily:
      let firstAt: String?
      let lastAt: String?
      if run.kind == .uploadDaily {
        let summary = dailyUploadSummary(of: run)
        firstAt = summary?.firstAt
        lastAt = summary?.lastAt
      } else {
        let summary = localCompressSummary(of: run)
        firstAt = summary?.firstAt
        lastAt = summary?.lastAt
      }
      let firstDate = Self.date(firstAt?.isEmpty == false ? firstAt! : run.startedAt)
      let lastDate = Self.date(lastAt?.isEmpty == false ? lastAt! : (run.finishedAt ?? run.startedAt))
      let subtitle: String?
      if let first = firstDate {
        let day = dayTitle(first, now: now, calendar: calendar)
        let startTime = format(first, "HH:mm")
        if let last = lastDate {
          let endTime = format(last, "HH:mm")
          subtitle = startTime == endTime ? "\(day) \(startTime)" : "\(day) \(startTime)–\(endTime)"
        } else {
          subtitle = "\(day) \(startTime)"
        }
      } else {
        subtitle = nil
      }
      return ActivityHeaderTitle(action: action, subject: baseSubject, subtitle: subtitle)

    case .externalMigrate:
      let params = try? decoder.decode(ExternalMigrationParams.self, from: data)
      let subject: String?
      if let baseSubject, let backend = params?.backend {
        subject = "\(baseSubject) → \(backend)"
      } else {
        subject = baseSubject ?? params?.backend
      }
      let subtitle: String? = run.state == .cancelled ? "Cancelled" : (run.dryRun ? "Preview" : nil)
      return ActivityHeaderTitle(action: action, subject: subject, subtitle: subtitle)

    case .rewrite, .domainMigrate, .optimize:
      let subtitle: String? = run.state == .cancelled ? "Cancelled" : (run.dryRun ? "Preview" : nil)
      return ActivityHeaderTitle(action: action, subject: baseSubject, subtitle: subtitle)

    default:
      let params = try? decoder.decode(ActivityRunParams.self, from: data)
      var subtitleParts: [String] = []
      if let extra = params?.subtitle, !extra.isEmpty { subtitleParts.append(extra) }
      if run.state == .cancelled { subtitleParts.append("Cancelled") }
      else if run.dryRun { subtitleParts.append("Preview") }
      let subtitle = subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: ", ")
      return ActivityHeaderTitle(action: action, subject: baseSubject, subtitle: subtitle)
    }
  }

  // MARK: Summary decoders & warnings

  static func summary(of run: RunRecord) -> RewriteRunSummary? {
    run.summary.flatMap { try? jsonDecoder.decode(RewriteRunSummary.self, from: Data($0.utf8)) }
  }

  static func dailyUploadSummary(of run: RunRecord) -> DailyUploadRunSummary? {
    run.summary.flatMap { try? jsonDecoder.decode(DailyUploadRunSummary.self, from: Data($0.utf8)) }
  }

  static func localCompressSummary(of run: RunRecord) -> LocalCompressRunSummary? {
    run.summary.flatMap { try? jsonDecoder.decode(LocalCompressRunSummary.self, from: Data($0.utf8)) }
  }

  static func uploadBatchSummary(of run: RunRecord) -> UploadBatchSummary? {
    run.summary.flatMap { try? jsonDecoder.decode(UploadBatchSummary.self, from: Data($0.utf8)) }
  }

  static func missingSummary(of run: RunRecord) -> MissingRunSummary? {
    run.summary.flatMap { try? jsonDecoder.decode(MissingRunSummary.self, from: Data($0.utf8)) }
  }

  static func deleteSummary(of run: RunRecord) -> DeleteRunSummary? {
    run.summary.flatMap { try? jsonDecoder.decode(DeleteRunSummary.self, from: Data($0.utf8)) }
  }

  static func scanSummary(of run: RunRecord) -> ScanRunSummary? {
    run.summary.flatMap { try? jsonDecoder.decode(ScanRunSummary.self, from: Data($0.utf8)) }
  }

  static func maintenanceSummary(of run: RunRecord) -> MaintenanceRunSummary? {
    run.summary.flatMap { try? jsonDecoder.decode(MaintenanceRunSummary.self, from: Data($0.utf8)) }
  }

  static func hasWarnings(_ run: RunRecord) -> Bool {
    guard run.state == .finished else { return false }
    if run.hasWarnings { return true }
    switch run.kind {
    case .externalMigrate, .rewrite, .domainMigrate, .optimize:
      guard let summary = summary(of: run) else { return false }
      return tallies(kind: run.kind, summary: summary)
        .contains { ($0.kind == .skipped || $0.kind == .failed) && $0.count > 0 } || summary.errors > 0
    case .uploadDaily:
      return (dailyUploadSummary(of: run)?.failed ?? 0) > 0
    case .upload:
      return (uploadBatchSummary(of: run)?.failed ?? 0) > 0
    case .missing:
      guard let summary = missingSummary(of: run) else { return false }
      return summary.missing > 0 || summary.unverified > 0
    case .delete:
      return (deleteSummary(of: run)?.failed ?? 0) > 0
    case .localCompress, .localCompressDaily:
      return (localCompressSummary(of: run)?.failed ?? 0) > 0
    case .scan, .usageSync, .commandTest:
      guard let summary = scanSummary(of: run) else { return false }
      return summary.warnings > 0 || summary.errors > 0
    case .doctor, .reindex, .backup, .restore, .dbUpgrade, .import:
      guard let summary = maintenanceSummary(of: run) else { return false }
      return summary.warnings > 0 || summary.errors > 0
    }
  }

  // MARK: Header tallies

  /// The header's non-zero counts, from the run's summary.
  public var tallies: [ActivityTally] {
    guard let run = selectedRun else { return [] }
    return Self.tallies(of: run)
  }

  public static func tallies(of run: RunRecord) -> [ActivityTally] {
    let raw: [ActivityTally]
    switch run.kind {
    case .externalMigrate, .rewrite, .domainMigrate, .optimize:
      guard let summary = summary(of: run) else { return [] }
      return tallies(kind: run.kind, summary: summary)
    case .uploadDaily:
      guard let s = dailyUploadSummary(of: run) else { return [] }
      raw = [
        ActivityTally(kind: .uploaded, count: s.uploaded),
        ActivityTally(kind: .reused, count: s.reused),
        ActivityTally(kind: .failed, count: s.failed),
      ]
    case .upload:
      guard let s = uploadBatchSummary(of: run) else { return [] }
      raw = [
        ActivityTally(kind: .uploaded, count: s.uploaded),
        ActivityTally(kind: .reused, count: s.reused),
        ActivityTally(kind: .failed, count: s.failed),
      ]
    case .missing:
      guard let s = missingSummary(of: run) else { return [] }
      raw = [
        ActivityTally(kind: .checked, count: s.checked),
        ActivityTally(kind: .missing, count: s.missing),
        ActivityTally(kind: .inUse, count: s.inUse),
        ActivityTally(kind: .unverified, count: s.unverified),
      ]
    case .delete:
      guard let s = deleteSummary(of: run) else { return [] }
      raw = [
        ActivityTally(kind: .deleted, count: s.deleted),
        ActivityTally(kind: .failed, count: s.failed),
      ]
    case .localCompress, .localCompressDaily:
      guard let s = localCompressSummary(of: run) else { return [] }
      raw = [
        ActivityTally(kind: .compressed, count: s.compressed),
        ActivityTally(kind: .skipped, count: s.skipped),
        ActivityTally(kind: .failed, count: s.failed),
      ]
    case .scan, .usageSync, .commandTest:
      guard let s = scanSummary(of: run) else { return [] }
      raw = [
        ActivityTally(kind: .files, count: s.files),
        ActivityTally(kind: .refs, count: s.refs),
        ActivityTally(kind: .warnings, count: s.warnings),
        ActivityTally(kind: .failed, count: s.errors),
      ]
    case .doctor, .reindex, .backup, .restore, .dbUpgrade, .import:
      guard let s = maintenanceSummary(of: run) else { return [] }
      raw = [
        ActivityTally(kind: .warnings, count: s.warnings),
        ActivityTally(kind: .failed, count: s.errors),
      ]
    }
    return raw.filter { $0.count > 0 }
  }

  static func tallies(kind: RunKind, summary: RewriteRunSummary) -> [ActivityTally] {
    let filesChanged = summary.written ?? summary.files
    let raw: [ActivityTally]
    switch kind {
    case .externalMigrate:
      let migration = summary.migration
      raw = [
        ActivityTally(kind: .uploaded, count: migration?.uploaded?.images ?? 0),
        ActivityTally(kind: .reused, count: migration?.reused.images ?? 0),
        ActivityTally(kind: .skipped, count: migration?.skipped.images ?? 0),
        ActivityTally(kind: .filesChanged, count: filesChanged),
      ]
    case .rewrite, .domainMigrate:
      let skipped = summary.skippedFiles.map { $0.values.reduce(0, +) }
        ?? summary.skippedEdits.values.reduce(0, +)
      raw = [
        ActivityTally(kind: .filesChanged, count: filesChanged),
        ActivityTally(kind: .skipped, count: skipped),
        ActivityTally(kind: .failed, count: summary.failed ?? 0),
      ]
    case .optimize:
      if let apply = summary.optimizeApply {
        raw = [
          ActivityTally(kind: .optimized, count: apply.optimized),
          ActivityTally(kind: .skipped, count: apply.totalSkipped),
          ActivityTally(kind: .failed, count: apply.failed),
        ]
      } else {
        // A measurement changes nothing, so it has nothing to count.
        raw = []
      }
    default:
      raw = []
    }
    return raw.filter { $0.count > 0 }
  }

  // MARK: Log

  private var levelFiltered: [RunEventRecord] { levelFiltered(events) }

  private func levelFiltered(_ events: [RunEventRecord]) -> [RunEventRecord] {
    warningsOnly ? events.filter { $0.level >= .warning } : events
  }

  private var trimmedFilter: String { filter.trimmingCharacters(in: .whitespaces) }

  /// Whether either the text filter or the warnings-only toggle is active on the log pane.
  public var hasActiveLogFilter: Bool {
    warningsOnly || !trimmedFilter.isEmpty
  }

  /// Clears both the log text filter and the log warnings-only toggle.
  public func clearLogFilter() {
    filter = ""
    warningsOnly = false
  }

  /// Events view: one row per event, filtered on its summary line.
  public var visibleEvents: [RunEventRecord] {
    if let cached = cachedVisibleEvents { return cached }
    let computed = visibleEvents(events)
    cachedVisibleEvents = computed
    return computed
  }

  /// Windowed slice of `visibleEvents` for rendering large runs smoothly.
  public var pagedEvents: [RunEventRecord] {
    let all = visibleEvents
    guard all.count > visibleEventLimit else { return all }
    return Array(all.prefix(visibleEventLimit))
  }

  public var hasMoreEvents: Bool {
    visibleEvents.count > visibleEventLimit
  }

  public var remainingEventCount: Int {
    max(0, visibleEvents.count - visibleEventLimit)
  }

  /// Windowed sections for rendering large runs smoothly.
  public var pagedEventSections: [ActivityLogSection] {
    guard let run = selectedRun else { return [ActivityLogSection(title: nil, records: pagedEvents)] }
    return Self.sections(pagedEvents, kind: run.kind, dryRun: run.dryRun)
  }

  /// Expands the rendered window by one page.
  public func loadMoreEvents() {
    visibleEventLimit += Self.eventPageSize
  }

  private func visibleEvents(_ events: [RunEventRecord]) -> [RunEventRecord] {
    let filter = trimmedFilter
    guard !filter.isEmpty else { return levelFiltered(events) }
    return levelFiltered(events).filter { $0.event.summaryLine.localizedCaseInsensitiveContains(filter) }
  }

  /// The visible events under headings that say what was
  /// done, a new heading where the kind of step changes. An event with no
  /// heading of its own (the start, the finish, a stop) stays under the
  /// one before it; leading ones join the first heading that follows.
  public var eventSections: [ActivityLogSection] {
    guard let run = selectedRun else { return [ActivityLogSection(title: nil, records: visibleEvents)] }
    return Self.sections(visibleEvents, kind: run.kind, dryRun: run.dryRun)
  }

  static func sections(_ records: [RunEventRecord], kind: RunKind, dryRun: Bool) -> [ActivityLogSection] {
    if kind.isDaily {
      return records.isEmpty ? [] : [ActivityLogSection(title: nil, records: records)]
    }
    let titles = records.map { section(of: $0.event, kind: kind, dryRun: dryRun) }
    var sections: [ActivityLogSection] = []
    var current = titles.first { $0 != nil } ?? nil
    for (record, title) in zip(records, titles) {
      if let title, title != current || sections.isEmpty {
        current = title
        sections.append(ActivityLogSection(title: title, records: [record]))
      } else if sections.isEmpty {
        sections.append(ActivityLogSection(title: current, records: [record]))
      } else {
        sections[sections.count - 1].records.append(record)
      }
    }
    return sections
  }

  /// The heading an event belongs under.
  static func section(of event: RunEvent, kind: RunKind, dryRun: Bool) -> String? {
    if kind.isDaily { return nil }
    switch event {
    case .runStarted, .migrationStarted, .runFinished, .migrationStopped, .optimizeSelected:
      return nil
    case .objectMeasured:
      return "Measured"
    case .objectPlanned, .objectCommitted, .objectSkipped, .objectFailed:
      return "Optimized"
    case .recoveredCommitted, .recoveredNotApplied, .recoveredObjectChanged:
      return "Recovered"
    case .downloadFinished, .downloadFailed:
      return "Downloaded and checked"
    case .sourceStatus, .targetVerified:
      switch kind {
      case .externalMigrate: return dryRun ? "Downloaded and checked" : "Uploaded"
      default: return "Checked"
      }
    case .uploadFinished, .assetReused, .uploadFailed, .verifyFailed, .keyChanged:
      return "Uploaded"
    case .migrationPlanned, .filePlanned:
      return kind == .externalMigrate ? "When you migrate" : "When you apply"
    case .editSkipped, .protocolRelativeFound:
      if dryRun { return kind == .externalMigrate ? "When you migrate" : "When you apply" }
      return "Rewritten"
    case .prefixChanged, .fileWritten, .fileSkipped, .fileFailed, .rescanFinished, .rescanFailed:
      return "Rewritten"
    case .activityStarted:
      switch kind {
      case .missing: return "Checked"
      case .delete: return "Deleted from bucket"
      default: return nil
      }
    case .missingFound:
      return "Missing from bucket"
    case .missingUnverified:
      return "Could not verify"
    case .missingRecordRemoved:
      return "Removed from library"
    case .objectDeleted, .objectDeleteFailed:
      return "Deleted from bucket"
    case .recordRemoved:
      return "Removed from library"
    case .activityFinished, .assetUploaded, .assetUploadReused, .assetUploadFailed,
      .scanSourceFinished, .scanWarning, .scanFailed, .maintenanceItem:
      return nil
    }
  }

  /// A planned step ("Will upload", "Will rewrite", "Planned") is drawn a
  /// level down.
  public static func isPlanned(_ event: RunEvent) -> Bool {
    switch event {
    case .migrationPlanned, .filePlanned, .objectPlanned: return true
    default: return false
    }
  }

  /// The run's closing line: its verb is the only bold one.
  public static func isSummary(_ event: RunEvent) -> Bool {
    switch event {
    case .runFinished, .activityFinished: return true
    default: return false
    }
  }

  /// A downloaded image's size at or over the large line: orange.
  public static func hasLargeDetail(_ event: RunEvent) -> Bool {
    if case let .downloadFinished(download) = event { return PinaxFormat.isLarge(download.bytes) }
    return false
  }

  /// A failed item's reason detail: red (white 75% when selected).
  public static func hasErrorDetail(_ event: RunEvent) -> Bool {
    switch event {
    case .assetUploadFailed, .objectDeleteFailed, .scanFailed, .objectFailed: return true
    default: return false
    }
  }

  /// Corner radii for the row at `index` in `seqs`, merging adjacent selected rows.
  public static func selectionCorners(
    at index: Int, in seqs: [Int], selected: Set<Int>
  ) -> SelectionCorners {
    guard seqs.indices.contains(index), selected.contains(seqs[index]) else {
      return SelectionCorners(top: 0, bottom: 0)
    }
    let prevSelected = index > 0 && selected.contains(seqs[index - 1])
    let nextSelected = index + 1 < seqs.count && selected.contains(seqs[index + 1])
    return SelectionCorners(
      top: prevSelected ? 0 : SelectionCorners.radius,
      bottom: nextSelected ? 0 : SelectionCorners.radius
    )
  }

  /// Raw view: `pinax runs show --format jsonl`'s lines, filtered per line.
  public var rawLines: [String] { rawRows.map(\.line) }

  /// Raw's lines with their event's `seq`, for selecting rows.
  public var rawRows: [(seq: Int, line: String)] {
    if let cached = cachedRawRows { return cached }
    let computed = rawRows(events)
    cachedRawRows = computed
    return computed
  }

  /// Windowed slice of `rawRows` for rendering large runs smoothly.
  public var pagedRawRows: [(seq: Int, line: String)] {
    let all = rawRows
    guard all.count > visibleEventLimit else { return all }
    return Array(all.prefix(visibleEventLimit))
  }

  public var hasMoreRawRows: Bool {
    rawRows.count > visibleEventLimit
  }

  private func rawRows(_ events: [RunEventRecord]) -> [(seq: Int, line: String)] {
    let rows = levelFiltered(events).map { (seq: $0.seq, line: $0.jsonLine) }
    let filter = trimmedFilter
    guard !filter.isEmpty else { return rows }
    return rows.filter { $0.line.localizedCaseInsensitiveContains(filter) }
  }

  // MARK: Selecting and copying rows

  /// The rows the current view shows, in order: what ⇧ ranges over and
  /// what a copy keeps the order of.
  private var visibleSeqs: [Int] {
    switch logView {
    case .events: return visibleEvents.map(\.seq)
    case .raw: return rawRows.map(\.seq)
    }
  }

  /// A click on a row: alone it selects just that row; ⌘ adds or removes
  /// it; ⇧ selects from the last clicked row to it (⌘⇧ adds that range).
  public func clickLine(_ seq: Int, extending: Bool = false, toggling: Bool = false) {
    let seqs = visibleSeqs
    if extending, let anchor = lineAnchor, let from = seqs.firstIndex(of: anchor),
      let to = seqs.firstIndex(of: seq)
    {
      let range = Set(seqs[min(from, to)...max(from, to)])
      selectedLines = toggling ? selectedLines.union(range) : range
      return
    }
    if toggling {
      if selectedLines.contains(seq) { selectedLines.remove(seq) } else { selectedLines.insert(seq) }
    } else {
      selectedLines = [seq]
    }
    lineAnchor = seq
  }

  /// ⌘A selects every row the current view shows.
  public func selectAllLines() {
    let seqs = visibleSeqs
    selectedLines = Set(seqs)
    lineAnchor = seqs.first
  }

  public func clearLineSelection() {
    selectedLines = []
    lineAnchor = nil
  }

  /// The text a copy puts on the pasteboard for `seqs`, in view order:
  /// Events `HH:mm:ss  summary line`, Raw the JSONL lines.
  public func lineText(_ seqs: Set<Int>) -> String {
    switch logView {
    case .events:
      return visibleEvents.filter { seqs.contains($0.seq) }
        .map { "\(Self.eventTime($0.at))  \($0.event.summaryLine)" }
        .joined(separator: "\n")
    case .raw:
      return rawRows.filter { seqs.contains($0.seq) }.map(\.line).joined(separator: "\n")
    }
  }

  /// The selected rows shown in the current view.
  public var selectedLineText: String { lineText(selectedLines) }

  /// ⌘C: the selected rows; nothing selected copies nothing.
  public func copySelectedLines() {
    let text = selectedLineText
    guard !text.isEmpty else { return }
    copy(text)
  }

  /// A row's context menu Copy: the selection when the row is in it,
  /// otherwise just that row.
  public func copyLines(from seq: Int) {
    copy(lineText(selectedLines.contains(seq) ? selectedLines : [seq]))
  }

  /// Copy Log: the summary lines, or the JSONL, as shown.
  public var logText: String { logText(of: events) }

  /// Copy Log's text for any run's events: the current view and filters.
  public func logText(of events: [RunEventRecord]) -> String {
    switch logView {
    case .events: return visibleEvents(events).map(\.event.summaryLine).joined(separator: "\n")
    case .raw: return rawRows(events).map(\.line).joined(separator: "\n")
    }
  }

  public func copyLog() { copy(logText) }

  /// A run row's Copy Log — that run's whole log as
  /// the bar's Copy Log would copy it, without selecting the row.
  public func copyLog(ofRun runID: Int64) async {
    if runID == selectedRun?.id {
      await loadEvents()
      copy(logText)
      return
    }
    guard let reader, let fresh = try? await reader.runEvents(of: runID, after: 0) else { return }
    copy(logText(of: fresh))
  }

  // MARK: Export

  /// Default export filename: `pinax-<action>-<subject>-<yyyy-MM-dd>.<ext>`, lowercase with spaces as `-`.
  public static func exportFilename(
    for run: RunRecord, format: ActivityExportFormat, timeZone: TimeZone = .current
  ) -> String {
    let (action, subject) = actionAndSubject(of: run)
    var segments = ["pinax", sanitizeFilenameSegment(action)]
    if let subject {
      let cleanSubject = sanitizeFilenameSegment(subject)
      if !cleanSubject.isEmpty { segments.append(cleanSubject) }
    }
    let stamp = run.kind.isDaily ? (run.finishedAt ?? run.startedAt) : run.startedAt
    if let date = Self.date(stamp) {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_GB")
      formatter.timeZone = timeZone
      formatter.dateFormat = "yyyy-MM-dd"
      segments.append(formatter.string(from: date))
    }
    return "\(segments.filter { !$0.isEmpty }.joined(separator: "-")).\(format.fileExtension)"
  }

  private static func sanitizeFilenameSegment(_ value: String) -> String {
    var result = ""
    var lastWasDash = false
    for scalar in value.lowercased().unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) {
        result.unicodeScalars.append(scalar)
        lastWasDash = false
      } else if !lastWasDash && !result.isEmpty {
        result.append("-")
        lastWasDash = true
      }
    }
    while result.hasSuffix("-") { result.removeLast() }
    return result
  }

  /// Exports the currently selected run in `format`, ignoring any active log filters.
  public func exportLog(format: ActivityExportFormat) async {
    guard let run = selectedRun else { return }
    await exportLog(ofRun: run.id, format: format)
  }

  /// Exports `runID` (all events, ignoring any active log filters).
  /// When `format` is nil (context menu `Export Log…`), defaults to `lastExportFormat`.
  public func exportLog(ofRun runID: Int64, format: ActivityExportFormat? = nil) async {
    guard let run = runs.first(where: { $0.id == runID }) else { return }
    let allEvents: [RunEventRecord]
    if runID == selectedRun?.id {
      await loadEvents()
      allEvents = events
    } else if let reader, let fetched = try? await reader.runEvents(of: runID, after: 0) {
      allEvents = fetched
    } else {
      return
    }
    let initialFormat = format ?? lastExportFormat
    let request = ActivityExportRequest(
      run: run,
      events: allEvents,
      initialFormat: initialFormat,
      suggestedFilename: Self.exportFilename(for: run, format: initialFormat)
    )
    if let exportHandler {
      if let chosen = exportHandler(request) {
        lastExportFormat = chosen
      }
      return
    }
    if let chosen = Self.presentExportSavePanel(request) {
      lastExportFormat = chosen
    }
  }

  private static func presentExportSavePanel(_ request: ActivityExportRequest) -> ActivityExportFormat? {
    let panel = NSSavePanel()
    panel.canCreateDirectories = true
    panel.nameFieldStringValue = request.suggestedFilename

    let accessory = ExportFormatAccessoryController(panel: panel, initialFormat: request.initialFormat)
    panel.accessoryView = accessory.view

    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    let chosenFormat = accessory.selectedFormat
    let content = request.renderedContent(for: chosenFormat)
    try? content.write(to: url, atomically: true, encoding: .utf8)
    return chosenFormat
  }

  /// "14:00:02" in local time.
  public static func eventTime(_ at: String) -> String {
    date(at).map { format($0, "HH:mm:ss") } ?? ""
  }

  // MARK: Changed files

  public struct ChangedRepository: Equatable, Sendable {
    /// Nil: files outside git, listed relative to their source folder —
    /// and a preview's planned files.
    public let root: String?
    public let paths: [String]
    /// A preview's group, "astro · blog" (project · source); its paths are
    /// relative to the source folder, so they do not open.
    public var planned: String?

    public func url(_ path: String) -> URL? {
      root.map { URL(fileURLWithPath: $0).appendingPathComponent(path) }
    }

    public var title: String {
      planned ?? root.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not in git"
    }
  }

  /// A preview lists the files it would change (its `file_planned`
  /// events); an apply its `changed_files_by_repo`.
  public var isPreviewSelected: Bool { selectedRun?.dryRun ?? false }

  /// Changed Files: a preview's planned files by project · source, in
  /// event order; an apply's `changed_files_by_repo`, repositories in
  /// order, files outside git last.
  public var changedFiles: [ChangedRepository] {
    guard let run = selectedRun else { return [] }
    if run.dryRun { return plannedFiles }
    guard let map = Self.summary(of: run)?.changedFilesByRepo else { return [] }
    return map.keys.sorted { lhs, rhs in
      if lhs == RewriteRunSummary.notInGitKey { return false }
      if rhs == RewriteRunSummary.notInGitKey { return true }
      return lhs < rhs
    }.map { key in
      ChangedRepository(
        root: key == RewriteRunSummary.notInGitKey ? nil : key, paths: (map[key] ?? []).sorted())
    }
  }

  private var plannedFiles: [ChangedRepository] {
    var order: [String] = []
    var paths: [String: [String]] = [:]
    for record in events {
      guard case let .filePlanned(event) = record.event else { continue }
      let key = "\(event.project) · \(event.source)"
      if paths[key] == nil { order.append(key) }
      if !(paths[key]?.contains(event.path) ?? false) { paths[key, default: []].append(event.path) }
    }
    return order.map { ChangedRepository(root: nil, paths: paths[$0] ?? [], planned: $0) }
  }

  /// The changed files Finder can find (the ones in a repository); none
  /// for a preview.
  public var changedFileURLs: [URL] {
    changedFiles.flatMap { repository in repository.paths.compactMap(repository.url) }
  }

  /// Show Changes… in the popover: a migration preview that planned files.
  public var canShowChanges: Bool {
    guard let run = selectedRun, run.dryRun, diffReader(for: run.kind) != nil else { return false }
    return !changedFiles.isEmpty
  }

  /// Externals' preview through its migrator; rewrite and domain moves
  /// through the core's diff by run.
  private func diffReader(for kind: RunKind) -> ((Int64) async throws -> String)? {
    switch kind {
    case .externalMigrate: return diff
    case .rewrite, .domainMigrate: return rewriteDiff
    default: return nil
    }
  }

  public func showChanges() async {
    guard canShowChanges, let run = selectedRun, let diff = diffReader(for: run.kind),
      let runID = selectedRunID
    else { return }
    showsChangedFiles = false
    do {
      let text = try await diff(runID)
      changesDiff = text.isEmpty ? "No file changes." : text
    } catch {
      changesDiff = UserFacingErrorMessage.resolve(error)
    }
  }

  // MARK: Layout

  /// The panel's height, dragged at its top edge: at least 160 pt, at
  /// most 60 % of the window, 340 by default.
  public static let defaultHeight: CGFloat = 340
  public static let minimumHeight: CGFloat = 160
  public static let maximumHeightFraction: CGFloat = 0.6

  public static func clampedHeight(_ height: CGFloat, windowHeight: CGFloat) -> CGFloat {
    let maximum = max(minimumHeight, (windowHeight * maximumHeightFraction).rounded(.down))
    return min(max(height, minimumHeight), maximum)
  }

  /// The run list's width, dragged at its divider: at least 180 pt, and
  /// the log keeps at least 280. A panel narrower than both shares
  /// its width in that 180 : 280 ratio, so neither column overflows.
  public static let defaultRunListWidth: CGFloat = 240
  public static let minimumRunListWidth: CGFloat = 180
  public static let minimumLogWidth: CGFloat = 280

  public static func clampedRunListWidth(_ width: CGFloat, panelWidth: CGFloat) -> CGFloat {
    let floor = minimumRunListWidth + minimumLogWidth
    if panelWidth > 0, panelWidth < floor {
      return (panelWidth * minimumRunListWidth / floor).rounded(.down)
    }
    let maximum = max(minimumRunListWidth, panelWidth - minimumLogWidth)
    return min(max(width, minimumRunListWidth), maximum)
  }

  public func revealChangedFiles() {
    let urls = changedFileURLs
    guard !urls.isEmpty else { return }
    reveal(urls)
  }

  // MARK: Dates

  private static var cachedFormatters: [String: DateFormatter] = [:]

  static func date(_ stamp: String) -> Date? {
    PinaxFormat.parseISO8601(stamp)
  }

  static func format(_ date: Date, _ template: String) -> String {
    let formatter: DateFormatter
    if let existing = cachedFormatters[template] {
      formatter = existing
    } else {
      let created = DateFormatter()
      created.locale = Locale(identifier: "en_GB")
      created.dateFormat = template
      cachedFormatters[template] = created
      formatter = created
    }
    return formatter.string(from: date)
  }
}

/// Format picker accessory view for `NSSavePanel` (`Format: [Text (.log) ⌄]`).
@MainActor
private final class ExportFormatAccessoryController: NSObject {
  private weak var panel: NSSavePanel?
  private let popup: NSPopUpButton
  let view: NSView

  var selectedFormat: ActivityExportFormat {
    let index = popup.indexOfSelectedItem
    return ActivityExportFormat.allCases.indices.contains(index)
      ? ActivityExportFormat.allCases[index] : .text
  }

  init(panel: NSSavePanel, initialFormat: ActivityExportFormat) {
    self.panel = panel
    let label = NSTextField(labelWithString: "Format:")
    label.alignment = .right

    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    for format in ActivityExportFormat.allCases {
      popup.addItem(withTitle: format.title)
    }
    if let index = ActivityExportFormat.allCases.firstIndex(of: initialFormat) {
      popup.selectItem(at: index)
    }
    self.popup = popup

    let stack = NSStackView(views: [label, popup])
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 8
    stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
    stack.translatesAutoresizingMaskIntoConstraints = false

    let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 42))
    container.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
    ])
    self.view = container

    super.init()
    popup.target = self
    popup.action = #selector(formatChanged(_:))
  }

  @objc private func formatChanged(_ sender: NSPopUpButton) {
    guard let panel else { return }
    let current = panel.nameFieldStringValue
    let base = (current as NSString).deletingPathExtension
    let ext = selectedFormat.fileExtension
    panel.nameFieldStringValue = base.isEmpty ? "pinax.\(ext)" : "\(base).\(ext)"
  }
}

extension RunKind {
  /// Runs that gather a day's single files, shown by their last activity.
  var isDaily: Bool { self == .uploadDaily || self == .localCompressDaily }
}

import Foundation

/// What the sample saves. `bytesBefore` and `bytesAfter` cover the sampled
/// objects that were read; one that would be left as it is counts the same in
/// both, and one that never arrived counts in neither.
public struct OptimizeSavings: Codable, Equatable, Sendable {
  public var measured: Int
  public var bytesBefore: Int64
  public var bytesAfter: Int64

  public init(measured: Int = 0, bytesBefore: Int64 = 0, bytesAfter: Int64 = 0) {
    self.measured = measured
    self.bytesBefore = bytesBefore
    self.bytesAfter = bytesAfter
  }

  /// The fraction saved, from 0 to 1; nil when nothing was measured.
  public var savedRatio: Double? {
    bytesBefore > 0 ? Double(bytesBefore - bytesAfter) / Double(bytesBefore) : nil
  }

  mutating func add(_ event: ObjectMeasuredEvent) {
    guard event.outcome.wasRead else { return }
    measured += 1
    bytesBefore += event.bytesBefore
    bytesAfter += event.outcome == .smaller ? event.bytesAfter ?? event.bytesBefore : event.bytesBefore
  }

  enum CodingKeys: String, CodingKey {
    case measured
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
  }
}

/// One format's part of a dry run: what was selected, drawn and measured.
public struct OptimizeFormatReport: Codable, Equatable, Sendable {
  public var selection: OptimizeTotals
  public var sampled: Int
  public var savings: OptimizeSavings
  /// How many sampled objects had each outcome.
  public var outcomes: [String: Int]

  public init(
    selection: OptimizeTotals = OptimizeTotals(), sampled: Int = 0,
    savings: OptimizeSavings = OptimizeSavings(), outcomes: [String: Int] = [:]
  ) {
    self.selection = selection
    self.sampled = sampled
    self.savings = savings
    self.outcomes = outcomes
  }

  public func count(_ outcome: OptimizeOutcome) -> Int { outcomes[outcome.rawValue] ?? 0 }

  /// The format's whole selection if it shrinks as its sample did.
  public var estimatedBytesAfter: Int64? {
    savings.bytesBefore > 0
      ? Int64(
        (Double(selection.bytes) * Double(savings.bytesAfter) / Double(savings.bytesBefore))
          .rounded())
      : nil
  }
}

/// The selected and sampled images with one file name.
public struct OptimizeNameRow: Codable, Equatable, Sendable {
  public var name: String
  /// On the row that stands for the names past the limit, how many it holds.
  public var mergedNames: Int?
  public var selection: OptimizeTotals
  /// How many were drawn into the sample.
  public var sampled: Int
  public var savings: OptimizeSavings

  /// How many names get a row of their own.
  public static let limit = 20
  /// The merged row's `name`; `mergedNames` tells it from a file so named.
  public static let mergedName = "other"

  enum CodingKeys: String, CodingKey {
    case name, selection, sampled, savings
    case mergedNames = "merged_names"
  }
}

/// A dry run's numbers: what its summary stores and the CLI prints.
public struct OptimizeReport: Codable, Equatable, Sendable {
  public var params: OptimizeRunParams
  /// The seed the sample was drawn with.
  public var seed: UInt64
  public var selection: OptimizeTotals
  /// How many images were drawn.
  public var sampled: Int
  public var savings: OptimizeSavings
  /// How many sampled objects had each outcome.
  public var outcomes: [String: Int]
  /// PNGs that match but were left out (`--only jpeg`).
  public var png: OptimizeTotals
  /// Other matching types, and JPEGs left out (`--only png`).
  public var other: OptimizeTotals
  /// Each selected format's numbers, by `OptimizeFormat.rawValue`. A run
  /// recorded before PNG was optimized has JPEG alone.
  public var formats: [String: OptimizeFormatReport]
  /// What matched but was left alone, by `OptimizeSelection.formatName`.
  public var notIncluded: [String: OptimizeTotals]
  /// Most selected bytes first.
  public var byName: [OptimizeNameRow]
  /// First two directory levels, most selected bytes first.
  public var byFolder: [OptimizeNameRow]

  public func count(_ outcome: OptimizeOutcome) -> Int { outcomes[outcome.rawValue] ?? 0 }

  /// One format's numbers; empty when none of it was selected.
  public func format(_ format: OptimizeFormat) -> OptimizeFormatReport {
    formats[format.rawValue] ?? OptimizeFormatReport()
  }

  /// The whole selection's size if it shrinks as the sample did: an estimate.
  /// Each format is scaled by its own sample, and a format with nothing
  /// measured by the whole sample's.
  public var estimatedBytesAfter: Int64? {
    guard savings.bytesBefore > 0 else { return nil }
    var after: Int64 = 0
    var covered: Int64 = 0
    for part in formats.values {
      guard let partAfter = part.estimatedBytesAfter else { continue }
      after += partAfter
      covered += part.selection.bytes
    }
    let rest = max(0, selection.bytes - covered)
    return after
      + Int64((Double(rest) * Double(savings.bytesAfter) / Double(savings.bytesBefore)).rounded())
  }

  public var estimatedSavedBytes: Int64? { estimatedBytesAfter.map { selection.bytes - $0 } }

  /// More than a tenth of the sample is not what the catalog says it is.
  public var hasManyHashMismatches: Bool { count(.hashMismatch) * 10 > sampled }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    params = try values.decode(OptimizeRunParams.self, forKey: .params)
    seed = try values.decode(UInt64.self, forKey: .seed)
    selection = try values.decode(OptimizeTotals.self, forKey: .selection)
    sampled = try values.decode(Int.self, forKey: .sampled)
    savings = try values.decode(OptimizeSavings.self, forKey: .savings)
    outcomes = try values.decode([String: Int].self, forKey: .outcomes)
    png = try values.decode(OptimizeTotals.self, forKey: .png)
    other = try values.decode(OptimizeTotals.self, forKey: .other)
    formats =
      try values.decodeIfPresent([String: OptimizeFormatReport].self, forKey: .formats)
      ?? [
        OptimizeFormat.jpeg.rawValue: OptimizeFormatReport(
          selection: selection, sampled: sampled, savings: savings, outcomes: outcomes)
      ]
    if let stored = try values.decodeIfPresent(
      [String: OptimizeTotals].self, forKey: .notIncluded)
    {
      notIncluded = stored
    } else {
      var derived: [String: OptimizeTotals] = [:]
      if png.images > 0 { derived[OptimizeFormat.png.rawValue] = png }
      if other.images > 0 { derived["other"] = other }
      notIncluded = derived
    }
    byName = try values.decode([OptimizeNameRow].self, forKey: .byName)
    byFolder = try values.decodeIfPresent([OptimizeNameRow].self, forKey: .byFolder) ?? []
  }

  init(
    params: OptimizeRunParams, seed: UInt64, selection: OptimizeSelection, sample: [Asset],
    results: [ObjectMeasuredEvent]
  ) {
    self.params = params
    self.seed = seed
    self.selection = selection.totals
    sampled = sample.count
    png = selection.png
    other = selection.other
    notIncluded = selection.notIncluded
    var formatOf: [Int64: OptimizeFormat] = [:]
    var formats: [String: OptimizeFormatReport] = [:]
    for asset in selection.images {
      guard let format = OptimizeFormat(mime: asset.mime) else { continue }
      if let id = asset.id { formatOf[id] = format }
      formats[format.rawValue, default: OptimizeFormatReport()].selection.add(asset.byteSize)
    }
    for asset in sample {
      guard let format = OptimizeFormat(mime: asset.mime) else { continue }
      formats[format.rawValue, default: OptimizeFormatReport()].sampled += 1
    }
    for event in results {
      guard let format = formatOf[event.assetID] else { continue }
      formats[format.rawValue, default: OptimizeFormatReport()].savings.add(event)
      formats[format.rawValue, default: OptimizeFormatReport()]
        .outcomes[event.outcome.rawValue, default: 0] += 1
    }
    self.formats = formats
    var savings = OptimizeSavings()
    var outcomes: [String: Int] = [:]
    var nameRows: [Data: OptimizeNameRow] = [:]
    var folderRows: [Data: OptimizeNameRow] = [:]
    func change(
      _ map: inout [Data: OptimizeNameRow], label: String, _ body: (inout OptimizeNameRow) -> Void
    ) {
      let key = Data(label.utf8)
      var row =
        map[key]
        ?? OptimizeNameRow(
          name: label, selection: OptimizeTotals(), sampled: 0, savings: OptimizeSavings())
      body(&row)
      map[key] = row
    }
    for asset in selection.images {
      change(&nameRows, label: OptimizeSelection.name(of: asset.key)) {
        $0.selection.add(asset.byteSize)
      }
      change(&folderRows, label: OptimizeSelection.folder(of: asset.key)) {
        $0.selection.add(asset.byteSize)
      }
    }
    for asset in sample {
      change(&nameRows, label: OptimizeSelection.name(of: asset.key)) { $0.sampled += 1 }
      change(&folderRows, label: OptimizeSelection.folder(of: asset.key)) { $0.sampled += 1 }
    }
    for event in results {
      savings.add(event)
      outcomes[event.outcome.rawValue, default: 0] += 1
      change(&nameRows, label: OptimizeSelection.name(of: event.key)) { $0.savings.add(event) }
      change(&folderRows, label: OptimizeSelection.folder(of: event.key)) { $0.savings.add(event) }
    }
    self.savings = savings
    self.outcomes = outcomes
    byName = Self.limited(Array(nameRows.values))
    byFolder = Self.limited(Array(folderRows.values))
  }

  private static func limited(_ rows: [OptimizeNameRow]) -> [OptimizeNameRow] {
    let sorted = rows.sorted {
      ($1.selection.bytes, $0.name) < ($0.selection.bytes, $1.name)
    }
    guard sorted.count > OptimizeNameRow.limit else { return sorted }
    let rest = sorted.dropFirst(OptimizeNameRow.limit)
    var merged = OptimizeNameRow(
      name: OptimizeNameRow.mergedName, mergedNames: rest.count, selection: OptimizeTotals(),
      sampled: 0, savings: OptimizeSavings())
    for row in rest {
      merged.selection.images += row.selection.images
      merged.selection.bytes += row.selection.bytes
      merged.sampled += row.sampled
      merged.savings.measured += row.savings.measured
      merged.savings.bytesBefore += row.savings.bytesBefore
      merged.savings.bytesAfter += row.savings.bytesAfter
    }
    return sorted.prefix(OptimizeNameRow.limit) + [merged]
  }

  /// Estimated saved bytes for a grouped row, falling back to `overallSavedRatio`
  /// when the group has no measured sample.
  public static func estimatedSavings(
    for row: OptimizeNameRow, overallSavedRatio: Double?
  ) -> (bytes: Int64, usesOverallRate: Bool) {
    if let ratio = row.savings.savedRatio {
      return (Int64((Double(row.selection.bytes) * ratio).rounded()), false)
    }
    let ratio = overallSavedRatio ?? 0
    return (Int64((Double(row.selection.bytes) * ratio).rounded()), true)
  }

  /// Groups `selected` and `measured` by filename or by first two folder
  /// levels, sorted by estimated saved bytes descending, capped at 20 rows +
  /// `Other`. Also returns the total number of distinct groups before capping.
  public static func groupedByEstimatedSavings(
    selected: [OptimizeSelectedImage],
    measured: [ObjectMeasuredEvent],
    overallSavedRatio: Double?,
    keyFor: (String) -> String
  ) -> (rows: [OptimizeNameRow], totalGroups: Int) {
    var map: [Data: OptimizeNameRow] = [:]
    func change(_ label: String, _ body: (inout OptimizeNameRow) -> Void) {
      let key = Data(label.utf8)
      var row =
        map[key]
        ?? OptimizeNameRow(
          name: label, selection: OptimizeTotals(), sampled: 0, savings: OptimizeSavings())
      body(&row)
      map[key] = row
    }
    for image in selected {
      change(keyFor(image.key)) { $0.selection.add(image.bytes) }
    }
    for event in measured {
      change(keyFor(event.key)) {
        $0.sampled += 1
        $0.savings.add(event)
      }
    }
    let all = Array(map.values)
    let sorted = all.sorted { lhs, rhs in
      let leftEst = estimatedSavings(for: lhs, overallSavedRatio: overallSavedRatio).bytes
      let rightEst = estimatedSavings(for: rhs, overallSavedRatio: overallSavedRatio).bytes
      if leftEst != rightEst { return leftEst > rightEst }
      if lhs.selection.bytes != rhs.selection.bytes { return lhs.selection.bytes > rhs.selection.bytes }
      return lhs.name < rhs.name
    }
    guard sorted.count > OptimizeNameRow.limit else {
      return (sorted, all.count)
    }
    let rest = sorted.dropFirst(OptimizeNameRow.limit)
    var merged = OptimizeNameRow(
      name: OptimizeNameRow.mergedName, mergedNames: rest.count, selection: OptimizeTotals(),
      sampled: 0, savings: OptimizeSavings())
    for row in rest {
      merged.selection.images += row.selection.images
      merged.selection.bytes += row.selection.bytes
      merged.sampled += row.sampled
      merged.savings.measured += row.savings.measured
      merged.savings.bytesBefore += row.savings.bytesBefore
      merged.savings.bytesAfter += row.savings.bytesAfter
    }
    return (Array(sorted.prefix(OptimizeNameRow.limit)) + [merged], all.count)
  }

  enum CodingKeys: String, CodingKey {
    case params, seed, selection, sampled, savings, outcomes, png, other, formats
    case notIncluded = "not_included"
    case byName = "by_name"
    case byFolder = "by_folder"
  }
}

/// One object's outcome in an optimize apply run.
public struct OptimizeApplyItem: Codable, Equatable, Sendable {
  public var assetID: Int64
  public var key: String
  public var bytesBefore: Int64
  public var bytesAfter: Int64?
  /// `"optimized"`, a raw `OptimizeApplySkipReason`, `"failed"`, or a recovery outcome.
  public var outcome: String
  public var detail: String?

  public init(
    assetID: Int64,
    key: String,
    bytesBefore: Int64,
    bytesAfter: Int64? = nil,
    outcome: String,
    detail: String? = nil
  ) {
    self.assetID = assetID
    self.key = key
    self.bytesBefore = bytesBefore
    self.bytesAfter = bytesAfter
    self.outcome = outcome
    self.detail = detail
  }

  enum CodingKeys: String, CodingKey {
    case key, outcome, detail
    case assetID = "asset_id"
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
  }
}

/// Summary of crash recovery on an interrupted apply run.
public struct OptimizeRecoverySummary: Codable, Equatable, Sendable {
  public var committed: Int
  public var alreadyUpdated: Int
  public var notApplied: Int
  public var objectChanged: [String]
  public var deferred: [String]

  public init(
    committed: Int = 0,
    alreadyUpdated: Int = 0,
    notApplied: Int = 0,
    objectChanged: [String] = [],
    deferred: [String] = []
  ) {
    self.committed = committed
    self.alreadyUpdated = alreadyUpdated
    self.notApplied = notApplied
    self.objectChanged = objectChanged
    self.deferred = deferred
  }

  enum CodingKeys: String, CodingKey {
    case committed, deferred
    case alreadyUpdated = "already_updated"
    case notApplied = "not_applied"
    case objectChanged = "object_changed"
  }
}

/// An optimize apply run's numbers: what its summary stores and the CLI prints.
public struct OptimizeApplyReport: Codable, Equatable, Sendable {
  public var fromRunID: Int64
  public var params: OptimizeRunParams
  public var limit: Int
  public var originalsDir: String
  public var optimized: Int
  public var bytesBefore: Int64
  public var bytesAfter: Int64
  /// Skipped counts by `OptimizeApplySkipReason.rawValue`.
  public var skipped: [String: Int]
  public var failed: Int
  public var stoppedEarly: Bool
  public var stopReason: String?
  public var items: [OptimizeApplyItem]
  public var recovery: OptimizeRecoverySummary?

  public var savedBytes: Int64 { bytesBefore - bytesAfter }
  public var totalSkipped: Int { skipped.values.reduce(0, +) }

  public init(
    fromRunID: Int64,
    params: OptimizeRunParams,
    limit: Int,
    originalsDir: String,
    optimized: Int = 0,
    bytesBefore: Int64 = 0,
    bytesAfter: Int64 = 0,
    skipped: [String: Int] = [:],
    failed: Int = 0,
    stoppedEarly: Bool = false,
    stopReason: String? = nil,
    items: [OptimizeApplyItem] = [],
    recovery: OptimizeRecoverySummary? = nil
  ) {
    self.fromRunID = fromRunID
    self.params = params
    self.limit = limit
    self.originalsDir = originalsDir
    self.optimized = optimized
    self.bytesBefore = bytesBefore
    self.bytesAfter = bytesAfter
    self.skipped = skipped
    self.failed = failed
    self.stoppedEarly = stoppedEarly
    self.stopReason = stopReason
    self.items = items
    self.recovery = recovery
  }

  enum CodingKeys: String, CodingKey {
    case params, limit, optimized, skipped, failed, items, recovery
    case fromRunID = "from_run_id"
    case originalsDir = "originals_dir"
    case bytesBefore = "bytes_before"
    case bytesAfter = "bytes_after"
    case stoppedEarly = "stopped_early"
    case stopReason = "stop_reason"
  }
}

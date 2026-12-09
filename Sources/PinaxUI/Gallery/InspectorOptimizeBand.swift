import CatalogCore
import SwiftUI

/// The single-image inspector's Optimize band: one row, "Measure Savings…",
/// with the popover hanging off it. The row's trailing side stays empty
/// until this image is measured or replaced in this app run.
struct InspectorOptimizeBand: View {
  @ObservedObject var model: GalleryModel
  @ObservedObject var optimize: OptimizeModel
  let scope: OptimizeScope
  let fileName: String
  /// The pages using the image, for the Replaced line; nil when unknown.
  let pages: Int?
  /// A PNG stays a PNG, and the result says so.
  var isPNG = false
  @State private var showsPopover = false

  static let storageKey = "pinax.inspector.band.optimize"

  var body: some View {
    InspectorCardSection("Optimize", storageKey: Self.storageKey) {
      OptimizeInspectorRow(
        title: "Measure Savings…",
        trailing: scope.assetIDs.first.flatMap {
          optimize.imageRowSummary(backendSlug: scope.backendSlug, assetID: $0)
        }
      ) {
        showsPopover = true
      }
      .popover(isPresented: $showsPopover, arrowEdge: .leading) {
        OptimizeSelectionPopover(
          gallery: model, optimize: optimize, scope: scope,
          image: OptimizeImageSubject(fileName: fileName, pages: pages, isPNG: isPNG)
        ) {
          showsPopover = false
        }
      }
    }
    .onChange(of: scope) { showsPopover = false }
  }

  /// The popover's title: the original file name, else the key's.
  static func fileName(_ details: CatalogAssetDetails) -> String {
    let asset = details.item.asset
    return asset.originalFilename ?? (asset.key as NSString).lastPathComponent
  }

  /// How many pages use the image: the distinct files among its references
  /// when all of them are loaded, else the reference count.
  static func pages(_ usedIn: UsedInState?) -> Int? {
    switch usedIn {
    case let .used(rows, total, _)?:
      guard rows.count >= total else { return total }
      return Set(rows.map { $0.project + "\u{0}" + $0.path }).count
    case .notUsed?:
      return 0
    case .unknown?, nil:
      return nil
    }
  }
}

/// The one image the popover is about.
struct OptimizeImageSubject: Equatable {
  let fileName: String
  let pages: Int?
  var isPNG = false
}

// MARK: - One image's states

extension OptimizeSelectionPopover {
  /// The sizes of a measurement that would shrink the file.
  struct ImageFigures: Equatable {
    let before: Int64
    let after: Int64
    let measuredAt: Date

    var percent: Int {
      before > 0 ? Int((Double(before - after) / Double(before) * 100).rounded()) : 0
    }
  }

  /// Where one image stands, from the model's record of it.
  enum ImageState: Equatable {
    case notMeasured
    case measuring
    case result(ImageFigures)
    /// Measured, and the copy would not save enough.
    case notSmaller(bytesBefore: Int64, bytesAfter: Int64?)
    /// Measured, and the file is left alone for another reason.
    case skipped(OptimizeOutcome)
    case replacing(ImageFigures?)
    case busy(OptimizeImageBusy)
    case replaced(OptimizeImageReplacement)
    case failed(String)

    /// Quality holds still while work runs or another run has the optimizer.
    var locksQuality: Bool {
      switch self {
      case .measuring, .replacing, .busy: return true
      default: return false
      }
    }
  }

  enum ImageAction: Hashable {
    case measure, measureAgain, replace

    var title: String {
      switch self {
      case .measure: return "Measure"
      case .measureAgain: return "Measure Again"
      case .replace: return "Replace"
      }
    }

    /// None: Return or Space must never measure or replace by accident.
    var keyboardShortcut: KeyboardShortcut? {
      switch self {
      case .measure, .measureAgain, .replace: return nil
      }
    }
  }

  struct ImageButton: Equatable {
    let action: ImageAction
    let isPrimary: Bool
    let isEnabled: Bool
  }

  /// Work in progress first, then a replacement, then a run that holds the
  /// optimizer, then the measurement.
  static func imageState(
    run: OptimizeSelectionRun?, measurement: OptimizeImageMeasurement?,
    replacement: OptimizeImageReplacement?, busy: OptimizeImageBusy?
  ) -> ImageState {
    let figures = measurement.flatMap { m in
      m.bytesAfter.map { ImageFigures(before: m.bytesBefore, after: $0, measuredAt: m.measuredAt) }
    }
    switch run {
    case .measuring?:
      return .measuring
    case .replacing?:
      return .replacing(figures)
    case let .replaced(optimized, _, _, _)? where optimized > 0:
      if let replacement { return .replaced(replacement) }
    default:
      break
    }
    if let busy { return .busy(busy) }
    switch run {
    case nil, .measuring?, .replacing?:
      return .notMeasured
    case let .measured(outcome)?:
      if outcome.willShrink > 0, let figures { return .result(figures) }
      if outcome.alreadySmall > 0 || measurement?.outcome == .notSmaller {
        return .notSmaller(
          bytesBefore: measurement?.bytesBefore ?? 0, bytesAfter: measurement?.bytesAfter)
      }
      return .skipped(measurement?.outcome ?? .unreadable)
    case .replaced?:
      return .failed("Nothing was replaced. Measure again.")
    case let .failed(message)?:
      return .failed(message)
    }
  }

  /// The result box for `state`; nil while nothing is measured.
  static func imageBox(
    _ state: ImageState, quality: CompressionQuality, pages: Int?, isPNG: Bool = false,
    now: Date, calendar: Calendar = .current
  ) -> ResultBox? {
    switch state {
    case .notMeasured:
      return nil
    case .measuring:
      return ResultBox(title: "Measuring…", trailing: "keeps going if closed")
    case let .result(figures):
      return ResultBox(
        title: sizes(figures), saved: "−\(figures.percent)%",
        detail:
          "Measured \(measuredText(figures.measuredAt, now: now, calendar: calendar)). "
          + (isPNG ? "Stays a PNG at the same URL." : "Replaces the file at the same URL."))
    case let .notSmaller(before, after):
      return ResultBox(
        title: "Already small enough.",
        detail: notSmallerReason(quality: quality, before: before, after: after))
    case let .skipped(outcome):
      return ResultBox(title: "Can’t optimize this image.", detail: "Skipped: \(outcome.label).")
    case let .replacing(figures):
      return ResultBox(
        title: figures.map(sizes) ?? "Replacing",
        saved: figures.map { "−\($0.percent)%" }, progress: "Replacing…")
    case let .busy(busy):
      return ResultBox(title: busy.title, detail: busy.detail)
    case let .replaced(replacement):
      var detail = "\(replacedTimeText(replacement.at, now: now, calendar: calendar)). Same URL"
      if let pages, pages > 0 {
        detail += ", \(PinaxFormat.count(pages, singular: "page")) \(pages == 1 ? "uses" : "use") it."
      } else {
        detail += "."
      }
      return ResultBox(
        title: "Replaced · \(PinaxFormat.fileSize(replacement.bytesAfter))",
        saved: "−\(PinaxFormat.fileSize(replacement.savedBytes))", detail: detail)
    case let .failed(message):
      return ResultBox(title: message, isError: true)
    }
  }

  /// The buttons under the box. Replace is primary once there is a result.
  static func imageButtons(_ state: ImageState) -> [ImageButton] {
    switch state {
    case .notMeasured:
      return [ImageButton(action: .measure, isPrimary: true, isEnabled: true)]
    case .measuring, .busy:
      return [ImageButton(action: .measure, isPrimary: true, isEnabled: false)]
    case .result:
      return [
        ImageButton(action: .measureAgain, isPrimary: false, isEnabled: true),
        ImageButton(action: .replace, isPrimary: true, isEnabled: true),
      ]
    case .replacing:
      return [
        ImageButton(action: .measureAgain, isPrimary: false, isEnabled: false),
        ImageButton(action: .replace, isPrimary: true, isEnabled: false),
      ]
    case .failed:
      return [ImageButton(action: .measureAgain, isPrimary: true, isEnabled: true)]
    case .notSmaller, .skipped, .replaced:
      return []
    }
  }

  /// "682 kB → 512 kB".
  private static func sizes(_ figures: ImageFigures) -> String {
    "\(PinaxFormat.fileSize(figures.before)) → \(PinaxFormat.fileSize(figures.after))"
  }

  /// "At 85% it would be 21 kB, larger than 20 kB now."
  static func notSmallerReason(quality: CompressionQuality, before: Int64, after: Int64?) -> String {
    let at = "At \(quality.percent)%"
    guard let after else { return "\(at) it would not save enough." }
    if after >= before {
      return "\(at) it would be \(PinaxFormat.fileSize(after)), larger than \(PinaxFormat.fileSize(before)) now."
    }
    return "\(at) it would be \(PinaxFormat.fileSize(after)), too little saved on \(PinaxFormat.fileSize(before))."
  }

  /// "just now" within a minute, else "today at 21:20".
  static func measuredText(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    if now.timeIntervalSince(date) < 60 { return "just now" }
    let text = replacedTimeText(date, now: now, calendar: calendar)
    return text.hasPrefix("Today") ? "today" + text.dropFirst("Today".count) : text
  }

  /// "Today at 21:24", else "3 Dec 2026 at 21:24".
  static func replacedTimeText(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: now) { return "Today at \(time)" }
    return "\(date.formatted(date: .abbreviated, time: .omitted)) at \(time)"
  }
}

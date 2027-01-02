import AppKit
import CatalogCore
import QuartzCore
import SwiftUI

// What List cards and Shelf cells share — the status drawn on the
// thumbnail itself, the one move-to-project menu behind three entries, and
// the hover-aware button styles.

/// Public link failure details resolved for a landed Drop Zone card.
struct DropZoneLinkWarning: Equatable {
  let backendSlug: String
  let host: String
  let failure: PublicLinkFailureKind
  let tooltip: String

  @MainActor
  static func resolve(
    card: DropZoneModel.UploadCard,
    in linkHealth: PublicLinkHealthStore?
  ) -> DropZoneLinkWarning? {
    guard case .done(let outcome) = card.phase, !outcome.deduplicated,
      let linkHealth
    else { return nil }
    let urlHost = DomainHost.host(outcome.url)
    let entry =
      (card.backendSlug.flatMap { linkHealth.entry(forBackendSlug: $0) })
      ?? (urlHost.isEmpty ? nil : linkHealth.entry(forHost: urlHost))
    guard let entry,
      case let .checked(.unreachable(failure, _), _) = entry.state
    else { return nil }
    let slug = card.backendSlug ?? entry.backendSlug
    let host = urlHost.isEmpty ? entry.host : urlHost
    return DropZoneLinkWarning(
      backendSlug: slug,
      host: host,
      failure: failure,
      tooltip: tooltip(
        backendSlug: slug, host: host, failure: failure, compression: card.compression)
    )
  }

  static func tooltip(
    backendSlug: String,
    host: String,
    failure: PublicLinkFailureKind,
    compression: CardCompression?
  ) -> String {
    var lines = [
      "Uploaded to \(backendSlug), but the public link doesn't open.",
      "\(host): \(failure.shortReason).",
    ]
    if let compression {
      if let percent = compression.percentChange {
        if let formatChange = compression.formatChange {
          lines.append("Compressed \(percent) · \(formatChange).")
        } else {
          lines.append("Compressed \(percent).")
        }
      } else if let formatChange = compression.formatChange {
        lines.append("Compressed \(formatChange).")
      }
    }
    lines.append("Click to open Backend Settings.")
    return lines.joined(separator: "\n")
  }
}

/// What a card's phase reads as: the status layer's accessibility
/// label, the List's words, the Shelf's one word, and its tooltip.
struct DropZoneCardStatus: Equatable {
  enum Kind: Equatable {
    case waiting, compressing, uploading, review, uploaded, inLibrary, failed

    /// Not landed yet: the picture is dimmed inside a ring.
    var isPending: Bool { self == .waiting || self == .compressing || self == .uploading }
  }

  /// What a landed, recompressed upload adds after its time.
  struct Savings: Equatable {
    /// "−87%"; nil when the size barely changed.
    let percent: String?
    /// The percentage is a saving, and drawn as one.
    let isSaving: Bool
    /// "HEIC → JPEG"; nil when the format stayed.
    let formatChange: String?
  }

  static let gettingImage = "Getting image…"
  static let notReceived = "Couldn’t get the image"

  let kind: Kind
  let accessibilityLabel: String
  let listText: String
  let shelfText: String
  let help: String?
  /// The Shelf word's tooltip: `help`, under the sizes of a recompressed
  /// upload.
  private(set) var shelfHelp: String?
  /// "Just now" alone, and what follows it; set together, or not at all.
  private(set) var when: String?
  private(set) var savings: Savings?
  /// A card held for review: what each choice sends.
  private(set) var review: Review?
  /// Non-nil when the card's public domain failed its link check.
  private(set) var linkWarning: DropZoneLinkWarning?

  /// A reviewed card's words: the copy's sizes while its switch is on, the
  /// original's (and the copy's, set back) while it is off, or why there is
  /// no copy.
  struct Review: Equatable {
    /// The switch is on.
    let compresses: Bool
    let canCompress: Bool
    /// "4.6 MB → 336 kB", "640 kB", or "Original · not smaller".
    let lead: String
    /// "→ 188 kB": the copy that will not be sent, drawn stepped back.
    let unsent: String?
    let percent: String?
    let isSaving: Bool
    let formatChange: String?
    /// The Shelf's lead: "336 kB", "640 kB", or "Not smaller".
    let shelfLead: String
    /// The List's meta line: "6000 × 4000 → 2048 × 1365", "1920 × 480", or
    /// "2880 × 1800 · 412 kB".
    let meta: String
    /// Everything, for the Shelf's tooltip.
    let help: String

    init(prepared: PreparedDrop, useOriginal: Bool) {
      let sourceSize = prepared.sourceByteSize.map(PinaxFormat.fileSize)
      let sourceDimensions = PinaxFormat.dimensions(
        width: prepared.sourceWidth, height: prepared.sourceHeight)
      guard let copy = prepared.compression else {
        compresses = false
        canCompress = false
        unsent = nil
        percent = nil
        isSaving = false
        formatChange = nil
        // A format the user keeps is not a failure to compress: its size
        // says enough, beside the pill that names it.
        if let sourceSize, DropZoneConvertChoice(prepared: prepared)?.keepsOriginal == true {
          lead = sourceSize
          shelfLead = sourceSize
          meta = sourceDimensions ?? ""
          help = [sourceSize, sourceDimensions].compactMap(\.self).joined(separator: " · ")
          return
        }
        let reason = prepared.originalReason ?? .notSmaller
        lead = Self.note(reason)
        shelfLead = Self.shortNote(reason)
        meta = [sourceDimensions, sourceSize].compactMap(\.self).joined(separator: " · ")
        help = meta
        return
      }
      compresses = !useOriginal
      canCompress = true
      percent = compresses ? copy.percentChange : nil
      isSaving = copy.isSmaller
      formatChange = compresses ? copy.formatChange : nil
      let copySize = PinaxFormat.fileSize(copy.byteSize)
      let original = sourceSize ?? PinaxFormat.fileSize(copy.sourceByteSize)
      let copyDimensions = PinaxFormat.dimensions(width: copy.width, height: copy.height)
      if compresses {
        lead = copy.sizeChange
        unsent = nil
        shelfLead = copySize
        meta =
          sourceDimensions != nil && copyDimensions != nil && sourceDimensions != copyDimensions
          ? "\(sourceDimensions!) → \(copyDimensions!)" : (copyDimensions ?? sourceDimensions ?? "")
      } else {
        lead = original
        unsent = "→ \(copySize)"
        shelfLead = original
        meta = sourceDimensions ?? ""
      }
      help = [copy.sizeChange, copyDimensions, copy.formatChange].compactMap(\.self)
        .joined(separator: " · ")
    }

    static func note(_ reason: PreparedDrop.OriginalReason) -> String {
      switch reason {
      case .notSmaller: "Original · not smaller"
      case .notCompressible: "Original · not compressible"
      case .inLibrary: "Already in library"
      }
    }

    static func shortNote(_ reason: PreparedDrop.OriginalReason) -> String {
      switch reason {
      case .notSmaller: "Not smaller"
      case .notCompressible: "Original"
      case .inLibrary: "In library"
      }
    }

    var listText: String {
      [[lead, unsent].compactMap(\.self).joined(separator: " "), percent, formatChange]
        .compactMap(\.self).joined(separator: " · ")
    }

    var shelfText: String {
      [[shelfLead, unsent].compactMap(\.self).joined(separator: " "), percent]
        .compactMap(\.self).joined(separator: " · ")
    }
  }

  @MainActor
  init(
    card: DropZoneModel.UploadCard,
    now: Date = Date(),
    linkHealth: PublicLinkHealthStore? = nil
  ) {
    switch card.phase {
    case .receiving:
      self.init(
        .waiting, "Getting image", Self.gettingImage, Self.gettingImage, nil)
    case .waiting:
      self.init(.waiting, "Waiting", "Waiting…", "Waiting", nil)
    case .compressing:
      self.init(.compressing, "Compressing", "Compressing…", "Compressing", nil)
    case .uploading:
      self.init(.uploading, "Uploading", "Uploading…", "Uploading", nil)
    case .review where card.isRecompressing:
      self.init(.compressing, "Compressing", "Compressing…", "Compressing", nil)
    case .review(let useOriginal):
      let review = Review(
        prepared: card.prepared ?? PreparedDrop(fileURL: card.fileURL, projectSlug: card.projectSlug),
        useOriginal: useOriginal)
      self.init(.review, "Ready to upload", review.listText, review.shelfText, nil)
      self.review = review
      shelfHelp = review.help
    case .done(let outcome) where outcome.deduplicated:
      self.init(
        .inLibrary, "Already in library", "Already in library", "In library",
        "Same image is already in Pinax; no bytes were uploaded.")
    case .done(let outcome):
      let warning = DropZoneLinkWarning.resolve(card: card, in: linkHealth)
      let when = Self.uploadedWhen(card: card, outcome: outcome, now: now)
      let savings = card.compression.map {
        Savings(
          percent: $0.percentChange, isSaving: $0.isSmaller, formatChange: $0.formatChange)
      }
      if let warning {
        let list = ["Public link down", savings?.percent].compactMap(\.self).joined(separator: " · ")
        self.init(.uploaded, "Uploaded", list, "Link down", warning.tooltip)
        self.linkWarning = warning
        self.savings = savings
      } else if let savings {
        let short = [when, savings.percent].compactMap(\.self).joined(separator: " · ")
        let full = [short, savings.formatChange].compactMap(\.self).joined(separator: " · ")
        self.init(.uploaded, "Uploaded", full, short, outcome.url)
        self.when = when
        self.savings = savings
      } else {
        self.init(.uploaded, "Uploaded", when, when, outcome.url)
      }
    case .failed where card.isNotReceived:
      self.init(.failed, Self.notReceived, Self.notReceived, Self.notReceived, nil)
    case .failed(let message):
      self.init(.failed, "Failed", "Couldn’t upload", "Failed", message)
    }
    if linkWarning == nil, case .done(let outcome) = card.phase, let compression = card.compression {
      let sizes = [
        PinaxFormat.dimensions(width: outcome.width, height: outcome.height),
        compression.sizeChange, compression.formatChange,
      ].compactMap(\.self).joined(separator: " · ")
      shelfHelp = [sizes, help].compactMap(\.self).joined(separator: "\n")
    }
  }

  private init(_ kind: Kind, _ label: String, _ list: String, _ shelf: String, _ help: String?) {
    self.kind = kind
    accessibilityLabel = label
    listText = list
    shelfText = shelf
    self.help = help
    shelfHelp = help
  }

  /// "Just now" for the first minute of a landing this run; otherwise how
  /// long ago the catalog says it was uploaded.
  static func uploadedWhen(
    card: DropZoneModel.UploadCard, outcome: UploadOutcome, now: Date
  ) -> String {
    if let landedAt = card.landedAt, now.timeIntervalSince(landedAt) < 60 { return "Just now" }
    return PinaxFormat.relativeDate(outcome.uploadedAt, now: now)
  }
}

/// How the status layer moves: the arc turns and the
/// fresh-upload glow fades — unless Reduce Motion is on, when the arc is a
/// still quarter and the glow simply goes.
struct DropZoneMotion: Equatable {
  /// The dotted ring's dots travel round while compressing.
  var ringMarches = false
  /// The upload ring fills from 12 o'clock while uploading.
  var ringFills = false
  /// A fresh upload's full ring fades out.
  var ringFades = false
}

/// Each card's status motion as its view drew it, in card order of
/// reporting — read by a hosted test, never by the panel.
struct DropZoneMotionKey: PreferenceKey {
  static var defaultValue: [UUID: DropZoneMotion] = [:]
  static func reduce(value: inout [UUID: DropZoneMotion], nextValue: () -> [UUID: DropZoneMotion]) {
    value.merge(nextValue()) { _, new in new }
  }
}

/// The one menu behind all three move entries (the card's
/// `folder.badge.plus`, its project token, and its context menu's
/// Projects ▸): No project, then every project, the card's own checked.
/// Choosing one moves the asset through `DropZoneModel.changeProject`.
enum DropZoneProjectMenu {
  struct Item: Equatable, Identifiable {
    let slug: String?
    let title: String
    let isChecked: Bool
    var id: String { slug ?? "" }
  }

  static let help = "Move to Project…"

  static func items(projects: [Project], current: String?) -> [Item] {
    [Item(slug: nil, title: "No project", isChecked: current == nil)]
      + projects.map { Item(slug: $0.slug, title: $0.name, isChecked: $0.slug == current) }
  }
}

/// The menu's rows, as checkable toggles. Choosing the checked row again is
/// a no-op in the model.
struct DropZoneProjectMenuItems: View {
  let card: DropZoneModel.UploadCard
  @ObservedObject var model: DropZoneModel

  var body: some View {
    ForEach(DropZoneProjectMenu.items(projects: model.projects, current: card.projectSlug)) { item in
      Toggle(
        item.title,
        isOn: Binding(
          get: { item.isChecked },
          set: { _ in model.changeProject(card.id, to: item.slug) }))
    }
  }
}

/// A card's project name, "No project" when it has none.
func dropZoneProjectName(_ slug: String?, in projects: [Project]) -> String {
  if let slug, let project = projects.first(where: { $0.slug == slug }) { return project.name }
  return "No project"
}

extension DropZoneCardStatus {
  /// `listText` as drawn: a saving's percentage in its own hue, semibold;
  /// a copy that will not be sent in `unsent`.
  /// Without `format` for a card whose convert pill says it instead.
  func listWords(saving: Color, unsent: Color = .secondary, format: Bool = true) -> Text {
    if let review {
      return Self.reviewWords(
        review, lead: review.lead, saving: saving, unsent: unsent, format: format)
    }
    guard let when, let savings else { return Text(listText) }
    var words = Text(when)
    if let percent = savings.percent {
      words = Text("\(words) · \(Self.percentWord(percent, savings.isSaving, saving))")
    }
    if let formatChange = savings.formatChange {
      words = Text("\(words) · \(formatChange)")
    }
    return words
  }

  /// A reviewed card's words on a narrow List card: the copy's size alone,
  /// without the size it came from (`412 kB · −87%`).
  func reviewShortWords(saving: Color, unsent: Color = .secondary) -> Text? {
    guard let review else { return nil }
    return Self.reviewWords(
      review, lead: review.shelfLead, saving: saving, unsent: unsent, format: false)
  }

  /// The Shelf's word as drawn: `shelfText`, or with `short` only the
  /// percentage, for a cell too narrow for both.
  func shelfWords(saving: Color, unsent: Color = .secondary, short: Bool = false) -> Text {
    if let review {
      return Self.reviewWords(
        review, lead: review.shelfLead, saving: saving, unsent: unsent, format: false)
    }
    guard let when, let savings, let percent = savings.percent else { return Text(shelfText) }
    let word = Self.percentWord(percent, savings.isSaving, saving)
    return short ? word : Text("\(when) · \(word)")
  }

  private static func reviewWords(
    _ review: Review, lead: String, saving: Color, unsent: Color, format: Bool
  ) -> Text {
    var words = Text(lead)
    if let copy = review.unsent {
      words = Text("\(words) \(Text(copy).foregroundStyle(unsent))")
    }
    if let percent = review.percent {
      words = Text("\(words) · \(percentWord(percent, review.isSaving, saving))")
    }
    if format, let formatChange = review.formatChange {
      words = Text("\(words) · \(formatChange)")
    }
    return words
  }

  private static func percentWord(_ percent: String, _ isSaving: Bool, _ hue: Color) -> Text {
    isSaving ? Text(percent).foregroundStyle(hue).fontWeight(.semibold) : Text(percent)
  }
}

// MARK: - The status layer

/// The thumbnail with its status drawn on it: pending images are
/// dimmed inside a ring (travelling dots around a glass knob while
/// compressing, a filling arc while uploading); a fresh upload
/// glows briefly; a deduplicated one has a see-through copy behind it; a
/// failed one is grey with a glass retry knob.
struct StatusThumbnail: View {
  let card: DropZoneModel.UploadCard
  /// nil = as wide as offered (Shelf).
  let width: CGFloat?
  let height: CGFloat
  let radius: CGFloat
  let knob: CGFloat
  let reducesMotion: Bool
  let retry: DropZoneCardAction
  @Environment(\.colorScheme) private var colorScheme
  /// When this view saw the upload begin; the ring's fill counts from here.
  @State private var uploadStart: Date?
  /// Set once a fresh upload's ring has closed and faded, so its timeline
  /// stops.
  @State private var ringFinished = false

  private var palette: DropZonePalette { .of(colorScheme) }
  private var status: DropZoneCardStatus { DropZoneCardStatus(card: card) }
  private typealias M = DesignMetrics.dropZone

  var body: some View {
    image
      .frame(width: width, height: height)
      .frame(maxWidth: width == nil ? .infinity : nil)
      .clipShape(shape(radius))
      .opacity(status.kind.isPending ? M.pendingImageOpacity : 1)
      .saturation(status.kind == .failed ? 0 : 1)
      .brightness(status.kind == .failed ? M.failedImageBrightness : 0)
      .background { dedupeCopy }
      .overlay { paperRing }
      .dropZoneStatusRing(statusRing, id: card.id)
      .overlay { compressingKnob }
      .overlay { retryKnob }
      .overlay {
        // The layer's own extent: the farthest any status drawing reaches.
        // Measured on the enlarged clear box itself: a frame read after the
        // negative padding is the image's again.
        Color.clear
          .dropZoneLayout(.statusLayer, card: card.id)
          .padding(-layerOutset)
          .allowsHitTesting(false)
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(status.accessibilityLabel)
      .modifier(CardMotionReporter(cardID: card.id, motion: motion))
      // A new phase cross-fades the status; the card itself stays put.
      .animation(DropZonePanelMotion.status(reducesMotion: reducesMotion), value: status.kind)
      .onChange(of: status.kind, initial: true) { _, kind in
        if kind == .uploading {
          if uploadStart == nil { uploadStart = Date() }
        } else if kind != .uploaded {
          uploadStart = nil
          ringFinished = false
        }
      }
      .task(id: card.landedAt) {
        guard let landedAt = card.landedAt else {
          ringFinished = false
          return
        }
        let left = UploadRing.finishTime - Date().timeIntervalSince(landedAt)
        if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
        if !Task.isCancelled { ringFinished = true }
      }
  }

  private var motion: DropZoneMotion {
    DropZoneMotion(
      ringMarches: status.kind == .compressing && !reducesMotion,
      ringFills: status.kind == .uploading && !reducesMotion,
      ringFades: status.kind == .uploaded && card.landedAt != nil && !ringFinished
        && !reducesMotion)
  }

  private struct CardMotionReporter: ViewModifier {
    let cardID: UUID
    let motion: DropZoneMotion

    func body(content: Content) -> some View {
      if DropZoneLayoutCapture.isEnabled {
        content.preference(key: DropZoneMotionKey.self, value: [cardID: motion])
      } else {
        content
      }
    }
  }

  private var layerOutset: CGFloat {
    switch status.kind {
    case .waiting, .compressing, .uploading: M.ringReach
    case .inLibrary: M.statusOutset
    case .uploaded: ringFinished || card.landedAt == nil ? 0 : M.ringReach
    case .review, .failed: 0
    }
  }

  private func shape(_ radius: CGFloat) -> RoundedRectangle {
    RoundedRectangle(cornerRadius: radius, style: .continuous)
  }

  /// The picture in a box that takes the size it is offered: a filled
  /// image never widens the box (it is clipped to it).
  private var image: some View {
    DropZoneThumbnailImage(thumbnail: card.thumbnail)
  }

  @ViewBuilder
  private var dedupeCopy: some View {
    if status.kind == .inLibrary {
      image
        .clipShape(shape(radius))
        .opacity(M.dedupeCopyOpacity)
        .padding(
          EdgeInsets(
            top: -M.dedupeOffset, leading: M.dedupeOffset, bottom: M.dedupeOffset,
            trailing: -M.dedupeOffset))
    }
  }

  @ViewBuilder
  private var paperRing: some View {
    if status.kind == .inLibrary {
      shape(radius).strokeBorder(palette.paper, lineWidth: M.paperRingWidth)
    }
  }

  /// The ring just outside the image: its track faint while waiting;
  /// while uploading it fills clockwise from 12 o'clock; once landed it
  /// closes and fades out. The upload pipeline reports no byte progress:
  /// the fill is the time since the upload began (`UploadRing.fill`),
  /// never reaching full until the upload lands. Compression reports no
  /// progress either, so its dots only travel round; with Reduce Motion
  /// they stand still.
  private var statusRing: DropZoneStatusRing? {
    let fresh = status.kind == .uploaded && card.landedAt != nil && !ringFinished
    let mode: StatusRingMode
    switch status.kind {
    case .waiting: mode = .waiting
    case .uploading: mode = .uploading(startedAt: uploadStart)
    case .compressing:
      mode = .compressing(dotPitch: knob > M.knobList ? M.ringDotPitchLarge : M.ringDotPitch)
    case .uploaded where fresh:
      mode = .landing(startedAt: uploadStart, landedAt: card.landedAt!)
    default: return nil
    }
    return DropZoneStatusRing(
      radius: radius + M.ringOutset, mode: mode, reducesMotion: reducesMotion,
      trackColor: palette.track, activeColor: palette.uploading)
  }

  @ViewBuilder
  private var compressingKnob: some View {
    if status.kind == .compressing {
      glassKnob(CompressingRing.symbol)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }

  /// A white symbol on a small round of dark glass over the picture.
  private func glassKnob(_ symbol: String) -> some View {
    Image(systemName: symbol)
      .fontWeight(.semibold)
      .imageScale(knob > M.knobList ? .large : .small)
      .foregroundStyle(.white)
      .frame(width: knob, height: knob)
      .background(.ultraThinMaterial, in: Circle())
      .background(Color.black.opacity(M.knobScrim), in: Circle())
      .environment(\.colorScheme, .dark)
  }

  @ViewBuilder
  private var retryKnob: some View {
    if status.kind == .failed, !card.isNotReceived {
      Button(action: retry.perform) {
        glassKnob(retry.symbol)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .help(retry.help)
      .accessibilityLabel(retry.help)
      .dropZoneLayout(.retry, card: card.id)
    }
  }
}

/// The compressing state's symbol and the travel of its dots.
enum CompressingRing {
  static let symbol = "arrow.down.right.and.arrow.up.left"
  /// Points a second along the path.
  static let speed: Double = 10

  /// Clockwise, like the upload ring's fill; one dot spacing per cycle.
  static func phase(at date: Date, spacing: CGFloat) -> CGFloat {
    guard spacing > 0 else { return 0 }
    let travelled = date.timeIntervalSinceReferenceDate * speed
    return -CGFloat(travelled.truncatingRemainder(dividingBy: Double(spacing)))
  }
}

/// The upload ring's fill and opacity at a moment: while uploading the
/// fill eases towards (never reaching) `UploadRing.ceiling`; once landed
/// it closes to full over `closeTime`, then fades over `fadeTime`. A card
/// first seen after it landed starts closed.
enum UploadRing {
  static let ceiling: Double = 0.92
  /// Seconds for the fill to cover about 63 % of the way to the ceiling.
  static let pace: Double = 2.5
  /// Total duration of the ease-out Core Animation stroke fill toward `ceiling`.
  static let fillDuration: Double = 12.0
  static let closeTime: Double = 0.25
  static let fadeTime: Double = 0.8
  static var finishTime: Double { closeTime + fadeTime }

  static func fill(after seconds: Double) -> Double {
    ceiling * (1 - exp(-max(seconds, 0) / pace))
  }

  static func at(_ now: Date, startedAt: Date?, landedAt: Date?) -> (fill: Double, opacity: Double) {
    guard let landedAt else {
      return (fill(after: startedAt.map { now.timeIntervalSince($0) } ?? 0), 1)
    }
    let reached = startedAt.map { fill(after: landedAt.timeIntervalSince($0)) } ?? 1
    let since = now.timeIntervalSince(landedAt)
    let closing = min(max(since / closeTime, 0), 1)
    let fading = min(max((since - closeTime) / fadeTime, 0), 1)
    return (reached + (1 - reached) * closing, 1 - fading)
  }
}

/// A rounded rectangle traced clockwise from the middle of its top edge,
/// so a trim from 0 starts at 12 o'clock.
struct UploadRingShape: Shape {
  let radius: CGFloat

  func path(in rect: CGRect) -> Path {
    let r = min(radius, rect.width / 2, rect.height / 2)
    var path = Path()
    path.move(to: CGPoint(x: rect.midX, y: rect.minY))
    path.addArc(
      tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
      tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: r)
    path.addArc(
      tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
      tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: r)
    path.addArc(
      tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
      tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: r)
    path.addArc(
      tangent1End: CGPoint(x: rect.minX, y: rect.minY),
      tangent2End: CGPoint(x: rect.midX, y: rect.minY), radius: r)
    path.closeSubpath()
    return path
  }

  /// The spacing closest to `pitch` that divides the outline into a whole
  /// number of parts.
  func dotSpacing(in size: CGSize, near pitch: CGFloat) -> CGFloat {
    let r = min(radius, size.width / 2, size.height / 2)
    let length = 2 * (size.width - 2 * r) + 2 * (size.height - 2 * r) + 2 * .pi * r
    guard length > 0, pitch > 0 else { return pitch }
    return length / max((length / pitch).rounded(), 1)
  }
}

/// What a `StatusRingView` draws and animates on the Core Animation render server.
enum StatusRingMode: Equatable {
  case waiting
  case uploading(startedAt: Date?)
  case landing(startedAt: Date?, landedAt: Date)
  case compressing(dotPitch: CGFloat)
}

/// Hosts `StatusRingNSView` so upload, landing-fade, and compressing rings
/// run on Core Animation layers without invalidating SwiftUI layout per frame.
struct StatusRingView: NSViewRepresentable {
  let radius: CGFloat
  let mode: StatusRingMode
  let reducesMotion: Bool
  let trackColor: Color
  let activeColor: Color

  func makeNSView(context: Context) -> StatusRingNSView {
    let view = StatusRingNSView()
    apply(to: view, context: context)
    return view
  }

  func updateNSView(_ nsView: StatusRingNSView, context: Context) {
    apply(to: nsView, context: context)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: StatusRingNSView, context: Context)
    -> CGSize?
  {
    proposal.replacingUnspecifiedDimensions()
  }

  private func apply(to view: StatusRingNSView, context: Context) {
    let env = context.environment
    view.configure(
      radius: radius,
      mode: mode,
      reducesMotion: reducesMotion,
      trackColor: trackColor.resolve(in: env).cgColor,
      activeColor: activeColor.resolve(in: env).cgColor)
  }
}

/// Core Animation `CAShapeLayer`-backed status ring.
///
/// Uses top-left flipped view coordinates so `UploadRingShape.path(in:)` traces
/// clockwise from 12 o'clock identically to SwiftUI. Automatically pauses and
/// removes animations whenever Reduce Motion is enabled, the view is hidden,
/// or the host `NSWindow` is missing, hidden, closing, or occluded.
final class StatusRingNSView: NSView {
  static let uploadStrokeEndKey = "pinax.statusRing.uploadStrokeEnd"
  static let landingOpacityKey = "pinax.statusRing.landingOpacity"
  static let compressingDashPhaseKey = "pinax.statusRing.compressingDashPhase"

  private enum AppliedAnimationState: Equatable {
    case idle
    case uploading(startedAt: Date)
    case landing(startedAt: Date?, landedAt: Date)
    case compressing(spacing: CGFloat)
  }

  let containerLayer = CALayer()
  let trackLayer = CAShapeLayer()
  let activeLayer = CAShapeLayer()

  private var radius: CGFloat = 0
  private var mode: StatusRingMode = .waiting
  private var reducesMotion = false
  private var trackColor: CGColor = NSColor.clear.cgColor
  private var activeColor: CGColor = NSColor.clear.cgColor
  private var lastLayoutSize: CGSize = .zero
  private var currentDotSpacing: CGFloat = 0
  private var fallbackUploadStart: Date?
  private var appliedAnimationState: AppliedAnimationState = .idle
  private var isWindowClosing = false
  private weak var observedWindow: NSWindow?
  nonisolated(unsafe) private var visibilityObservation: NSKeyValueObservation?

  override var isFlipped: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    let lineWidth = DesignMetrics.dropZone.ringWidth
    containerLayer.allowsGroupOpacity = true

    trackLayer.fillColor = nil
    trackLayer.lineWidth = lineWidth
    trackLayer.strokeStart = 0
    trackLayer.strokeEnd = 1

    activeLayer.fillColor = nil
    activeLayer.lineWidth = lineWidth
    activeLayer.lineCap = .round
    activeLayer.strokeStart = 0
    activeLayer.strokeEnd = 1

    containerLayer.addSublayer(trackLayer)
    containerLayer.addSublayer(activeLayer)
    layer?.addSublayer(containerLayer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  deinit {
    NotificationCenter.default.removeObserver(self)
    visibilityObservation?.invalidate()
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  var hasActiveAnimations: Bool {
    !(activeLayer.animationKeys() ?? []).isEmpty
      || !(containerLayer.animationKeys() ?? []).isEmpty
  }

  var canAnimate: Bool {
    guard !reducesMotion, !isHiddenOrHasHiddenAncestor, !isWindowClosing, let window else {
      return false
    }
    return window.isVisible && Self.windowIsUnoccluded(window)
  }

  /// Whether the window is reported as on-screen by the window server. Tests
  /// replace this so headless runners, whose windows never report `.visible`,
  /// can drive occlusion deterministically.
  nonisolated(unsafe) static var windowIsUnoccluded: (NSWindow) -> Bool = {
    $0.occlusionState.contains(.visible)
  }

  func configure(
    radius: CGFloat,
    mode: StatusRingMode,
    reducesMotion: Bool,
    trackColor: CGColor,
    activeColor: CGColor
  ) {
    let radiusChanged = self.radius != radius
    let pitchChanged: Bool =
      switch (self.mode, mode) {
      case (.compressing(let oldPitch), .compressing(let newPitch)): oldPitch != newPitch
      case (.compressing, _), (_, .compressing): true
      default: false
      }

    self.radius = radius
    self.mode = mode
    self.reducesMotion = reducesMotion
    self.trackColor = trackColor
    self.activeColor = activeColor

    if case .uploading(let startedAt) = mode {
      if let startedAt {
        fallbackUploadStart = startedAt
      } else if fallbackUploadStart == nil {
        fallbackUploadStart = Date()
      }
    } else if case .waiting = mode {
      fallbackUploadStart = nil
    } else if case .compressing = mode {
      fallbackUploadStart = nil
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    trackLayer.strokeColor = trackColor
    activeLayer.strokeColor = activeColor
    if radiusChanged || pitchChanged {
      updateGeometry()
    }
    CATransaction.commit()

    syncAnimationState()
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    containerLayer.frame = bounds
    trackLayer.frame = containerLayer.bounds
    activeLayer.frame = containerLayer.bounds
    if bounds.size != lastLayoutSize {
      lastLayoutSize = bounds.size
      updateGeometry()
    }
    CATransaction.commit()
    syncAnimationState()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    updateContentsScale()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    observeWindow(window)
    updateContentsScale()
    syncAnimationState()
  }

  override func viewDidHide() {
    super.viewDidHide()
    syncAnimationState()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    syncAnimationState()
  }

  private func updateContentsScale() {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.contentsScale = scale
    containerLayer.contentsScale = scale
    trackLayer.contentsScale = scale
    activeLayer.contentsScale = scale
    CATransaction.commit()
  }

  private func observeWindow(_ newWindow: NSWindow?) {
    if observedWindow !== newWindow {
      NotificationCenter.default.removeObserver(self)
      visibilityObservation?.invalidate()
      visibilityObservation = nil
      observedWindow = newWindow
      isWindowClosing = false

      if let newWindow {
        NotificationCenter.default.addObserver(
          self,
          selector: #selector(windowOcclusionDidChange),
          name: NSWindow.didChangeOcclusionStateNotification,
          object: newWindow)
        NotificationCenter.default.addObserver(
          self,
          selector: #selector(windowWillClose),
          name: NSWindow.willCloseNotification,
          object: newWindow)
        visibilityObservation = newWindow.observe(\.isVisible, options: [.new]) {
          [weak self] window, _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            if window.isVisible { self.isWindowClosing = false }
            self.syncAnimationState()
          }
        }
      }
    }
  }

  @objc private func windowOcclusionDidChange(_ notification: Notification) {
    if let window, window.isVisible { isWindowClosing = false }
    syncAnimationState()
  }

  @objc private func windowWillClose(_ notification: Notification) {
    isWindowClosing = true
    syncAnimationState()
  }

  private func updateGeometry() {
    guard bounds.width > 0, bounds.height > 0 else {
      trackLayer.path = nil
      activeLayer.path = nil
      currentDotSpacing = 0
      return
    }
    let shape = UploadRingShape(radius: radius)
    let cgPath = shape.path(in: bounds).cgPath
    trackLayer.path = cgPath
    activeLayer.path = cgPath
    if case .compressing(let pitch) = mode {
      currentDotSpacing = shape.dotSpacing(in: bounds.size, near: pitch)
    } else {
      currentDotSpacing = 0
    }
  }

  private func syncAnimationState() {
    let desired = desiredAnimationState()
    if desired == appliedAnimationState && desired != .idle {
      return
    }

    let previousPresentationFill = currentUploadPresentationFill(for: desired)

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    removeRingAnimations()

    switch mode {
    case .waiting:
      applyWaitingState()
    case .uploading(let startedAt):
      applyUploadingState(startedAt: startedAt, desired: desired)
    case .landing(let startedAt, let landedAt):
      applyLandingState(
        startedAt: startedAt, landedAt: landedAt, desired: desired,
        previousPresentationFill: previousPresentationFill)
    case .compressing:
      applyCompressingState(desired: desired)
    }

    CATransaction.commit()
  }

  private func desiredAnimationState() -> AppliedAnimationState {
    guard canAnimate, bounds.width > 0, bounds.height > 0 else { return .idle }
    switch mode {
    case .waiting:
      return .idle
    case .uploading(let startedAt):
      return .uploading(startedAt: startedAt ?? fallbackUploadStart ?? Date())
    case .landing(let startedAt, let landedAt):
      return .landing(startedAt: startedAt, landedAt: landedAt)
    case .compressing:
      return currentDotSpacing > 0 ? .compressing(spacing: currentDotSpacing) : .idle
    }
  }

  private func currentUploadPresentationFill(for desired: AppliedAnimationState) -> Double? {
    guard case .landing = desired,
      activeLayer.animation(forKey: Self.uploadStrokeEndKey) != nil,
      let presentation = activeLayer.presentation()
    else { return nil }
    return min(max(Double(presentation.strokeEnd), 0), 1)
  }

  private func applyWaitingState() {
    containerLayer.opacity = 1
    trackLayer.isHidden = false
    activeLayer.isHidden = true
    appliedAnimationState = .idle
  }

  private func applyUploadingState(startedAt: Date?, desired: AppliedAnimationState) {
    let start = startedAt ?? fallbackUploadStart ?? Date()
    containerLayer.opacity = 1
    activeLayer.isHidden = false
    activeLayer.lineCap = .round
    activeLayer.lineDashPattern = nil
    activeLayer.lineDashPhase = 0
    guard !reducesMotion else {
      trackLayer.isHidden = true
      activeLayer.strokeEnd = 1
      appliedAnimationState = .idle
      return
    }
    trackLayer.isHidden = false
    let elapsed = max(Date().timeIntervalSince(start), 0)
    guard desired != .idle else {
      activeLayer.strokeEnd = CGFloat(UploadRing.fill(after: elapsed))
      appliedAnimationState = .idle
      return
    }
    activeLayer.strokeEnd = CGFloat(UploadRing.ceiling)
    if elapsed < UploadRing.fillDuration {
      let nowLayer = activeLayer.convertTime(CACurrentMediaTime(), from: nil)
      let animation = CABasicAnimation(keyPath: "strokeEnd")
      animation.fromValue = 0.0
      animation.toValue = UploadRing.ceiling
      animation.duration = UploadRing.fillDuration
      animation.beginTime = nowLayer - elapsed
      animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.15, 0.70, 0.30, 1.0)
      animation.fillMode = .both
      animation.isRemovedOnCompletion = false
      activeLayer.add(animation, forKey: Self.uploadStrokeEndKey)
    }
    appliedAnimationState = desired
  }

  private func applyLandingState(
    startedAt: Date?,
    landedAt: Date,
    desired: AppliedAnimationState,
    previousPresentationFill: Double?
  ) {
    activeLayer.lineCap = .round
    activeLayer.lineDashPattern = nil
    activeLayer.lineDashPhase = 0
    guard !reducesMotion else {
      containerLayer.opacity = 0
      trackLayer.isHidden = true
      activeLayer.isHidden = true
      appliedAnimationState = .idle
      return
    }
    let now = Date()
    let since = max(now.timeIntervalSince(landedAt), 0)
    if since >= UploadRing.finishTime {
      containerLayer.opacity = 0
      trackLayer.isHidden = false
      activeLayer.isHidden = false
      activeLayer.strokeEnd = 1
      appliedAnimationState = .idle
      return
    }
    guard desired != .idle else {
      let snapshot = UploadRing.at(now, startedAt: startedAt, landedAt: landedAt)
      trackLayer.isHidden = false
      activeLayer.isHidden = false
      activeLayer.strokeEnd = CGFloat(snapshot.fill)
      containerLayer.opacity = Float(snapshot.opacity)
      appliedAnimationState = .idle
      return
    }
    trackLayer.isHidden = false
    activeLayer.isHidden = false
    let reached =
      previousPresentationFill
      ?? startedAt.map { UploadRing.fill(after: landedAt.timeIntervalSince($0)) }
      ?? 1
    let nowLayer = containerLayer.convertTime(CACurrentMediaTime(), from: nil)
    let landTime = nowLayer - since

    activeLayer.strokeEnd = 1
    if reached < 1 && since < UploadRing.closeTime {
      let closeAnimation = CABasicAnimation(keyPath: "strokeEnd")
      closeAnimation.fromValue = reached
      closeAnimation.toValue = 1.0
      closeAnimation.duration = UploadRing.closeTime
      closeAnimation.beginTime = landTime
      closeAnimation.timingFunction = CAMediaTimingFunction(name: .linear)
      closeAnimation.fillMode = .both
      closeAnimation.isRemovedOnCompletion = false
      activeLayer.add(closeAnimation, forKey: Self.uploadStrokeEndKey)
    }

    containerLayer.opacity = 0
    let fadeAnimation = CABasicAnimation(keyPath: "opacity")
    fadeAnimation.fromValue = Float(1.0)
    fadeAnimation.toValue = Float(0.0)
    fadeAnimation.duration = UploadRing.fadeTime
    fadeAnimation.beginTime = landTime + UploadRing.closeTime
    fadeAnimation.timingFunction = CAMediaTimingFunction(name: .linear)
    fadeAnimation.fillMode = .both
    fadeAnimation.isRemovedOnCompletion = false
    containerLayer.add(fadeAnimation, forKey: Self.landingOpacityKey)
    appliedAnimationState = desired
  }

  private func applyCompressingState(desired: AppliedAnimationState) {
    containerLayer.opacity = 1
    trackLayer.isHidden = true
    activeLayer.isHidden = false
    activeLayer.strokeEnd = 1
    activeLayer.lineCap = .round
    if currentDotSpacing > 0 {
      activeLayer.lineDashPattern = [0, NSNumber(value: Double(currentDotSpacing))]
    } else {
      activeLayer.lineDashPattern = nil
    }
    guard case .compressing(let spacing) = desired else {
      activeLayer.lineDashPhase = 0
      appliedAnimationState = .idle
      return
    }
    activeLayer.lineDashPhase = 0
    let cycleDuration = Double(spacing) / CompressingRing.speed
    let initialPhase = CompressingRing.phase(at: Date(), spacing: spacing)
    let phaseOffset = Double(-initialPhase) / CompressingRing.speed
    let nowLayer = activeLayer.convertTime(CACurrentMediaTime(), from: nil)
    let animation = CABasicAnimation(keyPath: "lineDashPhase")
    animation.fromValue = 0.0
    animation.toValue = -Double(spacing)
    animation.duration = cycleDuration
    animation.beginTime = nowLayer - phaseOffset
    animation.repeatCount = .infinity
    animation.timingFunction = CAMediaTimingFunction(name: .linear)
    animation.isRemovedOnCompletion = true
    activeLayer.add(animation, forKey: Self.compressingDashPhaseKey)
    appliedAnimationState = desired
  }

  private func removeRingAnimations() {
    activeLayer.removeAnimation(forKey: Self.uploadStrokeEndKey)
    activeLayer.removeAnimation(forKey: Self.compressingDashPhaseKey)
    containerLayer.removeAnimation(forKey: Self.landingOpacityKey)
  }
}

/// Drives the 30-second relative timestamp update on landed cards while the
/// panel is visible, and avoids scheduling periodic wakeups when hidden.
struct DropZoneStatusTimeline<Content: View>: View {
  let isPaused: Bool
  @ViewBuilder let content: (Date) -> Content

  var body: some View {
    if isPaused {
      content(Date())
    } else {
      TimelineView(.periodic(from: .now, by: 30)) { context in
        content(context.date)
      }
    }
  }
}

/// The card buttons' icons and words, shared with the menu bar panel's
/// RECENT grid so the two never drift apart.
enum DropZoneCardActionStyle {
  static let linkSymbol = "link"
  static let markdownSymbol = "chevron.left.forwardslash.chevron.right"
  static let quickLookSymbol = "eye"
  static let linkHelp = "Copy URL"
  static let markdownHelp = "Copy Markdown"
  static let quickLookHelp = "Quick Look"
}

/// One icon button of a card: what it shows, says and does.
struct DropZoneCardAction: Identifiable {
  let id: String
  let symbol: String
  let help: String
  let perform: @MainActor () -> Void
}

// MARK: - Controls

/// An icon button with a rounded hover ground and the canvas's weight.
/// The control is a plain `Button`; no system style draws a hover ground on
/// macOS 15, so this style only adds that ground and the size. The Shelf's
/// bars and the remove button keep it; the header and List rows use
/// `DropZoneGlyphButtonStyle`.
struct DropZoneIconButtonStyle: ButtonStyle {
  var width: CGFloat = DesignMetrics.dropZone.iconButtonWidth
  var height: CGFloat = DesignMetrics.dropZone.iconButtonHeight
  var radius: CGFloat = DesignMetrics.dropZone.iconButtonRadius
  /// Over an image (the Shelf bar): white symbols on a dark scrim.
  var onImage = false

  func makeBody(configuration: Configuration) -> some View {
    HoverGround(
      configuration: configuration, width: width, height: height, radius: radius,
      onImage: onImage)
  }

  private struct HoverGround: View {
    let configuration: Configuration
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let onImage: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
      let palette = DropZonePalette.of(onImage ? .dark : colorScheme)
      let active = hovered && isEnabled
      configuration.label
        .fontWeight(.medium)
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(onImage ? Color.white : (hovered ? palette.primary : palette.secondary))
        .scaleEffect(
          DropZoneIconMotion.scale(
            hovered: active, pressed: configuration.isPressed && isEnabled,
            reducesMotion: reducesMotion))
        .frame(width: width, height: height)
        .background(
          active ? palette.buttonHover : Color.clear,
          in: RoundedRectangle(cornerRadius: radius))
        .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: DropZoneIconMotion.fade), value: active)
        .animation(.easeOut(duration: DropZoneIconMotion.fade), value: configuration.isPressed)
        .onHover { hovered = $0 }
    }
  }
}

/// An icon button's motion: the hover ground fades in
/// and out over about 120 ms; the symbol grows a little under the pointer
/// and shrinks a little while pressed — no bounce, no colour change. With
/// Reduce Motion only the ground fades; the symbol keeps its size.
enum DropZoneIconMotion {
  static let fade: Double = 0.12
  static let hoverScale: CGFloat = 1.06
  static let pressScale: CGFloat = 0.94

  static func scale(hovered: Bool, pressed: Bool, reducesMotion: Bool) -> CGFloat {
    if reducesMotion { return 1 }
    if pressed { return pressScale }
    return hovered ? hoverScale : 1
  }
}

/// The header's framed project pill: a filled, outlined pill whose
/// outline turns accent under the pointer. The control is a `Menu` shown as
/// a button; this style draws only the frame.
struct DropZonePillButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Pill(configuration: configuration)
  }

  private struct Pill: View {
    let configuration: Configuration
    @State private var hovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      let palette = DropZonePalette.of(colorScheme)
      let shape = RoundedRectangle(
        cornerRadius: DesignMetrics.dropZone.pillRadius, style: .continuous)
      configuration.label
        .padding(.horizontal, DesignMetrics.dropZone.pillPadding)
        .frame(height: DesignMetrics.dropZone.pillHeight)
        .background(palette.pillFill, in: shape)
        .overlay(
          shape.strokeBorder(
            hovered ? palette.accent : palette.pillStroke, lineWidth: DesignMetrics.dropZone.rimWidth))
        .opacity(configuration.isPressed ? 0.7 : 1)
        .contentShape(shape)
        .onHover { hovered = $0 }
    }
  }
}

/// The project token on a card: folder, name, chevron — itself the
/// move menu's button, a light ground under the pointer.
struct DropZoneTokenButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Token(configuration: configuration)
  }

  private struct Token: View {
    let configuration: Configuration
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      let palette = DropZonePalette.of(colorScheme)
      configuration.label
        .padding(.vertical, DesignMetrics.dropZone.tokenPaddingV)
        .padding(.horizontal, DesignMetrics.dropZone.tokenPaddingH)
        .background(
          hovered && isEnabled ? palette.buttonHover : palette.tokenFill,
          in: RoundedRectangle(cornerRadius: DesignMetrics.dropZone.tokenRadius))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
  }
}

/// The token, as the move menu.
struct DropZoneProjectToken: View {
  let card: DropZoneModel.UploadCard
  @ObservedObject var model: DropZoneModel
  let canMove: Bool
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    let name = dropZoneProjectName(card.projectSlug, in: model.projects)
    Menu {
      DropZoneProjectMenuItems(card: card, model: model)
    } label: {
      HStack(spacing: DesignMetrics.dropZone.tokenGap) {
        Image(systemName: "folder")
          .imageScale(.small)
        Text(name)
          .lineLimit(1)
          .truncationMode(.middle)
        Image(systemName: "chevron.down")
          .imageScale(.small)
      }
      .foregroundStyle(palette.secondary)
      .pinaxSecondary()
      .fontWeight(.medium)
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(DropZoneTokenButtonStyle())
    .fixedSize()
    .disabled(!canMove)
    .help(DropZoneProjectMenu.help)
    .accessibilityLabel("\(DropZoneProjectMenu.help) \(name)")
  }
}

/// The card's context menu — copy, look, Copy All Links; Show in Library
/// and Show Original in Finder; then Projects ▸, Retry on a failed card,
/// and Remove from Zone on a finished one. Shared by List and Shelf.
struct DropZoneCardContextMenu: View {
  let card: DropZoneModel.UploadCard
  @ObservedObject var model: DropZoneModel
  let actions: [DropZoneCardAction]
  let retry: DropZoneCardAction
  let canMove: Bool

  static let copyAllLinksTitle = "Copy All Links"
  static let showInLibraryTitle = "Show in Library"
  static let showOriginalTitle = "Show Original in Finder"

  var body: some View {
    ForEach(actions) { action in
      Button(action.help, action: action.perform)
        .disabled(!canMove)
    }
    Button(Self.copyAllLinksTitle) { model.copyAllLinks() }
      .disabled(!model.canCopyAllLinks)
    Divider()
    Button(Self.showInLibraryTitle) { model.showInLibrary(card.id) }
      .disabled(model.libraryTarget(for: card) == nil)
    Button(Self.showOriginalTitle) { model.showOriginalInFinder(card.id) }
      .disabled(!model.canShowOriginalInFinder(card))
    Divider()
    Menu("Projects") {
      DropZoneProjectMenuItems(card: card, model: model)
    }
    .disabled(!canMove)
    if case .failed = card.phase, !card.isNotReceived {
      Button(retry.help, action: retry.perform)
    }
    if DropZoneModel.canRemove(card) && !model.reviewBatch.contains(card.id) {
      Divider()
      Button(DropZoneRemoveButton.help) { model.removeCard(card.id) }
    }
  }
}

/// Plain-text warning button shown on Drop Zone List and Shelf cards when the
/// card's public domain check failed.
struct DropZoneLinkWarningButton: View {
  let title: String
  let iconSize: CGFloat
  let fontSize: CGFloat
  let tooltip: String
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: iconSize))
          .symbolRenderingMode(.palette)
          .foregroundStyle(
            PinaxPalette.LinkHealth.warningGlyph, PinaxPalette.LinkHealth.warningIcon)
        Text(title)
          .font(.system(size: fontSize, weight: .medium))
          .foregroundStyle(PinaxPalette.LinkHealth.warningText)
          .underline(isHovered)
          .lineLimit(1)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(tooltip)
    .accessibilityLabel(title)
    .onHover { inside in
      guard inside != isHovered else { return }
      isHovered = inside
      if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
    }
    .onDisappear {
      if isHovered {
        isHovered = false
        NSCursor.pop()
      }
    }
  }
}

// MARK: - List card

/// What a card's face is drawn from, so a change to one card leaves the
/// others as they are.
struct DropZoneCardKey: Equatable {
  private let id: UUID
  private let phase: DropZoneModel.UploadCard.Phase
  private let filename: String
  private let fileURL: URL
  private let projectSlug: String?
  private let moveError: String?
  private let landedAt: Date?
  private let compression: CardCompression?
  private let thumbnail: ObjectIdentifier?
  private let prepared: UUID?
  private let reconversion: UUID?
  private let backendSlug: String?
  private let isNotReceived: Bool
  private let isReviewed: Bool
  private let isAside: Bool
  private let linkWarning: DropZoneLinkWarning?
  private let isSettingsOpen: Bool
  private let projectNames: [String]

  @MainActor
  init(card: DropZoneModel.UploadCard, model: DropZoneModel, isSettingsOpen: Bool) {
    id = card.id
    phase = card.phase
    filename = card.filename
    fileURL = card.fileURL
    projectSlug = card.projectSlug
    moveError = card.moveError
    landedAt = card.landedAt
    compression = card.compression
    thumbnail = card.thumbnail.map(ObjectIdentifier.init)
    prepared = card.prepared?.id
    reconversion = card.reconversion?.token
    backendSlug = card.backendSlug
    isNotReceived = card.isNotReceived
    isReviewed = model.reviewBatch.contains(card.id)
    isAside = model.isAsideFromReview(card.id)
    linkWarning = DropZoneLinkWarning.resolve(card: card, in: model.linkHealth)
    self.isSettingsOpen = isSettingsOpen
    projectNames = model.projects.map { "\($0.slug) \($0.name)" }
  }
}

/// One dropped item as a List row: the 54 pt status thumbnail; the name; the
/// status words; size · bytes and the project token; the action row, always all
/// out. Every phase is the same height, so a card that finishes uploading does
/// not move the list — a failure's message takes the meta line's place.
struct ResultCardView: View, Equatable {
  let card: DropZoneModel.UploadCard
  /// Not observed: the list redraws a card when its key changes.
  let model: DropZoneModel
  @ObservedObject var state: DropZoneViewState
  var compact: Bool
  private let key: DropZoneCardKey

  init(
    card: DropZoneModel.UploadCard, model: DropZoneModel, state: DropZoneViewState,
    compact: Bool = false
  ) {
    self.card = card
    self.model = model
    self.state = state
    self.compact = compact
    key = DropZoneCardKey(
      card: card, model: model, isSettingsOpen: state.reviewSettings.target == .card(card.id))
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.key == rhs.key && lhs.compact == rhs.compact && lhs.model === rhs.model
      && lhs.state === rhs.state
  }
  @Environment(\.colorScheme) private var colorScheme
  @State private var hovered = false

  typealias Action = DropZoneCardAction
  private var palette: DropZonePalette { .of(colorScheme) }
  private typealias M = DesignMetrics.dropZone

  var body: some View {
    Group {
      if compact {
        compactRow.opacity(asideOpacity)
      } else {
        listRow
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    // The drop zone panel's container kind; lighter under the pointer.
    .modifier(DropZoneCardGround(hovered: hovered, compact: compact))
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DropZoneView.space)) } action: {
      state.hover.cardFrames[card.id] = $0
    }
    .overlay(alignment: .topTrailing) {
      if hovered && canRemove {
        DropZoneRemoveButton { model.removeCard(card.id) }
          .padding(compact ? M.compactRemoveInsets : M.removeInsets)
          .dropZoneLayout(.remove, card: card.id)
      }
    }
    .overlay(alignment: .topTrailing) {
      if model.reviewBatch.contains(card.id) {
        settingsButton
          .padding(.top, compact ? M.settingsCompactInset : M.settingsButtonInset)
          .padding(.trailing, compact ? M.settingsCompactInset : M.settingsButtonInset)
      }
    }
    .onHover { inside in
      hovered = inside
      if compact { state.hover.cardHover(inside, cardID: card.id, image: card.thumbnail) }
    }
    .onDisappear { state.hover.forget(card.id) }
    .contextMenu {
      DropZoneCardContextMenu(
        card: card, model: model, actions: actions, retry: retryAction,
        canMove: model.canChangeProject(card))
    }
    .accessibilityAction(named: DropZoneRemoveButton.help) {
      if canRemove { model.removeCard(card.id) }
    }
    .dropZoneLayout(.card, card: card.id)
  }

  private var settingsButton: some View {
    DropZoneSettingsButton(
      isOpen: state.reviewSettings.target == .card(card.id),
      disabledReason: DropZoneSettingsButton.disabledReason(card),
      isEnabled: DropZoneModel.canAdjust(card), label: DropZoneSettingsButton.help
    ) { [state, id = card.id] in state.reviewSettings.toggle(.card(id)) }
  }

  private var listRow: some View {
    // The thumbnail centred on the card's height.
    HStack(alignment: .center, spacing: M.cardGap) {
      StatusThumbnail(
        card: card, width: M.thumbnail, height: M.thumbnail, radius: M.thumbnailRadius,
        knob: M.knobList, reducesMotion: state.reducesMotion, retry: retryAction
      )
      .onHover { inside in
        state.hover.cardHover(inside, cardID: card.id, image: card.thumbnail)
      }
      .opacity(asideOpacity)
      .dropZoneLayout(.thumbnail, card: card.id)
      VStack(alignment: .leading, spacing: M.cardRowGap) {
        VStack(alignment: .leading, spacing: M.cardLineSpacing) {
          Text(card.filename)
            .fontWeight(.semibold)
            .pinaxBody()
            .lineLimit(1)
            .truncationMode(.middle)
            .help(card.fileURL.path)
            // Room for the × at all times, so nothing moves when it shows;
            // in review, for the settings button.
            .padding(
              .trailing,
              model.reviewBatch.contains(card.id) ? M.settingsButton : M.removeButtonSize)
            .dropZoneLayout(.filename, card: card.id)
          Group {
            statusLine
              .dropZoneLayout(.statusText, card: card.id)
            metaRow
          }
          .animation(
            DropZonePanelMotion.status(reducesMotion: state.reducesMotion), value: status.kind)
        }
        .opacity(asideOpacity)
        actionRow
          .padding(.leading, -M.actionRowLead)
          .environment(\.dropZoneCardHovered, hovered)
          .dropZoneLayout(.buttons, card: card.id)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .dropZoneLayout(.text, card: card.id)
    }
    .padding(M.cardPadding)
  }

  /// A Compact row: the ring before the status while it is under way,
  /// the pixel size at the line's end, and the icons with the project
  /// token on one line.
  private var compactRow: some View {
    DropZoneCompactCard(name: card.filename, nameHelp: card.fileURL.path, detail: compactDetail) {
      HStack(spacing: M.compactStatusGap) {
        if card.phase.isPending {
          DropZoneProgressRing(
            waiting: card.phase == .waiting || card.phase == .receiving,
            tint: palette.upload.zone, reducesMotion: state.reducesMotion)
        }
        statusLine
          .dropZoneLayout(.statusText, card: card.id)
      }
      .animation(DropZonePanelMotion.status(reducesMotion: state.reducesMotion), value: status.kind)
    } row: {
      HStack(spacing: M.cardButtonGap) {
        actionControls
          .onHover { state.hover.controlHover($0, cardID: card.id) }
        Spacer(minLength: M.iconButtonGap)
        projectToken
          .onHover { state.hover.controlHover($0, cardID: card.id) }
      }
      .environment(\.dropZoneCardHovered, hovered)
      .dropZoneLayout(.buttons, card: card.id)
    }
    .contentShape(Rectangle())
  }

  /// What a Compact row shows at its status line's end: the pixel size
  /// once it is known.
  private var compactDetail: String {
    switch card.phase {
    case .done(let outcome):
      return PinaxFormat.dimensions(width: outcome.width, height: outcome.height) ?? ""
    case .review:
      guard let prepared = card.prepared, let width = prepared.sourceWidth,
        let height = prepared.sourceHeight
      else { return "" }
      return PinaxFormat.dimensions(width: width, height: height) ?? ""
    default:
      return ""
    }
  }

  /// Dimmed beside a review it is not part of; its own actions still work.
  private var asideOpacity: Double {
    model.isAsideFromReview(card.id) ? M.reviewAsideOpacity : 1
  }

  /// Uploaded or failed, and not in a review: the × shows under the pointer.
  private var canRemove: Bool {
    DropZoneModel.canRemove(card) && !model.reviewBatch.contains(card.id)
  }

  private var status: DropZoneCardStatus {
    DropZoneCardStatus(card: card, linkHealth: model.linkHealth)
  }

  /// The phase in words; a refused move says why instead. "Just now"
  /// becomes a relative time after the first minute.
  @ViewBuilder
  private var statusLine: some View {
    if let moveError = card.moveError {
      Text(moveError)
        .foregroundStyle(palette.failed)
        .pinaxSecondary()
        .lineLimit(1)
        .help(moveError)
        .dropZoneLayout(.moveError, card: card.id)
    } else if card.isNotReceived {
      Text(status.listText)
        .foregroundStyle(palette.failed)
        .pinaxSecondary()
        .lineLimit(1)
    } else if case .failed = card.phase {
      HStack(spacing: 0) {
        Text("\(status.listText) · ")
          .foregroundStyle(palette.failed)
          .pinaxSecondary()
        Button(action: retryAction.perform) {
          Text("Retry").underline()
            .foregroundStyle(palette.failed)
            .pinaxSecondary()
        }
        .buttonStyle(.plain)
        .help(retryAction.help)
      }
      .lineLimit(1)
    } else if status.kind == .review {
      // One line always: where it does not fit, the pill shortens to
      // `→ JPEG`, then the size the copy came from goes.
      let choice = card.prepared.flatMap(DropZoneConvertChoice.init(prepared:))
      let full = status.listWords(
        saving: palette.done, unsent: palette.tertiary, format: choice == nil)
      let short = status.reviewShortWords(saving: palette.done, unsent: palette.tertiary) ?? full
      ViewThatFits(in: .horizontal) {
        reviewLine(full, choice: choice, shortPill: false)
        reviewLine(full, choice: choice, shortPill: true)
        reviewLine(short, choice: choice, shortPill: true)
      }
    } else if status.kind == .uploaded {
      if let warning = status.linkWarning {
        HStack(spacing: 0) {
          DropZoneLinkWarningButton(
            title: "Public link down",
            iconSize: 12,
            fontSize: 12,
            tooltip: warning.tooltip
          ) {
            model.onOpenBackendSettings?(warning.backendSlug)
          }
          if let savings = status.savings, let percent = savings.percent {
            Text(" · ")
              .foregroundStyle(palette.secondary)
              .pinaxSecondary()
            (savings.isSaving
              ? Text(percent).foregroundStyle(palette.done).fontWeight(.semibold)
              : Text(percent).foregroundStyle(palette.secondary))
              .pinaxSecondary()
          }
        }
        .lineLimit(1)
        .help(warning.tooltip)
      } else {
        DropZoneStatusTimeline(isPaused: state.isPanelHidden) { now in
          DropZoneCardStatus(card: card, now: now, linkHealth: model.linkHealth)
            .listWords(saving: palette.done)
            .foregroundStyle(palette.secondary)
            .pinaxSecondary()
            .lineLimit(1)
            .help(status.help ?? "")
        }
      }
    } else {
      Text(status.listText)
        .foregroundStyle(palette.secondary)
        .pinaxSecondary()
        .lineLimit(1)
        .help(status.help ?? "")
    }
  }

  private func reviewLine(_ words: Text, choice: DropZoneConvertChoice?, shortPill: Bool)
    -> some View
  {
    HStack(spacing: 0) {
      (choice == nil ? words : Text("\(words) · "))
        .foregroundStyle(palette.secondary)
        .pinaxSecondary()
        .monospacedDigit()
        .lineLimit(1)
        .help(status.listText)
      if let choice {
        DropZoneConvertPill(card: card, choice: choice, model: model, short: shortPill)
      }
    }
  }

  /// Size · bytes, or before → after; a failure's message in place of the size (the error
  /// line), its full text in the tooltip.
  private var metaRow: some View {
    HStack(spacing: M.metaSpacing) {
      if case .failed(let message) = card.phase, !card.isNotReceived {
        Text(message)
          .foregroundStyle(palette.failed)
          .pinaxSecondary()
          .lineLimit(1)
          .truncationMode(.tail)
          .help(message)
          .dropZoneLayout(.error, card: card.id)
      } else {
        // With nothing to say yet the line is blank but keeps its height, so
        // every phase is one card height. Where the full line is too wide,
        // the bytes alone; the whole line is in the tooltip.
        ViewThatFits(in: .horizontal) {
          metaWords(metaText)
          metaWords(metaBytesText)
        }
        .help(metaHelp)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .dropZoneLayout(.meta, card: card.id)
  }

  private func metaWords(_ text: String) -> some View {
    Text(text.isEmpty ? " " : text)
      .foregroundStyle(palette.secondary)
      .pinaxSecondary()
      .monospacedDigit()
      .lineLimit(1)
      .fixedSize()
  }

  /// The compression settings, after the full line when the card shows
  /// only its bytes.
  private var metaHelp: String {
    [metaBytesText == metaText ? "" : metaText, card.compression?.settingsSummary ?? ""]
      .filter { !$0.isEmpty }.joined(separator: "\n")
  }

  /// The meta line without the pixel size: what a narrow card shows.
  var metaBytesText: String {
    guard case .done(let outcome) = card.phase else { return metaText }
    return card.compression?.sizeChange ?? PinaxFormat.fileSize(outcome.byteSize)
  }

  /// Pixel size · bytes once the upload has landed, the bytes as before →
  /// after for a recompressed copy; while that copy uploads, before → after
  /// alone; otherwise nothing.
  var metaText: String {
    if card.isRecompressing {
      return PinaxFormat.dimensions(
        width: card.prepared?.sourceWidth, height: card.prepared?.sourceHeight) ?? ""
    }
    if card.phase.isReview { return status.review?.meta ?? "" }
    if card.phase == .uploading { return card.compression?.sizeChange ?? "" }
    guard case .done(let outcome) = card.phase else { return "" }
    var parts: [String] = []
    if let dimensions = PinaxFormat.dimensions(width: outcome.width, height: outcome.height) {
      parts.append(dimensions)
    }
    parts.append(card.compression?.sizeChange ?? PinaxFormat.fileSize(outcome.byteSize))
    return parts.joined(separator: " · ")
  }

  /// The meta line in words, project included (the project shows as the
  /// token on screen).
  var metaLine: String {
    ([metaText].filter { !$0.isEmpty } + [dropZoneProjectName(card.projectSlug, in: model.projects)])
      .joined(separator: " · ")
  }

  var isDone: Bool {
    if case .done = card.phase { return true }
    return false
  }

  /// The icon buttons, Copy URL (the primary one) first.
  var actions: [Action] { Self.actions(card.id, model) }

  static func actions(_ id: UUID, _ model: DropZoneModel) -> [Action] {
    [
      Action(
        id: "copyURL", symbol: DropZoneCardActionStyle.linkSymbol,
        help: DropZoneCardActionStyle.linkHelp
      ) { [model] in model.copyURL(id) },
      Action(
        id: "copyMarkdown", symbol: DropZoneCardActionStyle.markdownSymbol,
        help: DropZoneCardActionStyle.markdownHelp
      ) { [model] in model.copyMarkdown(id) },
      Action(
        id: "quickLook", symbol: DropZoneCardActionStyle.quickLookSymbol,
        help: DropZoneCardActionStyle.quickLookHelp
      ) { [model] in model.quickLook(id) },
    ]
  }

  /// The failed card's retry (the knob, the status line's Retry and the
  /// context menu's), as one testable action.
  var retryAction: Action { Self.retryAction(card.id, model) }

  static func retryAction(_ id: UUID, _ model: DropZoneModel) -> Action {
    Action(id: "retry", symbol: "arrow.clockwise", help: "Retry") { [model] in model.retry(id) }
  }

  /// The icon row: the actions, enabled once the upload has landed (present
  /// in every phase, so the row never appears or disappears under the
  /// pointer), and the project token at its end — the one move control on
  /// the card besides the context menu.
  /// In review the switch takes the buttons' place: there is no link yet.
  /// Where the card is too narrow for both, the token goes on a line of its
  /// own below, so the card never grows past the panel.
  private var actionRow: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: M.cardButtonGap) {
        actionControls
        Spacer(minLength: M.iconButtonGap)
        projectToken
      }
      VStack(alignment: .leading, spacing: M.cardLineSpacing) {
        HStack(spacing: M.cardButtonGap) { actionControls }
        projectToken
          .padding(.leading, M.actionRowLead)
      }
    }
  }

  @ViewBuilder
  private var actionControls: some View {
    if model.reviewBatch.contains(card.id) {
      DropZoneReviewSwitch(card: card, model: model)
        .padding(.leading, M.actionRowLead)
        .frame(height: M.cardGlyphHeight)
    } else {
      let actions = self.actions
      HStack(spacing: M.cardButtonGap) {
        ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
          actionButton(
            action, alignment: DropZoneHelp.alignment(index: index, count: actions.count))
            .disabled(!isDone)
            .dropZoneLayout(.action(action.id), card: card.id)
        }
      }
      .modifier(DropZoneActionCapsule(shown: hovered, isActive: isDone))
    }
  }

  private var projectToken: some View {
    DropZoneProjectToken(card: card, model: model, canMove: model.canChangeProject(card))
      .dropZoneLayout(.projectToken, card: card.id)
  }

  func actionButton(_ action: Action, alignment: HorizontalAlignment = .center) -> some View {
    Button(action: action.perform) {
      Image(systemName: action.symbol)
    }
    .buttonStyle(DropZoneGlyphButtonStyle(symbol: action.symbol))
    .dropZoneHelp(action.help, alignment: alignment)
    .accessibilityLabel(action.help)
    .fixedSize()
  }
}

/// A finished card's ×, shown under the pointer at its top-right corner
/// (on the Shelf, the thumbnail's): the header close button's glyph, help
/// "Remove from Zone". It takes the card out of the zone only.
struct DropZoneRemoveButton: View {
  /// On a Shelf thumbnail: on the picture's glass, as its other pills.
  var onImage = false
  let action: () -> Void
  @Environment(\.colorScheme) private var colorScheme

  static let help = "Remove from Zone"
  private typealias M = DesignMetrics.dropZone

  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark.circle.fill")
        .font(.system(size: M.removeGlyphSize))
    }
    .buttonStyle(
      DropZoneIconButtonStyle(
        width: M.removeButtonSize, height: M.removeButtonSize,
        radius: onImage ? M.removeButtonSize / 2 : M.iconButtonRadius, onImage: onImage)
    )
    .modifier(OnImageGlass(onImage: onImage))
    .environment(\.colorScheme, onImage ? .dark : colorScheme)
    .dropZoneHelp(Self.help, alignment: .trailing)
    .accessibilityLabel(Self.help)
    .transition(.opacity)
  }
}

private struct OnImageGlass: ViewModifier {
  let onImage: Bool

  func body(content: Content) -> some View {
    if onImage { content.dropZoneImageGlass(Circle()) } else { content }
  }
}

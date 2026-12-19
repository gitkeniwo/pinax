import AppKit
import CatalogCore
import SwiftUI

/// What a compress card says, from its phase: the second line (sizes and
/// the saving, or a status), the third (pixel size and where the copy
/// went, or the reason), and the Shelf's one line. Pure, so the words are
/// tested without a view.
struct CompressCardStatus: Equatable {
  enum Kind: Equatable {
    case waiting, compressing, compressed, skipped, failed, restored, notRestored, expired, trashed
  }

  enum Tone: Equatable {
    case secondary, failed
  }

  let kind: Kind
  /// `1,4 MB → 250 kB`, for a compressed card.
  var sizes: String?
  /// `−82%`; nil when the change rounds to nothing.
  var percent: String?
  var isSaving = false
  /// A skipped card whose file Pinax made before.
  var isAlreadyCompressed = false
  /// A photo whose temporary file is gone: only Photos has it.
  var hasNoFile = false
  /// The second line when it is not sizes: `Compressing…`, `Not smaller · left as it is`.
  var line: String?
  var lineTone: Tone = .secondary
  var meta: String = ""
  var metaTone: Tone = .secondary
  /// The Shelf's line under the name: `250 kB · −82%`, or the reason.
  var shelf: String = ""
  /// The original's size, and its pixel size once known.
  var originalSize: String = ""
  var pixels: String?

  static let waiting = "Waiting"
  static let compressing = "Compressing…"
  static let couldNotCompress = "Couldn’t compress"
  static let notRestored = "Not restored"
  static let originalGone = "Original no longer kept"
  static let movedToTrash = "Moved to Trash"
  static let addedToPhotos = "Added to Photos"

  init(
    _ card: CompressZoneModel.Card, retentionDays: Int,
    convertTo: LocalCompressConvertTo = .keepFormat, convertsToJPEG: Set<ConvertibleFormat>
  ) {
    let originalSize = PinaxFormat.fileSize(Int64(card.originalBytes))
    self.originalSize = originalSize
    hasNoFile = card.hasNoFile
    switch card.phase {
    case .receiving:
      kind = .waiting
      line = DropZoneCardStatus.gettingImage
      shelf = DropZoneCardStatus.gettingImage
    case .notReceived:
      kind = .failed
      line = DropZoneCardStatus.notReceived
      lineTone = .failed
      shelf = DropZoneCardStatus.notReceived
    case .waiting, .compressing:
      kind = card.phase == .waiting ? .waiting : .compressing
      line = card.phase == .waiting ? Self.waiting : Self.compressing
      meta = "\(originalSize) · \(Self.expectedFormat(of: card.original, sourceMime: card.sourceMime, convertTo: convertTo, convertsToJPEG: convertsToJPEG))"
      shelf = line ?? ""
    case .done(let result):
      switch result.outcome {
      case .compressed:
        kind = .compressed
        let after = PinaxFormat.fileSize(Int64(result.outputBytes ?? result.sourceBytes))
        sizes = "\(PinaxFormat.fileSize(Int64(result.sourceBytes))) → \(after)"
        percent = Self.percent(before: result.sourceBytes, after: result.outputBytes)
        isSaving = (result.outputBytes ?? result.sourceBytes) < result.sourceBytes
        pixels = Self.dimensions(result)
        meta =
          Self.savedInstead(result)
          ?? [Self.dimensions(result), Self.destination(result, origin: card.origin)]
          .compactMap { $0 }.joined(separator: " · ")
        shelf = [after, percent].compactMap { $0 }.joined(separator: " · ")
      case .skipped(let skip):
        kind = .skipped
        isAlreadyCompressed = skip == .alreadyCompressed
        line = Self.reason(skip)
        pixels = result.sourceSize.flatMap { PinaxFormat.dimensions(width: $0.width, height: $0.height) }
        meta = Self.savedInstead(result) ?? [
          result.sourceSize.flatMap { PinaxFormat.dimensions(width: $0.width, height: $0.height) },
          PinaxFormat.fileSize(Int64(result.sourceBytes)),
        ].compactMap { $0 }.joined(separator: " · ")
        shelf = skip.title
      case .failed(let message):
        kind = .failed
        line = Self.couldNotCompress
        lineTone = .failed
        meta = Self.failure(message)
        metaTone = .failed
        shelf = Self.couldNotCompress
      }
    case .restored:
      kind = .restored
      line = "Original restored · \(originalSize)"
      meta =
        card.result?.sourceSize.flatMap { PinaxFormat.dimensions(width: $0.width, height: $0.height) }
        ?? ""
      shelf = "Original restored"
    case .notRestored(let outcome):
      kind = .notRestored
      line = Self.notRestored
      lineTone = .failed
      meta = outcome == .outputChanged ? "The file changed after compressing." : outcome.message
      metaTone = .failed
      shelf = Self.notRestored
    case .backupExpired:
      kind = .expired
      line = Self.originalGone
      meta = "Backups are kept for \(LocalCompressPreferences.retentionLabel(retentionDays))."
      shelf = Self.originalGone
    case .movedToTrash:
      kind = .trashed
      line = Self.movedToTrash
      meta = ""
      shelf = Self.movedToTrash
    }
  }

  var isPending: Bool { kind == .waiting || kind == .compressing }

  /// A Compact row's status when it is not sizes: a failure is one red
  /// line saying what went wrong; a skipped image adds its size.
  var compactLine: String {
    switch kind {
    case .failed, .notRestored: return meta.isEmpty ? line ?? "" : meta
    case .skipped: return [line, originalSize].compactMap { $0 }.joined(separator: " · ")
    default: return line ?? ""
    }
  }

  /// What a Compact row shows at the status line's end: the pixel size,
  /// or the size while the image waits its turn.
  var compactDetail: String {
    switch kind {
    case .compressed, .skipped: return pixels ?? ""
    case .restored: return meta
    case .waiting, .compressing: return originalSize
    default: return ""
    }
  }

  /// The second line as one string, for help and accessibility.
  var lineText: String {
    if let sizes { return [sizes, percent].compactMap { $0 }.joined(separator: " · ") }
    return line ?? ""
  }

  /// `−82%` / `+4%`, whole percent, a saving at most 99; nil under 1%.
  static func percent(before: Int, after: Int?) -> String? {
    guard let after, before > 0 else { return nil }
    let change = Double(after - before) / Double(before) * 100
    let value = Int(abs(change).rounded())
    guard value > 0 else { return nil }
    return change < 0 ? "−\(min(value, 99))%" : "+\(value)%"
  }

  /// `1920 × 960`, or `6000 × 4000 → 2048 × 1365` when it was resized.
  static func dimensions(_ result: LocalCompressResult) -> String? {
    let before = result.sourceSize.flatMap { PinaxFormat.dimensions(width: $0.width, height: $0.height) }
    let after = result.outputSize.flatMap { PinaxFormat.dimensions(width: $0.width, height: $0.height) }
    guard let after else { return before }
    guard let before, before != after else { return after }
    return "\(before) → \(after)"
  }

  /// Where the copy went. An image from another app was not there before,
  /// so nothing the person had was replaced.
  static func destination(_ result: LocalCompressResult, origin: ImageOrigin = .file) -> String? {
    if result.photos == .added { return addedToPhotos }
    guard let output = result.output else { return nil }
    if origin.isReceived { return "Saved to \(output.deletingLastPathComponent().lastPathComponent)" }
    if output.standardizedFileURL.path == result.source.standardizedFileURL.path {
      return "Replaced in place"
    }
    if result.replacedOriginal { return "Replaced original" }
    let folder = output.deletingLastPathComponent().standardizedFileURL
    if folder.path == result.source.deletingLastPathComponent().standardizedFileURL.path {
      return "Saved next to original"
    }
    return "Saved to \(folder.lastPathComponent)"
  }

  /// `Not added to Photos · saved to Downloads`.
  static func savedInstead(_ result: LocalCompressResult) -> String? {
    guard result.photos == .savedToFolder else { return nil }
    let file = result.output ?? result.source
    return "Not added to Photos · saved to \(file.deletingLastPathComponent().lastPathComponent)"
  }

  /// A reason a file was left alone; the compressor's own words, with
  /// "left as it is" where the file was looked at and kept.
  static func reason(_ skip: LocalCompressSkip) -> String {
    switch skip {
    case .compressor(.notSmaller), .compressor(.tooManyColors):
      "\(skip.title) · left as it is"
    default:
      skip.title
    }
  }

  /// One short sentence per kind of failure; anything else as it came.
  static func failure(_ message: String) -> String {
    let lowered = message.lowercased()
    if lowered.contains("permission") || lowered.contains("read-only")
      || lowered.contains("not permitted")
    {
      return "Can’t write to this folder."
    }
    if lowered.contains("space") && lowered.contains("disk") { return "Not enough disk space." }
    if lowered.contains("no such file") || lowered.contains("doesn’t exist")
      || lowered.contains("couldn’t be opened because there is no such file")
    {
      return "The file is gone."
    }
    return message
  }

  /// `PNG → JPEG` or `PNG → WEBP` when the zone's settings convert the format, else `JPEG`.
  static func expectedFormat(
    of url: URL, sourceMime: String? = nil,
    convertTo: LocalCompressConvertTo = .keepFormat,
    convertsToJPEG: Set<ConvertibleFormat>
  ) -> String {
    // Use pre-detected MIME from background work when available; never read disk in View.body.
    let mime = sourceMime ?? MimeDetector.mimeType(forExtension: url.pathExtension) ?? ""
    let kind = PinaxFormat.shortKind(mime: mime)
    switch convertTo {
    case .keepFormat:
      guard let format = ConvertibleFormat(mime: mime), convertsToJPEG.contains(format) else {
        return kind
      }
      return "\(kind) → JPEG"
    case .jpeg:
      return kind == "JPEG" ? kind : "\(kind) → JPEG"
    case .png:
      return kind == "PNG" ? kind : "\(kind) → PNG"
    case .webp:
      return kind == "WEBP" ? kind : "\(kind) → WEBP"
    }
  }
}

/// The format pill's two choices for a compressed card, each with a line on
/// where the copy goes.
struct CompressFormatChoice: Equatable {
  struct Item: Equatable, Identifiable {
    let output: LocalOutputFormat
    let title: String
    let note: String
    let isChecked: Bool
    var id: String { output.rawValue }
  }

  /// `PNG`, `JPEG`, `HEIC`.
  let sourceKind: String
  let current: LocalOutputFormat
  /// `PNG → JPEG`, or `JPEG` when the format stayed.
  let label: String

  /// A card whose copy can be made again: compressed, or skipped after a
  /// change of format on this pill.
  init?(_ card: CompressZoneModel.Card) {
    guard case .done(let shown) = card.phase, let base = card.result, base.backup != nil,
      shown.isCompressed || card.requestedOutput != nil, let sourceMime = base.sourceFormat
    else { return nil }
    sourceKind = PinaxFormat.shortKind(mime: sourceMime)
    current = CompressZoneModel.output(of: card) ?? card.requestedOutput ?? .keepFormat
    if shown.isCompressed, shown.changedFormat, let outputMime = shown.outputFormat {
      label = "\(sourceKind) → \(PinaxFormat.shortKind(mime: outputMime))"
    } else {
      label = sourceKind
    }
  }

  /// The List's pill where the full label does not fit: `→ JPEG`, or the
  /// label itself when the format stayed.
  var shortLabel: String {
    guard let arrow = label.range(of: "→") else { return label }
    return String(label[arrow.lowerBound...])
  }

  /// The shortened pill's help: the full label, then what it does.
  static let changeFormat = "Change Format"
  var shortHelp: String { "\(label) · \(Self.changeFormat)" }

  /// A PNG: Convert to JPEG, Keep PNG, Convert to WebP.
  /// A JPEG: Keep JPEG, Convert to PNG, Convert to WebP.
  /// A WebP: Keep WebP, Convert to JPEG, Convert to PNG.
  /// Another format cannot be kept: Convert to JPEG, Convert to PNG, Convert to WebP.
  func items(placement: LocalPlacement) -> [Item] {
    let same = Self.note(placement.sameFormat)
    let changed = Self.note(placement.changedFormat, sourceKind: sourceKind)
    func item(_ output: LocalOutputFormat, _ title: String, _ note: String) -> Item {
      Item(output: output, title: title, note: note, isChecked: current == output)
    }
    switch sourceKind {
    case "PNG":
      return [
        item(.jpeg, "Convert to JPEG", changed),
        item(.keepFormat, "Keep PNG", same),
        item(.webp, "Convert to WebP", changed),
      ]
    case "JPEG":
      return [
        item(.keepFormat, "Keep JPEG", same),
        item(.png, "Convert to PNG", changed),
        item(.webp, "Convert to WebP", changed),
      ]
    case "WEBP":
      return [
        item(.keepFormat, "Keep WebP", same),
        item(.jpeg, "Convert to JPEG", changed),
        item(.png, "Convert to PNG", changed),
      ]
    default:
      return [
        item(.jpeg, "Convert to JPEG", changed),
        item(.png, "Convert to PNG", changed),
        item(.webp, "Convert to WebP", changed),
      ]
    }
  }

  static func note(_ placement: SameFormatPlacement) -> String {
    switch placement {
    case .replace: "Replaces the original"
    case .suffix: "Saved next to the original"
    case .folder(let url): "Saved to \(url.lastPathComponent)"
    }
  }

  static func note(_ placement: ChangedFormatPlacement, sourceKind: String) -> String {
    switch placement {
    case .nextTo: "Saved next to the \(sourceKind)"
    case .replace: "Replaces the original"
    case .folder(let url): "Saved to \(url.lastPathComponent)"
    }
  }
}

/// A card's four icon buttons, in order.
enum CompressCardActions {
  static let restore = DropZoneCardActionSpec(id: "restore", symbol: "arrow.uturn.backward", help: "Restore Original")
  static let reveal = DropZoneCardActionSpec(id: "reveal", symbol: "folder", help: "Show in Finder")
  static let copy = DropZoneCardActionSpec(id: "copy", symbol: "doc.on.doc", help: "Copy")
  static let open = DropZoneCardActionSpec(id: "open", symbol: "arrow.up.forward.square", help: "Open")
  /// After a restore, or on an Already compressed card, Restore's place:
  /// make the copy again, or (when the restore failed) show the original.
  static let compressAgain = DropZoneCardActionSpec(
    id: "compressAgain", symbol: "arrow.clockwise", help: "Compress Again")
  static let showOriginal = DropZoneCardActionSpec(
    id: "showOriginal", symbol: "doc.viewfinder", help: "Show Original")
  /// The finished card's ×: out of the zone only.
  static let remove = DropZoneCardActionSpec(
    id: "remove", symbol: "xmark.circle.fill", help: "Remove from Zone")

  /// The copy has no file of its own to show.
  static let openPhotos = DropZoneCardActionSpec(
    id: "openPhotos", symbol: "photo.on.rectangle", help: "Open Photos")

  /// A failed card keeps only Show in Finder. A restored card has Compress
  /// Again in Restore's place; one whose restore failed, Show Original.
  /// A photo added to Photos, or left there, has only Open Photos.
  static func specs(for status: CompressCardStatus) -> [DropZoneCardActionSpec] {
    if status.hasNoFile { return [openPhotos] }
    return switch status.kind {
    case .failed: [reveal]
    case .restored: [compressAgain, reveal, copy, open]
    case .notRestored: [showOriginal, reveal, copy, open]
    case .skipped where status.isAlreadyCompressed: [compressAgain, reveal, copy, open]
    default: [restore, reveal, copy, open]
    }
  }

  static func isEnabled(
    _ spec: DropZoneCardActionSpec, card: CompressZoneModel.Card, status: CompressCardStatus
  ) -> Bool {
    if status.isPending || status.kind == .trashed || card.phase == .notReceived { return false }
    if spec.id == restore.id { return card.backup != nil }
    return true
  }

  /// Finished cards (compressed, skipped, failed, restored or not) can
  /// leave the zone; one still waiting or compressing cannot.
  static func canRemove(_ status: CompressCardStatus) -> Bool { !status.isPending }

  @MainActor
  static func perform(_ spec: DropZoneCardActionSpec, card: UUID, model: CompressZoneModel) {
    switch spec.id {
    case restore.id: model.restore(card)
    case compressAgain.id: model.compressAgain(card)
    case showOriginal.id: model.revealOriginal(card)
    case reveal.id: model.reveal(card)
    case copy.id: model.copy(card)
    case openPhotos.id: model.openPhotos()
    case remove.id: model.remove(card)
    default: model.open(card)
    }
  }
}

/// An icon button's look and words, without its action.
struct DropZoneCardActionSpec: Equatable, Identifiable {
  let id: String
  let symbol: String
  let help: String
}

// MARK: - Thumbnail

/// The thumbnail with its status on it, drawn as the upload zone draws
/// it: dimmed in a faint ring while waiting, travelling dots round a glass
/// knob while compressing, grey when it failed.
struct CompressStatusThumbnail: View {
  let card: CompressZoneModel.Card
  let kind: CompressCardStatus.Kind
  /// nil = as wide as offered (Shelf).
  let width: CGFloat?
  let height: CGFloat
  let radius: CGFloat
  let knob: CGFloat
  let reducesMotion: Bool
  @Environment(\.colorScheme) private var colorScheme

  private var palette: DropZonePalette { .of(colorScheme) }
  private typealias M = DesignMetrics.dropZone

  private var isPending: Bool { kind == .waiting || kind == .compressing }
  private var isGrey: Bool { kind == .failed || kind == .trashed }

  var body: some View {
    image
      .frame(width: width, height: height)
      .frame(maxWidth: width == nil ? .infinity : nil)
      .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
      .opacity(isPending ? M.pendingImageOpacity : 1)
      .saturation(isGrey ? 0 : 1)
      .brightness(isGrey ? M.failedImageBrightness : 0)
      .overlay { waitingRing }
      .dropZoneStatusRing(compressingRing, id: card.id)
      .overlay {
        if kind == .compressing {
          Image(systemName: CompressingRing.symbol)
            .fontWeight(.semibold)
            .imageScale(knob > M.knobList ? .large : .small)
            .foregroundStyle(.white)
            .frame(width: knob, height: knob)
            .background(.ultraThinMaterial, in: Circle())
            .background(Color.black.opacity(M.knobScrim), in: Circle())
            .environment(\.colorScheme, .dark)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .animation(DropZonePanelMotion.status(reducesMotion: reducesMotion), value: kind)
  }

  /// The original's thumbnail until the copy exists, then the copy's.
  private var image: some View {
    DropZoneThumbnailImage(thumbnail: card.thumbnail)
  }

  @ViewBuilder
  private var waitingRing: some View {
    if kind == .waiting {
      UploadRingShape(radius: radius + M.ringOutset)
        .stroke(palette.track, lineWidth: M.ringWidth)
        .padding(-M.ringOutset)
        .allowsHitTesting(false)
    }
  }

  private var compressingRing: DropZoneStatusRing? {
    guard kind == .compressing else { return nil }
    return DropZoneStatusRing(
      radius: radius + M.ringOutset,
      mode: .compressing(dotPitch: knob > M.knobList ? M.ringDotPitchLarge : M.ringDotPitch),
      reducesMotion: reducesMotion, trackColor: palette.track, activeColor: palette.uploading)
  }
}

// MARK: - List card

/// One image as a List row, laid out as the upload zone's card: the
/// thumbnail; the name; sizes and saving (or the status); pixel size and
/// where the copy went (or why not); the icon buttons and, at the end, the
/// format pill, or Compress Again / Show Original after a restore. As a
/// Compact row: no thumbnail, the pixel size at the status line's end, a
/// ring before the status while work is under way.
struct CompressCardView: View {
  let card: CompressZoneModel.Card
  @ObservedObject var model: CompressZoneModel
  @ObservedObject var state: DropZoneViewState
  var compact = false
  @Environment(\.colorScheme) private var colorScheme
  @State private var hovered = false
  /// The format pill's choices are out.
  @State private var formatOpen = false

  private var palette: DropZonePalette { .of(colorScheme) }
  private typealias M = DesignMetrics.dropZone

  private var status: CompressCardStatus {
    CompressCardStatus(
      card, retentionDays: model.preferences.retentionDays,
      convertTo: model.preferences.convertTo,
      convertsToJPEG: model.preferences.convertsToJPEG)
  }

  var body: some View {
    let status = self.status
    Group {
      if compact { compactRow(status) } else { listRow(status) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .dropZoneLayout(.card, card: card.id)
    .modifier(DropZoneCardGround(hovered: hovered, compact: compact))
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DropZoneView.space)) } action: {
      state.hover.cardFrames[card.id] = $0
    }
    .overlay(alignment: .topTrailing) {
      if hovered && CompressCardActions.canRemove(status) {
        DropZoneRemoveButton { model.remove(card.id) }
          .padding(compact ? M.compactRemoveInsets : M.removeInsets)
          .dropZoneLayout(.remove, card: card.id)
      }
    }
    .opacity(status.kind == .trashed ? M.reviewDimmedOpacity : 1)
    .onHover { inside in
      hovered = inside
      if compact { state.hover.cardHover(inside, cardID: card.id, image: card.thumbnail) }
    }
    .onDisappear { state.hover.forget(card.id) }
    .contextMenu { CompressCardContextMenu(card: card, status: status, model: model) }
    .accessibilityElement(children: .contain)
    .accessibilityAction(named: CompressCardActions.remove.help) {
      if CompressCardActions.canRemove(status) { model.remove(card.id) }
    }
  }

  private func listRow(_ status: CompressCardStatus) -> some View {
    // The thumbnail centred on the card's height.
    HStack(alignment: .center, spacing: M.cardGap) {
      CompressStatusThumbnail(
        card: card, kind: status.kind, width: M.thumbnail, height: M.thumbnail,
        radius: M.thumbnailRadius, knob: M.knobList, reducesMotion: state.reducesMotion
      )
      .onHover { inside in
        state.hover.cardHover(inside, cardID: card.id, image: card.thumbnail)
      }
      .dropZoneLayout(.thumbnail, card: card.id)
      VStack(alignment: .leading, spacing: M.cardRowGap) {
        VStack(alignment: .leading, spacing: M.cardLineSpacing) {
          Text(card.filename)
            .fontWeight(.semibold)
            .pinaxBody()
            .lineLimit(1)
            .truncationMode(.middle)
            .help(card.fileHelp)
            // Room for the × at all times, so nothing moves when it shows.
            .padding(.trailing, M.removeButtonSize)
          CompressStatusLine(status: status)
          Text(status.meta.isEmpty ? " " : status.meta)
            .foregroundStyle(status.metaTone == .failed ? palette.failed : palette.secondary)
            .pinaxSecondary()
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.tail)
            .dropZoneFullText(status.meta)
        }
        actionRow(status)
          .padding(.leading, -M.actionRowLead)
          .environment(\.dropZoneCardHovered, hovered)
          .dropZoneLayout(.buttons, card: card.id)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .dropZoneLayout(.text, card: card.id)
    }
    .padding(M.cardPadding)
  }

  private func compactRow(_ status: CompressCardStatus) -> some View {
    DropZoneCompactCard(name: card.filename, nameHelp: card.fileHelp, detail: status.compactDetail) {
      HStack(spacing: M.compactStatusGap) {
        if status.isPending {
          DropZoneProgressRing(
            waiting: status.kind == .waiting, tint: palette.compress.zone,
            reducesMotion: state.reducesMotion)
        }
        if status.sizes != nil {
          CompressStatusLine(status: status)
        } else {
          let failed = status.kind == .failed || status.kind == .notRestored
          Text(status.compactLine)
            .foregroundStyle(failed ? palette.failed : palette.secondary)
            .pinaxSecondary()
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.tail)
            .help(status.compactLine)
        }
      }
    } row: {
      actionRow(status)
        .environment(\.dropZoneCardHovered, hovered)
        .dropZoneLayout(.buttons, card: card.id)
    }
    .contentShape(Rectangle())
  }

  /// The icons with the format pill at the card's bottom right, on one
  /// line: where the pill does not fit it shortens to `→ JPEG`, and the
  /// card never grows past the panel. While the pill's choices are out
  /// the icons step back to 25 %.
  private func actionRow(_ status: CompressCardStatus) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: M.cardButtonGap) {
        actionButtons(status)
        Spacer(minLength: M.iconButtonGap)
        trailing(status, short: false)
      }
      HStack(spacing: M.cardButtonGap) {
        actionButtons(status)
        Spacer(minLength: M.iconButtonGap)
        trailing(status, short: true)
      }
    }
  }

  private func actionButtons(_ status: CompressCardStatus) -> some View {
    let specs = CompressCardActions.specs(for: status)
    let enabled = specs.contains { CompressCardActions.isEnabled($0, card: card, status: status) }
    return HStack(spacing: M.cardButtonGap) {
      ForEach(Array(specs.enumerated()), id: \.element.id) { index, spec in
        Button {
          CompressCardActions.perform(spec, card: card.id, model: model)
        } label: {
          Image(systemName: spec.symbol)
        }
        .buttonStyle(DropZoneGlyphButtonStyle(symbol: spec.symbol))
        .dropZoneHelp(spec.help, alignment: DropZoneHelp.alignment(index: index, count: specs.count))
        .accessibilityLabel(spec.help)
        .fixedSize()
        .disabled(!CompressCardActions.isEnabled(spec, card: card, status: status))
      }
    }
    .modifier(DropZoneActionCapsule(shown: hovered, isActive: enabled))
    .animation(.easeOut(duration: DropZoneChromeMotion.stepBack)) {
      $0.opacity(formatOpen ? M.formatOpenIconOpacity : 1)
    }
    .onHover { state.hover.controlHover($0, cardID: card.id) }
  }

  @ViewBuilder
  private func trailing(_ status: CompressCardStatus, short: Bool) -> some View {
    switch status.kind {
    case .compressed, .skipped:
      if let choice = CompressFormatChoice(card) {
        CompressFormatChooser(
          card: card, choice: choice, model: model, short: short, isOpen: $formatOpen
        )
        .onHover { state.hover.controlHover($0, cardID: card.id) }
      }
    default:
      EmptyView()
    }
  }
}

/// The second line: the sizes, the new one in the primary ink, and the
/// saving on its pill; or the status.
struct CompressStatusLine: View {
  let status: CompressCardStatus
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    Group {
      if let sizes = status.sizes {
        HStack(spacing: M.savingGap) {
          Self.sizesText(sizes, palette: palette)
            .lineLimit(1)
            .layoutPriority(1)
          if let percent = status.percent {
            DropZoneSavingMark(percent: percent, isSaving: status.isSaving)
          }
        }
      } else {
        Text(status.line ?? " ")
          .foregroundStyle(status.lineTone == .failed ? palette.failed : palette.secondary)
          .lineLimit(1)
      }
    }
    .foregroundStyle(palette.secondary)
    .pinaxSecondary()
    .monospacedDigit()
    .accessibilityElement(children: .combine)
    .accessibilityLabel(status.lineText)
  }

  /// `1,4 MB → 250 kB`, the size after semibold in the primary ink.
  static func sizesText(_ sizes: String, palette: DropZonePalette) -> Text {
    guard let arrow = sizes.range(of: "→ ") else { return Text(sizes) }
    let after = Text(String(sizes[arrow.upperBound...]))
      .fontWeight(.semibold).foregroundStyle(palette.primary)
    return Text("\(String(sizes[..<arrow.upperBound]))\(after)")
  }
}

/// The format pill and its menu: two choices, each with a line on where
/// the copy goes. Choosing the other makes the copy again from the backup.
struct CompressFormatPill: View {
  let card: CompressZoneModel.Card
  let choice: CompressFormatChoice
  @ObservedObject var model: CompressZoneModel
  let shelf: Bool
  /// The List's pill where the full label does not fit: `→ JPEG`.
  var short = false
  /// The Shelf's words: the label, or the short one where it does not fit.
  var shelfWords: String?
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  private var shortens: Bool { short && choice.shortLabel != choice.label }

  var body: some View {
    Menu {
      ForEach(choice.items(placement: model.settings(for: card.origin).placement)) { item in
        Toggle(
          isOn: Binding(
            get: { item.isChecked },
            set: { _ in model.setOutput(card.id, item.output) })
        ) {
          Text(item.title)
          Text(item.note)
        }
      }
    } label: {
      if shelf {
        DropZoneImageFormatFace(text: shelfWords ?? choice.label)
      } else {
        HStack(spacing: M.tokenGap) {
          Text(shortens ? choice.shortLabel : choice.label).lineLimit(1)
          Image(systemName: "chevron.down").imageScale(.small)
        }
        .foregroundStyle(DropZonePalette.of(colorScheme).secondary)
        .pinaxSecondary()
        .fontWeight(.medium)
      }
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .modifier(PillStyle(shelf: shelf))
    .fixedSize()
    .help(shortens || (shelf && shelfWords != choice.label) ? choice.shortHelp : choice.label)
    .accessibilityLabel("\(choice.label) \(card.filename)")
  }

  private struct PillStyle: ViewModifier {
    let shelf: Bool
    func body(content: Content) -> some View {
      if shelf {
        content.buttonStyle(.plain)
      } else {
        content.buttonStyle(DropZoneTokenButtonStyle())
      }
    }
  }
}

/// The card's context menu: the same four actions as its buttons, then
/// Remove from Zone on a finished card.
struct CompressCardContextMenu: View {
  let card: CompressZoneModel.Card
  let status: CompressCardStatus
  @ObservedObject var model: CompressZoneModel

  var body: some View {
    ForEach(CompressCardActions.specs(for: status)) { spec in
      Button(spec.help) { CompressCardActions.perform(spec, card: card.id, model: model) }
        .disabled(!CompressCardActions.isEnabled(spec, card: card, status: status))
    }
    if CompressCardActions.canRemove(status) {
      Divider()
      Button(CompressCardActions.remove.help) { model.remove(card.id) }
    }
  }
}

// MARK: - Shelf

/// One image as a Shelf cell: the large thumbnail with the format pill at
/// its top left and, under the pointer, the four buttons at its bottom
/// right; the name; the size after and the saving, or the reason.
struct CompressShelfCell: View {
  let card: CompressZoneModel.Card
  @ObservedObject var model: CompressZoneModel
  @ObservedObject var state: DropZoneViewState
  @Environment(\.colorScheme) private var colorScheme
  @State private var hovered = false

  private var palette: DropZonePalette { .of(colorScheme) }
  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let status = CompressCardStatus(
      card, retentionDays: model.preferences.retentionDays,
      convertTo: model.preferences.convertTo,
      convertsToJPEG: model.preferences.convertsToJPEG)
    VStack(alignment: .leading, spacing: M.textSpacing) {
      CompressStatusThumbnail(
        card: card, kind: status.kind, width: nil, height: M.shelfThumbnail,
        radius: M.shelfThumbnailRadius, knob: M.knobShelf, reducesMotion: state.reducesMotion
      )
      .onContinuousHover(coordinateSpace: .named(DropZoneView.space)) { phase in
        state.hover.thumbnailHover(
          phase, cardID: card.id,
          imageSize: card.thumbnail.map { CGSize(width: $0.width, height: $0.height) })
      }
      .overlay(alignment: .topLeading) {
        if let choice = CompressFormatChoice(card) {
          DropZoneImageFormatFit(full: choice.label, short: choice.shortLabel) { words in
            CompressFormatPill(card: card, choice: choice, model: model, shelf: true, shelfWords: words)
          }
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if hovered && !status.isPending {
          actionBar(status).dropZoneLayout(.shelfBar, card: card.id)
        }
      }
      .overlay(alignment: .topTrailing) {
        if hovered && CompressCardActions.canRemove(status) {
          DropZoneRemoveButton(onImage: true) { model.remove(card.id) }
            .padding(M.imagePillInset)
            .dropZoneLayout(.remove, card: card.id)
        }
      }
      .dropZoneImageBackdrop(card.thumbnail)
      Text(card.filename)
        .fontWeight(.semibold)
        .foregroundStyle(palette.primary)
        .pinaxSecondary()
        .lineLimit(1)
        .truncationMode(.middle)
        .help(card.fileHelp)
      shelfLine(status)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .dropZoneLayout(.card, card: card.id)
    .contentShape(Rectangle())
    .opacity(status.kind == .trashed ? M.reviewDimmedOpacity : 1)
    .onHover { hovered = $0 }
    .contextMenu { CompressCardContextMenu(card: card, status: status, model: model) }
    .accessibilityAction(named: CompressCardActions.remove.help) {
      if CompressCardActions.canRemove(status) { model.remove(card.id) }
    }
  }

  @ViewBuilder
  private func shelfLine(_ status: CompressCardStatus) -> some View {
    let tone = status.kind == .failed || status.kind == .notRestored ? palette.failed : palette.secondary
    if status.kind == .compressed, let percent = status.percent {
      let after = status.shelf.components(separatedBy: " · ").first ?? status.shelf
      let mark = Text(percent).fontWeight(.semibold)
        .foregroundStyle(status.isSaving ? palette.done : palette.secondary)
      Text("\(after) · \(mark)")
        .foregroundStyle(palette.secondary)
        .pinaxCaption()
        .monospacedDigit()
        .lineLimit(1)
        .help(status.lineText)
    } else {
      Text(status.shelf)
        .foregroundStyle(tone)
        .pinaxCaption()
        .lineLimit(1)
        .help(status.meta.isEmpty ? status.lineText : status.meta)
    }
  }

  /// The hover bar: the List card's buttons on the picture's glass, the
  /// Compact card's where the cell is too narrow for them.
  private func actionBar(_ status: CompressCardStatus) -> some View {
    ViewThatFits(in: .horizontal) {
      actionBar(status, compact: false)
      actionBar(status, compact: true)
    }
  }

  private func actionBar(_ status: CompressCardStatus, compact: Bool) -> some View {
    let specs = CompressCardActions.specs(for: status)
    return HStack(spacing: M.imagePillButtonGap) {
      ForEach(Array(specs.enumerated()), id: \.element.id) { index, spec in
        Button {
          CompressCardActions.perform(spec, card: card.id, model: model)
        } label: {
          Image(systemName: spec.symbol)
        }
        .buttonStyle(DropZoneGlyphButtonStyle(symbol: spec.symbol))
        // Over the picture; the trailing end of the bar is the cell's.
        .dropZoneHelp(spec.help, alignment: index == 0 ? .center : .trailing)
        .accessibilityLabel(spec.help)
        .disabled(!CompressCardActions.isEnabled(spec, card: card, status: status))
      }
    }
    .environment(\.dropZoneCompact, compact)
    .environment(\.dropZoneCardHovered, true)
    .padding(M.imagePillPadding)
    .dropZoneImageGlass(RoundedRectangle(cornerRadius: M.imagePillRadius, style: .continuous))
    .fixedSize()
    .padding(M.imagePillInset)
  }
}

// MARK: - Batch card

/// What a drop of more than the threshold leaves in the zone, laid out as
/// the single-image card: three stacked thumbnails with the progress ring
/// round them, the count, the batch's state and its details, and the icon
/// row. Clicking the card's empty space brings the batch window forward.
struct CompressBatchCardView: View {
  let batch: CompressZoneModel.BatchCard
  @ObservedObject var model: CompressZoneModel
  @ObservedObject var state: DropZoneViewState
  var compact = false
  @Environment(\.colorScheme) private var colorScheme
  @State private var hovered = false

  private var palette: DropZonePalette { .of(colorScheme) }
  private typealias M = DesignMetrics.dropZone

  static let showWindow = DropZoneCardActionSpec(id: "window", symbol: "macwindow", help: "Show Window")
  static let restore = DropZoneCardActionSpec(
    id: "restore", symbol: CompressCardActions.restore.symbol, help: "Restore Originals")
  static let reveal = CompressCardActions.reveal
  static let specs = [showWindow, restore, reveal]

  /// Not started: Restore and Show in Finder grey. Running: Restore grey.
  /// Done: all three.
  static func isEnabled(_ spec: DropZoneCardActionSpec, state: CompressZoneModel.BatchCard.State) -> Bool {
    switch state {
    case .notStarted: return spec != restore && spec != reveal
    case .running: return spec != restore
    case .finished: return true
    }
  }

  /// The same for a batch whose photos are added to Photos: without
  /// originals or a folder, those buttons have nothing to act on.
  static func isEnabled(_ spec: DropZoneCardActionSpec, batch: CompressZoneModel.BatchCard) -> Bool {
    if spec == restore && !batch.canRestore { return false }
    if spec == reveal && batch.folder == nil && !batch.canRestore { return false }
    return isEnabled(spec, state: batch.state)
  }

  /// The × on hover: not while the batch runs (that is the window's).
  static func canRemove(_ state: CompressZoneModel.BatchCard.State) -> Bool {
    if case .running = state { return false }
    return true
  }

  /// The second and third lines.
  static func lines(_ batch: CompressZoneModel.BatchCard) -> (state: String, detail: String) {
    let size = PinaxFormat.fileSize(batch.bytes)
    switch batch.state {
    case .notStarted:
      return ("Not started", batch.formats.isEmpty ? size : "\(size) · \(batch.formats)")
    case .running(let done, let total):
      return ("Compressing \(done) of \(total)", size)
    case .finished(let totals):
      var state = "\(PinaxFormat.fileSize(totals.bytesBefore)) → \(PinaxFormat.fileSize(totals.bytesAfter))"
      if let percent = CompressCardStatus.percent(
        before: Int(totals.bytesBefore), after: Int(totals.bytesAfter))
      {
        state += " · \(percent)"
      }
      var detail = ["\(totals.compressed) compressed"]
      if totals.skipped > 0 { detail.append("\(totals.skipped) skipped") }
      if totals.failed > 0 { detail.append("\(totals.failed) failed") }
      return (state, detail.joined(separator: " · "))
    }
  }

  var body: some View {
    let lines = Self.lines(batch)
    Group {
      if compact { compactRow(lines) } else { listRow(lines) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .modifier(DropZoneCardGround(hovered: hovered, compact: compact))
    .overlay(alignment: .topTrailing) {
      if hovered && Self.canRemove(batch.state) {
        DropZoneRemoveButton { model.removeBatch() }
          .padding(compact ? M.compactRemoveInsets : M.removeInsets)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { model.showBatch() }
    .onHover { hovered = $0 }
    .accessibilityElement(children: .contain)
    .accessibilityAction(named: CompressCardActions.remove.help) {
      if Self.canRemove(batch.state) { model.removeBatch() }
    }
  }

  private var title: String { batch.count == 1 ? "1 image" : "\(batch.count) images" }

  private func listRow(_ lines: (state: String, detail: String)) -> some View {
    HStack(alignment: .center, spacing: M.cardGap) {
      stack
      VStack(alignment: .leading, spacing: M.cardRowGap) {
        VStack(alignment: .leading, spacing: M.cardLineSpacing) {
          Text(title)
            .fontWeight(.semibold)
            .pinaxBody()
            .lineLimit(1)
            .padding(.trailing, M.removeButtonSize)
          stateLine(lines.state)
          Text(lines.detail)
            .foregroundStyle(palette.secondary)
            .pinaxSecondary()
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.tail)
            .dropZoneFullText(lines.detail)
        }
        buttonRow
          .padding(.leading, -M.actionRowLead)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(M.cardPadding)
  }

  /// One Compact row like an image's: the count; the ring and the state,
  /// the counts at its end; the icons.
  private func compactRow(_ lines: (state: String, detail: String)) -> some View {
    DropZoneCompactCard(name: title, detail: lines.detail) {
      HStack(spacing: M.compactStatusGap) {
        switch batch.state {
        case .notStarted:
          DropZoneProgressRing(
            waiting: true, tint: palette.compress.zone, reducesMotion: state.reducesMotion)
        case .running(let done, let total):
          DropZoneProgressRing(
            waiting: false, share: total > 0 ? Double(done) / Double(total) : 0,
            tint: palette.compress.zone, reducesMotion: state.reducesMotion)
        case .finished:
          EmptyView()
        }
        stateLine(lines.state)
      }
    } row: {
      buttonRow
    }
  }

  private var buttonRow: some View {
    HStack(spacing: M.cardButtonGap) { actionButtons }
      .modifier(DropZoneActionCapsule(shown: hovered))
      .environment(\.dropZoneCardHovered, hovered)
  }

  /// The second line: `38 MB → 6,1 MB` and the saving on its pill, or
  /// the state.
  @ViewBuilder
  private func stateLine(_ text: String) -> some View {
    let parts = text.components(separatedBy: " · ")
    Group {
      if case .finished = batch.state, parts.count == 2 {
        HStack(spacing: M.savingGap) {
          CompressStatusLine.sizesText(parts[0], palette: palette)
            .foregroundStyle(palette.secondary)
            .layoutPriority(1)
          DropZoneSavingMark(percent: parts[1], isSaving: parts[1].hasPrefix("−"))
        }
      } else {
        Text(text).foregroundStyle(palette.secondary)
      }
    }
    .pinaxSecondary()
    .monospacedDigit()
    .lineLimit(1)
    .truncationMode(.tail)
  }

  @ViewBuilder
  private var actionButtons: some View {
    let specs = Self.specs
    ForEach(Array(specs.enumerated()), id: \.element.id) { index, spec in
      Button {
        perform(spec)
      } label: {
        Image(systemName: spec.symbol)
      }
      .buttonStyle(DropZoneGlyphButtonStyle(symbol: spec.symbol))
      .dropZoneHelp(spec.help, alignment: DropZoneHelp.alignment(index: index, count: specs.count))
      .accessibilityLabel(spec.help)
      .fixedSize()
      .disabled(!Self.isEnabled(spec, batch: batch))
    }
  }

  private func perform(_ spec: DropZoneCardActionSpec) {
    switch spec.id {
    case Self.showWindow.id: model.showBatch()
    case Self.restore.id: model.restoreBatch()
    default: model.revealBatchFolder()
    }
  }

  /// Up to three thumbnails, fanned a little, in the thumbnail's square,
  /// with the single card's ring round them: the share done while running.
  private var stack: some View {
    let side = M.thumbnail
    let shown = Array(batch.thumbnails.prefix(3))
    return ZStack {
      ForEach(Array(shown.enumerated().reversed()), id: \.offset) { index, image in
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: side - 8, height: side - 8)
          .clipShape(RoundedRectangle(cornerRadius: M.thumbnailRadius, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: M.thumbnailRadius, style: .continuous)
              .strokeBorder(palette.paper, lineWidth: 1.5))
          .rotationEffect(.degrees([0, -7, 7][index]))
          .offset(x: [0, -3, 3][index], y: [2, 0, -1][index])
      }
      if shown.isEmpty {
        RoundedRectangle(cornerRadius: M.thumbnailRadius, style: .continuous)
          .fill(palette.paper)
          .overlay(Image(systemName: "photo.stack").foregroundStyle(.tertiary))
      }
    }
    .frame(width: side, height: side)
    .overlay { ring }
    .animation(DropZonePanelMotion.status(reducesMotion: state.reducesMotion), value: batch.state)
    .accessibilityHidden(true)
  }

  @ViewBuilder
  private var ring: some View {
    if case .running(let done, let total) = batch.state, total > 0 {
      let shape = UploadRingShape(radius: M.thumbnailRadius + M.ringOutset)
      ZStack {
        shape.stroke(palette.track, lineWidth: M.ringWidth)
        shape.trim(from: 0, to: min(max(Double(done) / Double(total), 0), 1))
          .stroke(palette.uploading, style: StrokeStyle(lineWidth: M.ringWidth, lineCap: .round))
      }
      .padding(-M.ringOutset)
      .allowsHitTesting(false)
    }
  }
}

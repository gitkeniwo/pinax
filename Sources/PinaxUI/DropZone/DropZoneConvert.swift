import CatalogCore
import SwiftUI

/// What a reviewed card offers for its source format: converting it, or
/// keeping it. The choice is that card's own override of its project's set.
struct DropZoneConvertChoice: Equatable {
  let format: ConvertibleFormat
  /// The card's copy was made with the format in the set.
  let converts: Bool
  /// What converting makes of the source.
  let target: String
  /// "HEIC → JPEG" when the copy is in another format.
  let formatChange: String?

  /// Nil when there is nothing to choose: a JPEG, a transparent PNG that
  /// stays one, an animation, another format, or an image the library already has.
  init?(prepared: PreparedDrop) {
    guard prepared.originalReason != .inLibrary, let traits = prepared.traits, !traits.isAnimated,
      let format = traits.format,
      !(format == .png && traits.isTransparent && prepared.compression?.formatChange == nil)
    else { return nil }
    self.format = format
    converts = prepared.convertsToJPEG.contains(format)
    switch prepared.compression?.mime {
    case "image/jpeg": target = "JPEG"
    case "image/webp" where format != .webp: target = "WebP"
    default: target = traits.isTransparent ? "PNG" : "JPEG"
    }
    formatChange = prepared.compression?.formatChange
  }

  /// A format left as it is, so no copy was ever to be made. A PNG left a
  /// PNG is still compressed.
  var keepsOriginal: Bool { !converts && format != .png }

  /// The List's pill: "HEIC → JPEG", or "WEBP".
  var listLabel: String { formatChange ?? format.rawValue.uppercased() }

  /// The List's pill on a narrow card: "→ JPEG", or the label as it is.
  var shortLabel: String {
    guard let arrow = listLabel.range(of: "→") else { return listLabel }
    return String(listLabel[arrow.lowerBound...])
  }

  /// The shortened pill's help: the full label, then what it does.
  var shortHelp: String { "\(listLabel) · Change Format" }

  struct Item: Equatable, Identifiable {
    let converts: Bool
    let title: String
    let note: String?
    let isChecked: Bool
    var id: Bool { converts }
  }

  static let keepNote = "Uploaded as it is"

  /// The two choices, the usual one first: converting, except for a PNG.
  func items(checked: Bool) -> [Item] {
    let convert = Item(
      converts: true, title: "Convert to \(target)", note: nil,
      isChecked: checked)
    let keep = Item(
      converts: false, title: "Keep \(format.displayName)",
      note: format == .png ? nil : Self.keepNote, isChecked: !checked)
    return format == .png ? [keep, convert] : [convert, keep]
  }

  /// Off while the card's Compress switch is: nothing is converted then. A
  /// card with no copy has no switch to turn, and its choice may make one.
  static func isEnabled(_ card: DropZoneModel.UploadCard) -> Bool {
    guard case .review(let useOriginal) = card.phase else { return false }
    return !(card.canCompress && useOriginal)
  }
}

/// The menu behind both layouts' pills.
private struct DropZoneConvertMenu<PillLabel: View>: View {
  let card: DropZoneModel.UploadCard
  let choice: DropZoneConvertChoice
  @ObservedObject var model: DropZoneModel
  @ViewBuilder let label: PillLabel

  var body: some View {
    Menu {
      ForEach(choice.items(checked: card.reconversion?.converts ?? choice.converts)) { item in
        Toggle(
          isOn: Binding(
            get: { item.isChecked },
            set: { _ in model.setConverts(card.id, item.converts) })
        ) {
          Text(item.title)
          if let note = item.note { Text(note) }
        }
      }
    } label: {
      label
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
  }
}

/// The List's pill, at the end of the card's size line, drawn as its project
/// token is.
struct DropZoneConvertPill: View {
  let card: DropZoneModel.UploadCard
  let choice: DropZoneConvertChoice
  @ObservedObject var model: DropZoneModel
  /// On a narrow card: "→ JPEG".
  var short = false
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  private var shortens: Bool { short && choice.shortLabel != choice.listLabel }

  var body: some View {
    let enabled = DropZoneConvertChoice.isEnabled(card)
    DropZoneConvertMenu(card: card, choice: choice, model: model) {
      HStack(spacing: M.tokenGap) {
        Text(shortens ? choice.shortLabel : choice.listLabel)
          .lineLimit(1)
        Image(systemName: "chevron.down")
          .imageScale(.small)
      }
      .foregroundStyle(DropZonePalette.of(colorScheme).secondary)
      .pinaxSecondary()
      .fontWeight(.medium)
    }
    .buttonStyle(DropZoneTokenButtonStyle())
    .fixedSize()
    // The token's own padding must not make the line taller.
    .padding(.vertical, -M.tokenPaddingV)
    .disabled(!enabled)
    .opacity(enabled ? 1 : M.reviewDimmedOpacity)
    .help(shortens ? choice.shortHelp : choice.listLabel)
    .accessibilityLabel("\(choice.listLabel) \(card.filename)")
    .dropZoneLayout(.convertPill, card: card.id)
  }
}

/// The Shelf's pill, on the thumbnail opposite the Compress switch: the
/// List's format chip on the picture's glass.
struct DropZoneShelfConvertPill: View {
  let card: DropZoneModel.UploadCard
  let choice: DropZoneConvertChoice
  @ObservedObject var model: DropZoneModel

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let enabled = DropZoneConvertChoice.isEnabled(card)
    DropZoneImageFormatFit(full: choice.listLabel, short: choice.shortLabel) { words in
      DropZoneConvertMenu(card: card, choice: choice, model: model) {
        DropZoneImageFormatFace(text: words)
          .opacity(enabled ? 1 : M.reviewDimmedOpacity)
      }
      .buttonStyle(DropZoneUndimmedButtonStyle())
      .fixedSize()
      .disabled(!enabled)
      .help(words == choice.listLabel ? choice.listLabel : choice.shortHelp)
    }
    .accessibilityLabel("\(choice.listLabel) \(card.filename)")
    .dropZoneLayout(.convertPill, card: card.id)
  }
}

import AppKit
import CatalogCore
import SwiftUI

/// One dropped item on the Shelf: a large status thumbnail, then the name, the
/// status, and the project token on a line of its own. Under the pointer the
/// actions float on a glass pill inside the image's bottom edge, clear of the
/// status; the full words are in the tooltips.
struct ShelfCellView: View, Equatable {
  let card: DropZoneModel.UploadCard
  /// Not observed: the grid redraws a cell when its key changes.
  let model: DropZoneModel
  @ObservedObject var state: DropZoneViewState
  private let key: DropZoneCardKey

  init(card: DropZoneModel.UploadCard, model: DropZoneModel, state: DropZoneViewState) {
    self.card = card
    self.model = model
    self.state = state
    key = DropZoneCardKey(
      card: card, model: model, isSettingsOpen: state.reviewSettings.target == .card(card.id))
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.key == rhs.key && lhs.model === rhs.model && lhs.state === rhs.state
  }
  @Environment(\.colorScheme) private var colorScheme
  @State private var hovered = false

  private var palette: DropZonePalette { .of(colorScheme) }
  private typealias M = DesignMetrics.dropZone

  private var status: DropZoneCardStatus {
    DropZoneCardStatus(card: card, linkHealth: model.linkHealth)
  }

  private var isDone: Bool {
    if case .done = card.phase { return true }
    return false
  }

  var body: some View {
    VStack(alignment: .leading, spacing: M.textSpacing) {
      StatusThumbnail(
        card: card, width: nil, height: M.shelfThumbnail, radius: M.shelfThumbnailRadius,
        knob: M.knobShelf, reducesMotion: state.reducesMotion,
        retry: ResultCardView.retryAction(card.id, model)
      )
      // Dimmed beside a review it is not part of.
      .opacity(model.isAsideFromReview(card.id) ? M.reviewAsideOpacity : 1)
      .onContinuousHover(coordinateSpace: .named(DropZoneView.space)) { phase in
        state.hover.thumbnailHover(
          phase, cardID: card.id,
          imageSize: card.thumbnail.map { CGSize(width: $0.width, height: $0.height) })
      }
      .overlay(alignment: .bottom) {
        if hovered { actionBar }
      }
      .overlay(alignment: .topTrailing) {
        if model.reviewBatch.contains(card.id) {
          reviewSwitch
        } else if hovered && DropZoneModel.canRemove(card) {
          DropZoneRemoveButton(onImage: true) { model.removeCard(card.id) }
            .padding(M.imagePillInset)
            .dropZoneLayout(.remove, card: card.id)
        }
      }
      .overlay(alignment: .topLeading) {
        if model.reviewBatch.contains(card.id),
          let choice = card.prepared.flatMap(DropZoneConvertChoice.init(prepared:))
        {
          DropZoneShelfConvertPill(card: card, choice: choice, model: model)
        }
      }
      .dropZoneImageBackdrop(card.thumbnail)
      .dropZoneLayout(.thumbnail, card: card.id)
      Text(card.filename)
        .fontWeight(.semibold)
        .foregroundStyle(palette.primary)
        .pinaxSecondary()
        .lineLimit(1)
        .truncationMode(.middle)
        .help(card.fileURL.path)
        .opacity(model.isAsideFromReview(card.id) ? M.reviewAsideOpacity : 1)
        .dropZoneLayout(.filename, card: card.id)
      // The token always has the third line, so every cell is as tall
      // and the grid's rows line up at any width.
      statusLine
      projectToken
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    // Where the settings popover stands.
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DropZoneView.space)) } action: {
      state.hover.cardFrames[card.id] = $0
    }
    .onHover { hovered = $0 }
    .contextMenu {
      DropZoneCardContextMenu(
        card: card, model: model, actions: ResultCardView.actions(card.id, model),
        retry: ResultCardView.retryAction(card.id, model),
        canMove: model.canChangeProject(card))
    }
    .accessibilityAction(named: DropZoneRemoveButton.help) {
      if DropZoneModel.canRemove(card) && !model.reviewBatch.contains(card.id) {
        model.removeCard(card.id)
      }
    }
    .dropZoneLayout(.card, card: card.id)
  }

  private var statusLine: some View {
    statusWord
      .lineLimit(1)
      .dropZoneLayout(.statusText, card: card.id)
  }

  private var projectToken: some View {
    DropZoneProjectToken(card: card, model: model, canMove: model.canChangeProject(card))
      .dropZoneLayout(.projectToken, card: card.id)
  }

  /// One word; a refused move or a failure in the failure hue,
  /// with the whole message in the tooltip.
  @ViewBuilder
  private var statusWord: some View {
    if let moveError = card.moveError {
      Text("Not moved")
        .foregroundStyle(palette.failed)
        .pinaxCaption()
        .help(moveError)
        .dropZoneLayout(.moveError, card: card.id)
    } else if status.kind == .failed {
      Text(status.shelfText)
        .foregroundStyle(palette.failed)
        .pinaxCaption()
        .help(status.help ?? "")
    } else if status.kind == .review {
      status.shelfWords(saving: palette.done, unsent: palette.tertiary)
        .foregroundStyle(palette.secondary)
        .pinaxCaption()
        .monospacedDigit()
        .lineLimit(1)
        .help(status.shelfHelp ?? "")
    } else if status.kind == .uploaded {
      if let warning = status.linkWarning {
        DropZoneLinkWarningButton(
          title: "Link down",
          iconSize: 11,
          fontSize: 11.5,
          tooltip: warning.tooltip
        ) {
          model.onOpenBackendSettings?(warning.backendSlug)
        }
      } else {
        DropZoneStatusTimeline(isPaused: state.isPanelHidden) { now in
          let current = DropZoneCardStatus(
            card: card, now: now, linkHealth: model.linkHealth)
          // The sizes do not fit a cell: they are in the tooltip. Beside a
          // long project name even the time gives way to the percentage.
          ViewThatFits(in: .horizontal) {
            current.shelfWords(saving: palette.done).lineLimit(1)
            current.shelfWords(saving: palette.done, short: true).lineLimit(1)
          }
          .foregroundStyle(palette.secondary)
          .pinaxCaption()
          .help(current.shelfHelp ?? "")
        }
      }
    } else {
      Text(status.shelfText)
        .foregroundStyle(palette.secondary)
        .pinaxCaption()
        .help(status.shelfHelp ?? "")
    }
  }

  /// In review, always shown: the switch on a capsule of the picture's
  /// glass, the format pill's height, inside the image's top-right corner.
  private var reviewSwitch: some View {
    HStack(spacing: M.imagePillButtonGap) {
      DropZoneReviewSwitch(card: card, model: model, showsLabel: false)
      DropZoneSettingsButton(
        isOpen: state.reviewSettings.target == .card(card.id), size: M.settingsImageButton,
        disabledReason: DropZoneSettingsButton.disabledReason(card),
        isEnabled: DropZoneModel.canAdjust(card), label: DropZoneSettingsButton.help
      ) { [state, id = card.id] in state.reviewSettings.toggle(.card(id)) }
    }
      .padding(.horizontal, M.imageSwitchPadding)
      .frame(height: M.formatPillHeight)
      .dropZoneImageGlass(Capsule())
      .padding(M.imagePillInset)
  }

  /// The hover bar: the List card's buttons on the picture's glass, inside
  /// the image's bottom edge. Moving is the token's (and the context
  /// menu's), as in List.
  private var actionBar: some View {
    HStack(spacing: M.imagePillButtonGap) {
      let actions = ResultCardView.actions(card.id, model)
      ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
        Button(action: action.perform) {
          Image(systemName: action.symbol)
        }
        .buttonStyle(DropZoneGlyphButtonStyle(symbol: action.symbol))
        .dropZoneHelp(
          action.help, alignment: DropZoneHelp.alignment(index: index, count: actions.count))
        .accessibilityLabel(action.help)
      }
    }
    .disabled(!isDone)
    .environment(\.dropZoneCardHovered, true)
    .padding(M.imagePillPadding)
    .dropZoneImageGlass(RoundedRectangle(cornerRadius: M.imagePillRadius, style: .continuous))
    .fixedSize()
    .padding(M.imagePillInset)
    .dropZoneLayout(.shelfBar, card: card.id)
  }
}

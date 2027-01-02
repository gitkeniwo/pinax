import SwiftUI

/// How a zone panel of a given size lays itself out. A panel at least
/// `smallPanelSide` on both sides is the regular one.
struct ZonePanelLayout: Equatable {
  var size: CGSize

  private typealias M = DesignMetrics.dropZone

  static var regular: ZonePanelLayout { ZonePanelLayout(size: DropZoneSize.defaultSize) }

  /// Gallery and Settings move from the header into the pill's menu.
  var collapsesHeader: Bool { size.width < M.smallPanelSide }
  var isNarrow: Bool { size.width < M.narrowPanelWidth }
  /// Small brackets, and a drag that takes the header's place.
  var isSmall: Bool { size.height < M.smallPanelSide || isNarrow }

  var bracketLength: CGFloat { isSmall ? M.smallBracketLength : M.bracketLength }
  var bracketRadius: CGFloat { isSmall ? M.smallBracketRadius : M.bracketRadius }
  var bracketInset: CGFloat { isSmall ? M.smallBracketInset : M.bracketInset }
  var illustrationGap: CGFloat { isSmall ? M.smallIllustrationGap : M.illustrationGap }

  /// The empty state's tablet, following the content area's height.
  var tabletSide: CGFloat {
    let chrome = M.panelTopInset + M.headerHeight + M.headerGap + M.panelBottomInset
    return min(
      max(size.height - chrome - M.tabletHeightReserve, M.smallTabletMinimum), M.tabletWidth)
  }

  /// A small panel's drag art, fitted above its two lines of words.
  func smallDragScale(forContentHeight height: CGFloat) -> CGFloat {
    let words =
      (isNarrow ? M.narrowTitleLineHeight : M.titleLineHeight) + M.textSpacing
      + M.subtitleLineHeight
    let room = height - words - M.smallDragArtGap - M.smallDragMargins
    return min(M.smallDragScale, max(room, 0) / M.tabletTallHeight)
  }
}

extension EnvironmentValues {
  @Entry var zonePanelLayout = ZonePanelLayout.regular
}

/// The empty state's tablet, scaled whole to the panel.
struct ZoneEmptyTablet: View {
  let kind: DropZoneKind
  @Environment(\.zonePanelLayout) private var layout

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let scale = layout.tabletSide / M.tabletWidth
    ZoneTablet(kind: kind)
      .scaleEffect(scale)
      .frame(width: M.tabletWidth * scale, height: M.tabletHeight * scale)
  }
}

/// A zone's title: body-sized on a narrow panel, one line on a small one.
private struct ZoneTitle: ViewModifier {
  let isBold: Bool
  @Environment(\.zonePanelLayout) private var layout

  func body(content: Content) -> some View {
    if layout.isNarrow {
      content.pinaxBody().fontWeight(isBold ? .bold : .semibold).modifier(ZoneLine())
    } else {
      content.pinaxTitle().fontWeight(isBold ? .bold : nil).modifier(ZoneLine())
    }
  }
}

/// On a small panel a line of words stays one line, clear of the brackets.
private struct ZoneLine: ViewModifier {
  @Environment(\.zonePanelLayout) private var layout

  func body(content: Content) -> some View {
    if layout.isSmall {
      content
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, DesignMetrics.dropZone.smallWordsInset)
    } else {
      content
    }
  }
}

extension View {
  func zoneTitle(isBold: Bool = false) -> some View { modifier(ZoneTitle(isBold: isBold)) }
  func zoneSubtitle() -> some View { pinaxSecondary().modifier(ZoneLine()) }
}

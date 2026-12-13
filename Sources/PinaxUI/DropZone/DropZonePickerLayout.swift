import SwiftUI

/// The Drop Zone's project pill across its whole width: folder, project and,
/// at the trailing end, the library if there is one, then the arrow. The
/// subviews come as folder, project, arrow, library.
struct DropZonePickerLayout: Layout {
  private typealias Metrics = DesignMetrics.dropZone

  /// What is left to the two names, each with its own width at most. The
  /// library gives way first, down to its minimum, then the project.
  static func nameWidths(
    project: CGFloat, library: CGFloat, room: CGFloat, pill: CGFloat
  ) -> (project: CGFloat, library: CGFloat) {
    let widest = min(library, pill * Metrics.libraryNameShare)
    let narrowest = min(widest, Metrics.libraryNameMinWidth)
    let libraryWidth = min(max(min(widest, room - project), narrowest), max(room, 0))
    return (min(project, max(room - libraryWidth, 0)), libraryWidth)
  }

  private static let spacing = DesignMetrics.spacing.s

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let ideal = sizes.map(\.width).reduce(0, +) + Self.spacing * CGFloat(max(sizes.count - 1, 0))
    // As wide as it may be, like a label whose project fills the row.
    return CGSize(width: proposal.width ?? ideal, height: sizes.map(\.height).max() ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard subviews.count >= 3 else { return }
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    func place(_ index: Int, x: CGFloat, width: CGFloat, anchor: UnitPoint = .leading) {
      subviews[index].place(
        at: CGPoint(x: x, y: bounds.midY), anchor: anchor,
        proposal: ProposedViewSize(width: width, height: bounds.height))
    }
    place(0, x: bounds.minX, width: sizes[0].width)
    place(2, x: bounds.maxX, width: sizes[2].width, anchor: .trailing)
    let start = bounds.minX + sizes[0].width + Self.spacing
    let end = bounds.maxX - sizes[2].width - Self.spacing
    guard subviews.count > 3 else {
      place(1, x: start, width: max(end - start, 0))
      return
    }
    let widths = Self.nameWidths(
      project: sizes[1].width, library: sizes[3].width, room: end - start - Self.spacing,
      pill: bounds.width + 2 * Metrics.pillPadding)
    place(1, x: start, width: widths.project)
    place(3, x: end, width: widths.library, anchor: .trailing)
  }
}

extension View {
  /// The header's place in a zone panel: 8 pt below the top, 10 pt from
  /// the sides.
  func dropZoneHeaderInsets() -> some View {
    padding(.top, DesignMetrics.dropZone.panelTopInset)
      .padding(.horizontal, DesignMetrics.dropZone.panelInset)
  }

  /// The content area's: the header's insets, and 8 pt above the bottom.
  func dropZoneContentInsets() -> some View {
    dropZoneHeaderInsets()
      .padding(.bottom, DesignMetrics.dropZone.panelBottomInset)
  }

  /// A bottom bar's: 8 pt above and below, the total 12 pt in, the buttons
  /// 10 pt from the edge.
  func dropZoneBarInsets() -> some View {
    padding(.top, DesignMetrics.dropZone.reviewBarTop)
      .padding(.bottom, DesignMetrics.dropZone.reviewBarBottom)
      .padding(.leading, DesignMetrics.dropZone.reviewBarLeading)
      .padding(.trailing, DesignMetrics.dropZone.panelInset)
  }
}

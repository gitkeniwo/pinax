import SwiftUI

/// A full-width row whose subviews share the width by their `rowWeight`. A
/// subview whose share would cut its content off takes its own width and the
/// others share the rest. When even their own widths don't fit side by side,
/// the subviews stack, each as wide as the row.
struct WeightedRow: Layout {
  let spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
    let gaps = spacing * CGFloat(max(subviews.count - 1, 0))
    let idealWidth = ideals.reduce(gaps) { $0 + $1.width }
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth
    let heights = ideals.map(\.height)
    let fits = widths(in: width, subviews: subviews) != nil
    return CGSize(
      width: width, height: fits ? heights.max() ?? 0 : heights.reduce(gaps, +))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var origin = bounds.origin
    if let widths = widths(in: bounds.width, subviews: subviews) {
      for (subview, width) in zip(subviews, widths) {
        subview.place(
          at: origin, proposal: ProposedViewSize(width: width, height: bounds.height))
        origin.x += width + spacing
      }
    } else {
      for subview in subviews {
        let height = subview.sizeThatFits(.unspecified).height
        subview.place(
          at: origin, proposal: ProposedViewSize(width: bounds.width, height: height))
        origin.y += height + spacing
      }
    }
  }

  private func widths(in width: CGFloat, subviews: Subviews) -> [CGFloat]? {
    Self.widths(
      in: width, spacing: spacing,
      ideals: subviews.map { $0.sizeThatFits(.unspecified).width },
      weights: subviews.map { $0[RowWeightKey.self] })
  }

  /// Each subview's width, or nil when the ideal widths don't fit in one row.
  static func widths(
    in width: CGFloat, spacing: CGFloat, ideals: [CGFloat], weights: [CGFloat]
  ) -> [CGFloat]? {
    var room = width - spacing * CGFloat(max(ideals.count - 1, 0))
    guard ideals.reduce(0, +) <= room else { return nil }
    var result = ideals
    var sharing = Array(ideals.indices)
    while !sharing.isEmpty {
      let unit = room / sharing.reduce(0) { $0 + weights[$1] }
      let tooWide = sharing.filter { ideals[$0] > unit * weights[$0] }
      if tooWide.isEmpty {
        for index in sharing { result[index] = unit * weights[index] }
        break
      }
      room -= tooWide.reduce(0) { $0 + ideals[$1] }
      sharing.removeAll(where: tooWide.contains)
    }
    return result
  }
}

private struct RowWeightKey: LayoutValueKey {
  static let defaultValue: CGFloat = 1
}

extension View {
  /// This view's share of a `WeightedRow`, relative to its neighbours' 1.
  func rowWeight(_ weight: CGFloat) -> some View {
    layoutValue(key: RowWeightKey.self, value: weight)
  }
}

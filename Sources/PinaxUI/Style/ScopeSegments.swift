import SwiftUI

/// The scope bar's segmented control: a grey track, the selected segment a
/// white chip, each segment's count a quiet number after its title.
struct ScopeSegments<Value: Hashable>: View {
  struct Item {
    let value: Value
    let title: String
    let count: Int
  }

  let items: [Item]
  let selection: Value
  let select: (Value) -> Void

  var body: some View {
    HStack(spacing: DesignMetrics.spacing.none) {
      ForEach(items.indices, id: \.self) { index in
        segment(items[index])
      }
    }
    .padding(DesignMetrics.externalsTable.segmentPadding)
    .background(
      PinaxPalette.grp,
      in: RoundedRectangle(
        cornerRadius: DesignMetrics.externalsTable.segmentGroupRadius, style: .continuous))
  }

  private func segment(_ item: Item) -> some View {
    let isSelected = selection == item.value
    return Button {
      guard !isSelected else { return }
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) { select(item.value) }
    } label: {
      HStack(spacing: DesignMetrics.externalsTable.segmentSpacing) {
        Text(item.title)
          .pinaxScopeSegment()
          .fontWeight(isSelected ? .medium : .regular)
          .lineLimit(1)
          .fixedSize()
        // The count as a plain tabular number, a step quieter than the name.
        Text(item.count.formatted())
          .pinaxCount()
          .monospacedDigit()
          .foregroundStyle(isSelected ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
          .lineLimit(1)
          .fixedSize()
      }
      .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
      .padding(.horizontal, DesignMetrics.externalsTable.segmentHorizontalPadding)
      .padding(.vertical, DesignMetrics.externalsTable.segmentVerticalPadding)
      .background {
        if isSelected {
          RoundedRectangle(
            cornerRadius: DesignMetrics.externalsTable.segmentRadius, style: .continuous
          )
          .fill(PinaxPalette.segment)
          .shadow(
            color: .black.opacity(DesignMetrics.externalsTable.segmentShadowOpacity),
            radius: DesignMetrics.externalsTable.segmentShadowRadius, y: 1)
          .overlay {
            RoundedRectangle(
              cornerRadius: DesignMetrics.externalsTable.segmentRadius, style: .continuous
            )
            .strokeBorder(
              .black.opacity(DesignMetrics.externalsTable.segmentShadowOpacity),
              lineWidth: DesignMetrics.externalsTable.segmentHairline)
          }
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

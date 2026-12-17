import SwiftUI

/// A thumbnail's status ring is an AppKit view (`StatusRingView`), and a
/// SwiftUI layer effect cannot draw one: inside the edge blur's
/// `visualEffect`, enabled or not, the view is never made and SwiftUI
/// draws its yellow placeholder over the thumbnail instead. So a list
/// whose cards may blur lifts the rings out: each thumbnail reports where
/// its ring goes, and the card's wrapper draws it over the card, outside
/// the effect.
struct DropZoneStatusRing: Equatable {
  let radius: CGFloat
  let mode: StatusRingMode
  let reducesMotion: Bool
  let trackColor: Color
  let activeColor: Color
}

/// Each lifted ring by card, with the bounds of the thumbnail it rings.
struct DropZoneStatusRingKey: PreferenceKey {
  struct Entry {
    let id: UUID
    let ring: DropZoneStatusRing
    let bounds: Anchor<CGRect>
  }

  static let defaultValue: [Entry] = []

  static func reduce(value: inout [Entry], nextValue: () -> [Entry]) {
    value.append(contentsOf: nextValue())
  }
}

extension EnvironmentValues {
  /// Set by `dropZoneStatusRings()`: the thumbnails inside report their
  /// rings instead of drawing them.
  @Entry var dropZoneLiftsStatusRings = false
}

extension View {
  /// A card or cell whose thumbnail may show a status ring, wrapped in the
  /// edge blur: draws the rings its thumbnails report, unblurred, over it.
  /// Apply it outside `dropZoneEdgeBlur(liveUntil:)`.
  func dropZoneStatusRings() -> some View {
    modifier(DropZoneStatusRingLayer())
  }

  /// A thumbnail's status ring, `nil` for none: drawn over the thumbnail,
  /// `M.ringOutset` outside it, or reported to the card's wrapper.
  func dropZoneStatusRing(_ ring: DropZoneStatusRing?, id: UUID) -> some View {
    modifier(DropZoneStatusRingSlot(ring: ring, id: id))
  }
}

private struct DropZoneStatusRingSlot: ViewModifier {
  let ring: DropZoneStatusRing?
  let id: UUID
  @Environment(\.dropZoneLiftsStatusRings) private var lifts

  func body(content: Content) -> some View {
    if lifts {
      content.anchorPreference(key: DropZoneStatusRingKey.self, value: .bounds) { bounds in
        ring.map { [DropZoneStatusRingKey.Entry(id: id, ring: $0, bounds: bounds)] } ?? []
      }
    } else {
      content.overlay {
        if let ring { DropZoneStatusRingDrawing(ring: ring) }
      }
    }
  }
}

private struct DropZoneStatusRingLayer: ViewModifier {
  func body(content: Content) -> some View {
    content
      .environment(\.dropZoneLiftsStatusRings, true)
      .overlayPreferenceValue(DropZoneStatusRingKey.self) { entries in
        GeometryReader { proxy in
          ForEach(entries, id: \.id) { entry in
            let frame = proxy[entry.bounds]
            DropZoneStatusRingDrawing(ring: entry.ring)
              .frame(width: frame.width, height: frame.height)
              .offset(x: frame.minX, y: frame.minY)
          }
        }
      }
  }
}

/// The ring itself, the size of the thumbnail it rings.
private struct DropZoneStatusRingDrawing: View {
  let ring: DropZoneStatusRing

  var body: some View {
    StatusRingView(
      radius: ring.radius, mode: ring.mode, reducesMotion: ring.reducesMotion,
      trackColor: ring.trackColor, activeColor: ring.activeColor
    )
    .padding(-DesignMetrics.dropZone.ringOutset)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

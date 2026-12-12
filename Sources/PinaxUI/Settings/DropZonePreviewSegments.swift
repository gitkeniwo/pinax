import AppKit
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// A native segmented control whose segments can carry an image beside
/// their word, and which reports every click — the selected segment's
/// too, so choosing it again can show its state from the start.
struct PreviewSegments: NSViewRepresentable {
  struct Segment: Equatable {
    let label: String
    var image: NSImage?
    var toolTip: String?
  }

  let segments: [Segment]
  let selected: Int
  let onSelect: (Int) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

  func makeNSView(context: Context) -> NSSegmentedControl {
    let control = NSSegmentedControl()
    control.trackingMode = .selectOne
    control.segmentStyle = .automatic
    control.target = context.coordinator
    control.action = #selector(Coordinator.clicked(_:))
    control.setContentHuggingPriority(.required, for: .horizontal)
    return control
  }

  func updateNSView(_ control: NSSegmentedControl, context: Context) {
    context.coordinator.onSelect = onSelect
    if context.coordinator.segments != segments {
      context.coordinator.segments = segments
      control.segmentCount = segments.count
      for (index, segment) in segments.enumerated() {
        control.setLabel(segment.label, forSegment: index)
        control.setImage(segment.image, forSegment: index)
        control.setImageScaling(.scaleNone, forSegment: index)
        control.setToolTip(segment.toolTip, forSegment: index)
        control.setWidth(0, forSegment: index)
      }
    }
    if control.selectedSegment != selected { control.selectedSegment = selected }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context)
    -> CGSize?
  {
    nsView.intrinsicContentSize
  }

  @MainActor
  final class Coordinator: NSObject {
    var onSelect: (Int) -> Void
    var segments: [Segment] = []

    init(onSelect: @escaping (Int) -> Void) { self.onSelect = onSelect }

    @objc func clicked(_ sender: NSSegmentedControl) {
      onSelect(sender.selectedSegment)
    }
  }
}

/// The preview's two switches: which zone it shows (Upload | Compress,
/// each with its glyph in the zone's colour) above the desktop, and which
/// state, below it. Results carries ↻: choosing the shown state again
/// replays it.
enum DropZonePreviewSwitches {
  /// Built once, so the control is not rebuilt on every update.
  static let zoneSegments: [PreviewSegments.Segment] = DropZonePreviewZone.allCases.map { zone in
    PreviewSegments.Segment(label: zone.label, image: glyph(zone.kind))
  }

  static let replayHelp = "Click again to replay"

  static func stateSegments(for zone: DropZonePreviewZone) -> [PreviewSegments.Segment] {
    zone == .upload ? uploadStates : compressStates
  }

  private static let uploadStates = states(DropZonePreviewZone.upload.stages)
  private static let compressStates = states(DropZonePreviewZone.compress.stages)

  private static func states(_ stages: [DropZonePreviewStage]) -> [PreviewSegments.Segment] {
    stages.map { stage in
      stage == .results
        ? PreviewSegments.Segment(label: stage.label, image: replayImage, toolTip: replayHelp)
        : PreviewSegments.Segment(label: stage.label)
    }
  }

  private static let replayImage: NSImage? = NSImage(
    systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "Replay")?
    .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))

  /// A zone's glyph in its colour, drawn in a 24 box: upload's two rising
  /// chevrons, compress's two arrows pressing in.
  static func glyph(_ kind: DropZoneKind) -> NSImage {
    let side = Metrics.previewZoneGlyph
    let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
      let path = NSBezierPath()
      for line in glyphLines(kind) {
        path.move(to: line[0])
        for point in line.dropFirst() { path.line(to: point) }
      }
      let scale = rect.width / 24
      path.transform(using: AffineTransform(scaleByX: scale, byY: scale))
      path.lineWidth = Metrics.previewZoneGlyphLine * scale
      path.lineCapStyle = .butt
      path.lineJoinStyle = .miter
      DropZonePalette.nsZone(kind).setStroke()
      path.stroke()
      return true
    }
    image.isTemplate = false
    image.accessibilityDescription = nil
    return image
  }

  /// The glyph's lines in its 24 box.
  static func glyphLines(_ kind: DropZoneKind) -> [[CGPoint]] {
    let points: [[(CGFloat, CGFloat)]] =
      switch kind {
      case .upload: [[(6.5, 12.5), (12, 7.5), (17.5, 12.5)], [(6.5, 18), (12, 13), (17.5, 18)]]
      case .compress:
        [
          [(4, 4), (10, 10)], [(10, 5), (10, 10), (5, 10)],
          [(20, 20), (14, 14)], [(14, 19), (14, 14), (19, 14)],
        ]
      }
    return points.map { $0.map { CGPoint(x: $0.0, y: $0.1) } }
  }
}

extension DropZonePreviewZone {
  var kind: DropZoneKind { self == .upload ? .upload : .compress }
}

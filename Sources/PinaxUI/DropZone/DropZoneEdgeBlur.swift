import SwiftUI

/// The cards scroll under the header and the bottom pills, and blur there
/// progressively: fully from the panel's edge to the bar's centre line,
/// easing to clear by the line where the list begins, so a card resting at
/// either end of the list is sharp. Only the cards blur — each through a
/// layer effect keyed to where it is in the list's visible frame — never
/// the panel's glass. A faint wash of the panel's tint lies over each band
/// so the bars read; with Reduce Transparency the wash turns solid and
/// nothing blurs.
enum DropZoneEdgeBlur {
  /// What lies under the list's last card: the compress zone's floating
  /// pills, nothing (the list runs to the panel's bottom edge), or a bar
  /// laid out below the list (Review's), where the list stops.
  enum Bottom {
    case bar, edge, flush
  }

  /// The compiled shader, or nil where the build has none (a command-line
  /// build copies the source as it is): the bands are then only the wash.
  static let library: ShaderLibrary? = {
    guard let url = Bundle.module.url(forResource: "default", withExtension: "metallib") else {
      return nil
    }
    return ShaderLibrary(url: url)
  }()

  /// The list's visible frame, clipped to the panel: its top is the
  /// panel's top edge. The cards measure where they are in it. The scroll
  /// view's own space will not do: it starts below the content margin and
  /// ends above the bottom one, so the bands would land a margin deep.
  static let space = NamedCoordinateSpace.named("DropZoneEdgeBlur.visibleFrame")

  /// The blur's σ at height `y` in the list's visible frame, as the shader
  /// works it out: `edgeBlurRadius` from an edge to its band's full line,
  /// easing to 0 by its clear line.
  static func sigma(at y: CGFloat, edges: Edges, height: CGFloat) -> CGFloat {
    let e = max(
      ease(y, full: edges.topFull, clear: edges.topClear),
      ease(height - y, full: edges.bottomFull, clear: edges.bottomClear))
    return DesignMetrics.dropZone.edgeBlurRadius * e
  }

  /// 1 up to `full` in from the edge, smoothly to 0 at `clear`.
  private static func ease(_ inset: CGFloat, full: CGFloat, clear: CGFloat) -> CGFloat {
    guard clear > 0 else { return 0 }
    let t = min(max((clear - inset) / max(clear - full, 0.001), 0), 1)
    return t * t * (3 - 2 * t)
  }

  /// The bands a list has, set by `dropZoneUnderBars` for its cards.
  struct Edges: Equatable, Sendable {
    /// How far in from each edge the blur is full, and where it is gone;
    /// 0 for none.
    var topFull: CGFloat = 0
    var topClear: CGFloat = 0
    var bottomFull: CGFloat = 0
    var bottomClear: CGFloat = 0
    var blurs = false

    /// A card from `minY` to `maxY` in a visible frame `height` tall
    /// reaches into a band.
    func reaches(minY: CGFloat, maxY: CGFloat, height: CGFloat) -> Bool {
      minY < topClear || (bottomClear > 0 && maxY > height - bottomClear)
    }
  }
}

extension EnvironmentValues {
  @Entry var dropZoneEdges = DropZoneEdgeBlur.Edges()
}

extension View {
  /// A zone's list or shelf: stretched under the header up to the panel's
  /// top, and under the bottom pills or to the panel's bottom edge, its
  /// content kept clear of both at the ends, clipped to the panel's shape,
  /// with the bands' wash over it. Its cards blur through
  /// `dropZoneEdgeBlur(liveUntil:)`.
  func dropZoneUnderBars(bottom: DropZoneEdgeBlur.Bottom) -> some View {
    modifier(DropZoneUnderBars(bottom: bottom))
  }

  /// One card or cell of a list under the bars: blurred where it is in a
  /// band. A card whose thumbnail shows the status ring stays sharp until
  /// `liveUntil`: the ring is drawn by AppKit, which a layer effect cannot
  /// draw. The card blurs again on its own once that time passes, without
  /// waiting for the list to redraw.
  func dropZoneEdgeBlur(liveUntil: Date? = nil) -> some View {
    modifier(DropZoneEdgeBlurItem(liveUntil: liveUntil))
  }
}

private struct DropZoneUnderBars: ViewModifier {
  let bottom: DropZoneEdgeBlur.Bottom
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private typealias M = DesignMetrics.dropZone

  private var edges: DropZoneEdgeBlur.Edges {
    let bar = bottom == .bar
    return DropZoneEdgeBlur.Edges(
      topFull: M.edgeTopFull, topClear: M.edgeTopClear,
      bottomFull: bar ? M.edgeBottomFull : 0, bottomClear: bar ? M.edgeBottomClear : 0,
      blurs: !reduceTransparency && DropZoneEdgeBlur.library != nil)
  }

  private var bottomMargin: CGFloat {
    switch bottom {
    case .bar: M.listBarMargin
    case .edge: M.panelBottomInset
    case .flush: 0
    }
  }

  func body(content: Content) -> some View {
    let edges = self.edges
    let radius = M.panelRadius
    let bottomRadius = bottom == .flush ? 0 : radius
    content
      .contentMargins(.top, M.listTopMargin, for: .scrollContent)
      .contentMargins(.bottom, bottomMargin, for: .scrollContent)
      .environment(\.dropZoneEdges, edges)
      .padding(.horizontal, M.panelInset)
      .overlay { bands(edges) }
      .clipShape(
        UnevenRoundedRectangle(
          topLeadingRadius: radius, bottomLeadingRadius: bottomRadius,
          bottomTrailingRadius: bottomRadius, topTrailingRadius: radius, style: .continuous))
      .coordinateSpace(DropZoneEdgeBlur.space)
      // Out from the content area to the panel's edges.
      .padding(.top, -M.listTopMargin)
      .padding(.horizontal, -M.panelInset)
      .padding(.bottom, bottom == .flush ? 0 : -M.panelBottomInset)
  }

  private func bands(_ edges: DropZoneEdgeBlur.Edges) -> some View {
    VStack(spacing: DesignMetrics.spacing.none) {
      band(full: edges.topFull, clear: edges.topClear, edgeAtTop: true)
      Spacer(minLength: 0)
      if edges.bottomClear > 0 {
        band(full: edges.bottomFull, clear: edges.bottomClear, edgeAtTop: false)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// The panel's tint from the edge to the bar's centre line, 22 % or solid
  /// with Reduce Transparency, fading out by the line where the list begins.
  private func band(full: CGFloat, clear: CGFloat, edgeAtTop: Bool) -> some View {
    let palette = DropZonePalette.of(colorScheme)
    let edge = palette.panelTint(opacity: reduceTransparency ? 1 : M.edgeTintOpacity)
    let transparent = palette.panelTint(opacity: 0)
    return LinearGradient(
      stops: [
        .init(color: edge, location: 0),
        .init(color: edge, location: full / clear),
        .init(color: transparent, location: 1),
      ],
      startPoint: edgeAtTop ? .top : .bottom, endPoint: edgeAtTop ? .bottom : .top
    )
    .frame(height: clear)
  }
}

private struct DropZoneEdgeBlurItem: ViewModifier {
  let liveUntil: Date?
  @Environment(\.dropZoneEdges) private var edges
  /// When the card last checked the clock: at its first showing, when
  /// `liveUntil` changes, and when it passes.
  @State private var now = Date()

  private typealias M = DesignMetrics.dropZone

  func body(content: Content) -> some View {
    blurred(content)
      .task(id: liveUntil) {
        now = Date()
        guard let liveUntil, liveUntil != .distantFuture else { return }
        let left = liveUntil.timeIntervalSince(now)
        guard left > 0 else { return }
        try? await Task.sleep(for: .seconds(left))
        if !Task.isCancelled { now = Date() }
      }
  }

  @ViewBuilder
  private func blurred(_ content: Content) -> some View {
    // Decided once per run, so a card never changes identity over it.
    if let library = DropZoneEdgeBlur.library {
      let edges = self.edges
      let isLive = liveUntil.map { $0 > now } ?? false
      let isOn = edges.blurs && !isLive
      content.visualEffect { effect, proxy in
        let frame = proxy.frame(in: DropZoneEdgeBlur.space)
        let height = proxy.bounds(of: DropZoneEdgeBlur.space)?.height ?? 0
        let inBand = isOn && edges.reaches(minY: frame.minY, maxY: frame.maxY, height: height)
        let reach = M.edgeBlurReach * M.edgeBlurRadius
        func pass(_ axis: CGPoint, saturation: Double) -> Shader {
          library.dropZoneEdgeBlur(
            .float4(edges.topFull, edges.topClear, edges.bottomFull, edges.bottomClear),
            .float2(height, frame.minY),
            .float2(axis), .float(M.edgeBlurRadius), .float(M.edgeBlurStep),
            .float(M.edgeBlurReach), .float(saturation))
        }
        return
          effect
          .layerEffect(
            pass(CGPoint(x: 1, y: 0), saturation: 0),
            maxSampleOffset: CGSize(width: reach, height: 0), isEnabled: inBand)
          .layerEffect(
            pass(CGPoint(x: 0, y: 1), saturation: M.edgeBlurSaturation),
            maxSampleOffset: CGSize(width: 0, height: reach), isEnabled: inBand)
      }
    } else {
      content
    }
  }
}

extension DropZoneModel.UploadCard {
  /// Until when its thumbnail shows the status ring: for good while it
  /// waits or is on the way, for a moment after it lands, else nil.
  var statusRingEnds: Date? {
    if phase.isPending { return .distantFuture }
    return landedAt?.addingTimeInterval(UploadRing.finishTime)
  }
}

extension CompressZoneModel.Card {
  /// Until when its thumbnail shows the compressing ring.
  var statusRingEnds: Date? { phase == .compressing ? .distantFuture : nil }
}

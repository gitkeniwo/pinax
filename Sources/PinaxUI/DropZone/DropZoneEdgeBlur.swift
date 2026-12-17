import SwiftUI

/// The cards scroll under the header and the bottom pills, and blur there
/// progressively: most at the panel's edge, clear again 52 pt in at the
/// top and 64 pt in at the bottom. Only the cards blur — each through a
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

  /// The blur's σ at height `y` in the list's visible frame, as the shader
  /// works it out: `edgeBlurRadius` at an edge, eased in to 0 across the
  /// band.
  static func sigma(at y: CGFloat, edges: Edges, height: CGFloat) -> CGFloat {
    var t: CGFloat = 0
    if edges.top > 0 { t = max(t, min(max((edges.top - y) / edges.top, 0), 1)) }
    if edges.bottom > 0 {
      t = max(t, min(max((y - (height - edges.bottom)) / edges.bottom, 0), 1))
    }
    return DesignMetrics.dropZone.edgeBlurRadius * t * t
  }

  /// The bands a list has, set by `dropZoneUnderBars` for its cards.
  struct Edges: Equatable, Sendable {
    /// Each band's height; 0 for none.
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var blurs = false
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
  /// `dropZoneEdgeBlur(isLive:)`.
  func dropZoneUnderBars(bottom: DropZoneEdgeBlur.Bottom) -> some View {
    modifier(DropZoneUnderBars(bottom: bottom))
  }

  /// One card or cell of a list under the bars: blurred where it is in a
  /// band. A card whose thumbnail shows the status ring stays sharp: the
  /// ring is drawn by AppKit, which a layer effect cannot draw.
  func dropZoneEdgeBlur(isLive: Bool = false) -> some View {
    modifier(DropZoneEdgeBlurItem(isLive: isLive))
  }
}

private struct DropZoneUnderBars: ViewModifier {
  let bottom: DropZoneEdgeBlur.Bottom
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private typealias M = DesignMetrics.dropZone

  private var edges: DropZoneEdgeBlur.Edges {
    DropZoneEdgeBlur.Edges(
      top: M.edgeTopBand, bottom: bottom == .bar ? M.edgeBottomBand : 0,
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
      // Out from the content area to the panel's edges.
      .padding(.top, -M.listTopMargin)
      .padding(.horizontal, -M.panelInset)
      .padding(.bottom, bottom == .flush ? 0 : -M.panelBottomInset)
  }

  private func bands(_ edges: DropZoneEdgeBlur.Edges) -> some View {
    VStack(spacing: DesignMetrics.spacing.none) {
      band(height: edges.top, edgeAtTop: true)
      Spacer(minLength: 0)
      if edges.bottom > 0 {
        band(height: edges.bottom, edgeAtTop: false)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// Clear over the band's inner 30 %, then the panel's tint rising to the
  /// edge: 22 %, or solid with Reduce Transparency.
  private func band(height: CGFloat, edgeAtTop: Bool) -> some View {
    let palette = DropZonePalette.of(colorScheme)
    let edge = palette.panelTint(opacity: reduceTransparency ? 1 : M.edgeTintOpacity)
    let clear = palette.panelTint(opacity: 0)
    return LinearGradient(
      stops: [
        .init(color: edge, location: 0),
        .init(color: clear, location: 1 - M.edgeTintStart),
      ],
      startPoint: edgeAtTop ? .top : .bottom, endPoint: edgeAtTop ? .bottom : .top
    )
    .frame(height: height)
  }
}

private struct DropZoneEdgeBlurItem: ViewModifier {
  let isLive: Bool
  @Environment(\.dropZoneEdges) private var edges

  private typealias M = DesignMetrics.dropZone

  func body(content: Content) -> some View {
    // Decided once per run, so a card never changes identity over it.
    if let library = DropZoneEdgeBlur.library {
      let edges = self.edges
      let isOn = edges.blurs && !isLive
      content.visualEffect { effect, proxy in
        let frame = proxy.frame(in: .scrollView(axis: .vertical))
        let height = proxy.bounds(of: .scrollView(axis: .vertical))?.height ?? 0
        let inBand =
          isOn
          && (frame.minY < edges.top || (edges.bottom > 0 && frame.maxY > height - edges.bottom))
        let reach = M.edgeBlurReach * M.edgeBlurRadius
        func pass(_ axis: CGPoint, saturation: Double) -> Shader {
          library.dropZoneEdgeBlur(
            .float4(edges.top, edges.bottom, height, frame.minY),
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
  /// Its thumbnail shows the status ring: waiting, on the way, or just
  /// landed.
  var showsStatusRing: Bool {
    if phase.isPending { return true }
    guard let landedAt else { return false }
    return Date().timeIntervalSince(landedAt) < UploadRing.finishTime
  }
}

extension CompressZoneModel.Card {
  /// Its thumbnail shows the compressing ring.
  var showsStatusRing: Bool { phase == .compressing }
}

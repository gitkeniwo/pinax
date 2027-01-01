import AppKit
import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings
private typealias Geometry = DropZonePreviewGeometry

/// Settings ▸ Drop Zone's right column: the real panel on a mini desktop,
/// following Appearance, Layout, Size, Position and Upload into as they
/// change: the zone it shows above it, its size and the state it shows
/// below. It never uploads, copies or touches the app's drop zone.
struct DropZonePreviewColumn: View {
  @ObservedObject var preferences: PreferencesStore
  var projects: [Project]
  var libraryName: String?
  /// Upload or Compress: which zone is drawn.
  @Binding var zone: DropZonePreviewZone
  @ObservedObject private var compress: LocalCompressPreferences
  @StateObject private var preview = DropZonePreviewController()
  @StateObject private var compressPreview: CompressZonePreviewController
  @Environment(\.colorScheme) private var windowScheme

  init(
    preferences: PreferencesStore, projects: [Project], libraryName: String?,
    zone: Binding<DropZonePreviewZone> = .constant(.upload)
  ) {
    self.preferences = preferences
    self.projects = projects
    self.libraryName = libraryName
    self._zone = zone
    self.compress = preferences.localCompress
    self._compressPreview = StateObject(
      wrappedValue: CompressZonePreviewController(preferences: preferences.localCompress))
  }

  private var projectSlug: String? {
    DropZonePreviewSamples.projectSlug(
      uploadInto: preferences.dropZoneUploadInto,
      currentProjectSlug: preferences.currentProjectSlug, projects: projects)
  }

  /// What the header can name: the projects' slugs and names.
  private var projectNames: [String] { projects.map { "\($0.slug)/\($0.name)" } }

  private var uploadPreviewSize: CGSize {
    Geometry.previewSize(
      stage: preview.stage,
      usesSeparateDraggingSize: preferences.dropZoneUsesSeparateDraggingSize,
      resultsSize: preferences.dropZoneSize,
      draggingSize: preferences.dropZoneDraggingSize)
  }

  private var compressPreviewSize: CGSize {
    Geometry.previewSize(
      stage: compressPreview.stage,
      usesSeparateDraggingSize: compress.usesSeparateDraggingSize,
      resultsSize: compress.size,
      draggingSize: compress.draggingSize)
  }

  /// The shown zone's active size.
  private var size: CGSize { zone == .upload ? uploadPreviewSize : compressPreviewSize }

  private var currentStage: DropZonePreviewStage {
    zone == .upload ? preview.stage : compressPreview.stage
  }

  private var usesSeparateDraggingSize: Bool {
    zone == .upload ? preferences.dropZoneUsesSeparateDraggingSize : compress.usesSeparateDraggingSize
  }

  /// The shown panel's Appearance; Auto is the settings window's own.
  private var scheme: ColorScheme {
    switch zone == .upload ? preferences.dropZoneAppearance : compress.appearance {
    case .light: .light
    case .dark: .dark
    case .system: windowScheme
    }
  }

  private var isEnabled: Bool {
    zone == .upload ? preferences.isDropZoneEnabled : compress.isEnabled
  }

  var body: some View {
    VStack(spacing: DesignMetrics.spacing.none) {
      zoneSwitch
        .padding(.leading, Metrics.previewZoneSwitchLeading)
        .frame(width: Geometry.desktop.width, alignment: .leading)
        .padding(.bottom, Metrics.previewZoneSwitchGap)
      DropZonePreviewDesktop(
        preview: preview, size: size,
        corner: zone == .upload ? preferences.dropZoneCorner : compress.corner,
        compress: zone == .compress ? compressPreview : nil
      )
      .environment(\.colorScheme, scheme)
      .overlay {
        RoundedRectangle(cornerRadius: Metrics.previewDesktopRadius, style: .continuous)
          .strokeBorder(
            DropZonePreviewPalette.rim(window: windowScheme), lineWidth: Metrics.previewDesktopRimWidth)
      }
      .shadow(
        color: .black.opacity(Metrics.previewDesktopShadowOpacity),
        radius: Metrics.previewDesktopShadowRadius, y: Metrics.previewDesktopShadowOffset)
      Text(
        Geometry.sizeLabel(
          for: size, stage: currentStage, usesSeparateDraggingSize: usesSeparateDraggingSize)
      )
      .pinaxSettingsPreviewLabel()
      .padding(.top, Metrics.previewLabelGap)
      stateSwitch
        .padding(.top, Metrics.previewSegmentGap)
    }
    .frame(width: Metrics.previewColumnWidth)
    // With the drop zone off, the preview greys and fades with the form.
    .saturation(isEnabled ? 1 : 0)
    .opacity(isEnabled ? 1 : Metrics.disabledOpacity)
    .disabled(!isEnabled)
    .onAppear {
      show(preview.stage)
      compressPreview.show(compressPreview.stage)
    }
    .onChange(of: projectSlug) { _, slug in
      preview.retarget(projects: projects, projectSlug: slug)
    }
    .onChange(of: projectNames) { _, _ in
      preview.retarget(projects: projects, projectSlug: projectSlug)
    }
    .onChange(of: libraryName, initial: true) { _, name in
      preview.model.libraryName = name
    }
    .onChange(of: preferences.dropZoneLayout, initial: true) { _, layout in
      preview.state.layout = layout
    }
    .onChange(of: preferences.dropZoneTransparency, initial: true) { _, transparency in
      preview.state.transparency = transparency
    }
    .onChange(of: uploadPreviewSize, initial: true) { _, size in
      preview.state.panelSize = size
    }
    .onChange(of: preferences.dropZoneUsesSeparateDraggingSize, initial: true) { _, uses in
      preview.setUsesSeparateDraggingSize(uses)
    }
    .onChange(of: compress.layout, initial: true) { _, layout in
      compressPreview.state.layout = layout
    }
    .onChange(of: compress.transparency, initial: true) { _, transparency in
      compressPreview.state.transparency = transparency
    }
    .onChange(of: compressPreviewSize, initial: true) { _, size in
      compressPreview.state.panelSize = size
    }
    .onChange(of: compress.usesSeparateDraggingSize, initial: true) { _, uses in
      compressPreview.setUsesSeparateDraggingSize(uses)
    }
  }

  /// Upload | Compress, the same choice as Look ▸ Zone.
  private var zoneSwitch: some View {
    PreviewSegments(
      segments: DropZonePreviewSwitches.zoneSegments,
      selected: DropZonePreviewZone.allCases.firstIndex(of: zone) ?? 0
    ) { index in
      zone = DropZonePreviewZone.allCases[index]
    }
    .fixedSize()
    .accessibilityLabel("Zone")
  }

  /// The zone's states; choosing one, the shown one included, shows it
  /// from the start.
  private var stateSwitch: some View {
    let stages = zone.stages
    return PreviewSegments(
      segments: DropZonePreviewSwitches.stateSegments(for: zone),
      selected: stages.firstIndex(of: stageBinding.wrappedValue) ?? 0
    ) { index in
      stageBinding.wrappedValue = stages[index]
    }
    .fixedSize()
    .accessibilityLabel("Preview")
  }

  /// Choosing a state shows it from the start; choosing the shown Results
  /// of the upload zone again plays a batch onto it.
  private var stageBinding: Binding<DropZonePreviewStage> {
    Binding(
      get: { zone == .upload ? preview.stage : compressPreview.stage },
      set: { stage in
        if zone == .upload {
          if Self.replays(choosing: stage, shown: preview.stage) {
            if preview.canReplay { preview.replay(projects: projects, projectSlug: projectSlug) }
          } else {
            show(stage)
          }
        } else {
          compressPreview.show(stage)
        }
      })
  }

  /// Results chosen while Results is shown replays; any other choice
  /// shows that state.
  static func replays(choosing stage: DropZonePreviewStage, shown: DropZonePreviewStage) -> Bool {
    stage == .results && shown == .results
  }

  private func show(_ stage: DropZonePreviewStage) {
    preview.show(stage, projects: projects, projectSlug: projectSlug)
  }
}

/// The mini desktop: a fixed wallpaper, a thin menu bar, and the real
/// panel at its corner, shrunk evenly when it does not fit.
struct DropZonePreviewDesktop: View {
  @ObservedObject var preview: DropZonePreviewController
  let size: CGSize
  let corner: DropZoneCorner
  /// Set, the compress zone is drawn instead.
  var compress: CompressZonePreviewController?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let scale = Geometry.scale(for: size)
    let frame = Geometry.panelFrame(for: size, corner: corner)
    ZStack(alignment: .topLeading) {
      DropZonePreviewWallpaper()
      menuBar
      panel(scale: scale, frame: frame)
        .offset(x: frame.minX, y: frame.minY)
      beside(scale: scale, frame: frame)
    }
    .frame(width: Geometry.desktop.width, height: Geometry.desktop.height, alignment: .topLeading)
    .clipShape(RoundedRectangle(cornerRadius: Metrics.previewDesktopRadius, style: .continuous))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Drop zone preview")
  }

  private var menuBar: some View {
    let palette = DropZonePreviewPalette.of(scheme)
    return HStack(spacing: Metrics.previewMenuBarSpacing) {
      Circle()
        .fill(palette.menuBarMark)
        .frame(width: Metrics.previewMenuBarDot, height: Metrics.previewMenuBarDot)
      ForEach(Array(Metrics.previewMenuBarLeadingMarks.enumerated()), id: \.offset) { _, width in
        mark(width, palette)
      }
      Spacer(minLength: 0)
      ForEach(Array(Metrics.previewMenuBarTrailingMarks.enumerated()), id: \.offset) { _, width in
        mark(width, palette)
      }
      Text(verbatim: "Fri 9:41")
        .font(.system(size: Metrics.previewMenuBarClockSize, weight: .semibold))
        .foregroundStyle(palette.menuBarClock)
    }
    .padding(.horizontal, Metrics.previewMenuBarInset)
    .frame(width: Geometry.desktop.width, height: Metrics.previewMenuBarHeight)
    .background(palette.menuBar)
    .accessibilityHidden(true)
  }

  private func mark(_ width: CGFloat, _ palette: DropZonePreviewPalette) -> some View {
    Capsule()
      .fill(palette.menuBarMark)
      .frame(width: width, height: Metrics.previewMenuBarMark)
  }

  /// The hover preview beside the panel, on the side facing the middle,
  /// shrunk with the panel.
  private func beside(scale: CGFloat, frame: CGRect) -> some View {
    let state = compress?.state ?? preview.state
    let side: HorizontalEdge = frame.midX > Geometry.desktop.width / 2 ? .leading : .trailing
    let box = DropZoneBesideView.size(panel: size)
    return DropZoneBesideView(hover: state.hover, side: side, panelSize: size)
      .scaleEffect(scale, anchor: .topLeading)
      .frame(width: box.width * scale, height: box.height * scale, alignment: .topLeading)
      .offset(
        x: side == .leading ? frame.minX - box.width * scale : frame.maxX,
        y: frame.minY - DesignMetrics.dropZone.besideMargin * scale)
  }

  /// The real panel at its own size, shrunk from its top-left corner.
  private func panel(scale: CGFloat, frame: CGRect) -> some View {
    let shape = RoundedRectangle(
      cornerRadius: DesignMetrics.dropZone.panelRadius * scale, style: .continuous)
    return Group {
      if let compress {
        CompressZoneView(model: compress.model, state: compress.state, isPreview: true)
      } else {
        DropZoneView(model: preview.model, state: preview.state, isPreview: true)
      }
    }
      .frame(width: size.width, height: size.height)
      .scaleEffect(scale, anchor: .topLeading)
      .frame(width: frame.width, height: frame.height, alignment: .topLeading)
      .background {
        // The app's panel gets its blur from the window behind it; here
        // the blur is the wallpaper under the panel, before macOS 26.
        if GlassSupport.panelUsesBehindWindowMaterial {
          DropZonePreviewWallpaper()
            .blur(radius: Metrics.previewFrostBlur, opaque: true)
            .offset(x: -frame.minX, y: -frame.minY)
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .clipShape(shape)
        }
      }
      .compositingGroup()
      .shadow(
        color: .black.opacity(Metrics.previewPanelShadowOpacity),
        radius: Metrics.previewPanelShadowRadius, y: Metrics.previewPanelShadowOffset)
  }
}

/// The fixed wallpaper: a 165° wash with a glow top right and one bottom
/// left, in the preview's appearance.
struct DropZonePreviewWallpaper: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let palette = DropZonePreviewPalette.of(scheme)
    let size = Geometry.desktop
    ZStack(alignment: .topLeading) {
      LinearGradient(
        colors: palette.wash, startPoint: UnitPoint(x: 0.37, y: 0),
        endPoint: UnitPoint(x: 0.63, y: 1))
      glow(palette.topGlow, center: CGPoint(x: 0.88, y: 0.06), radii: CGSize(width: 1.1, height: 0.7), reach: 0.62)
      glow(palette.bottomGlow, center: CGPoint(x: 0.08, y: 0.98), radii: CGSize(width: 0.95, height: 0.7), reach: 0.66)
    }
    .frame(width: size.width, height: size.height)
    .clipped()
  }

  /// An elliptical glow: `radii` as shares of the desktop, fading out by
  /// `reach` of them.
  private func glow(_ color: Color, center: CGPoint, radii: CGSize, reach: CGFloat) -> some View {
    let size = Geometry.desktop
    return EllipticalGradient(
      colors: [color, color.opacity(0)], center: .center, startRadiusFraction: 0,
      endRadiusFraction: reach
    )
    .frame(width: 2 * radii.width * size.width, height: 2 * radii.height * size.height)
    .position(x: center.x * size.width, y: center.y * size.height)
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .allowsHitTesting(false)
  }
}

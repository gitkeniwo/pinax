import AppKit
import CatalogCore
import Combine
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// The Settings scene. The panes act on `UserDefaults` through the preferences
/// store, on pure path computations, or — Projects — on `project` rows via
/// `CatalogConfiguration`, writing only when the user commits a change —
/// never as a side effect of being displayed.
///
/// A sidebar and the selected page, the page's name over
/// it; 780 wide, 960 on the two pages with a list column; the height the
/// user's, the page scrolling inside it.
///
/// Both columns run to the window's top edge under a transparent bar: the
/// sidebar's material behind the traffic lights, the
/// page's title band on the page's own ground with no line under it.
public struct PinaxSettingsView: View {
  @ObservedObject public var preferences: PreferencesStore
  /// Observed so the Projects pane appears once the catalog has opened; the
  /// model itself stays absent if `start()` failed, and the pane says so.
  @ObservedObject public var app: PinaxAppModel

  public init(preferences: PreferencesStore, app: PinaxAppModel) {
    self.preferences = preferences
    self.app = app
  }

  /// The sidebar's width, which the user drags at its edge; the page keeps
  /// its width and the window follows.
  @State private var sidebarWidth = Metrics.sidebarWidth
  @State private var dragStartWidth: CGFloat?

  public var body: some View {
    HStack(spacing: DesignMetrics.spacing.none) {
      SettingsSidebar(selection: $app.settingsTab, width: sidebarWidth)
        .overlay(alignment: .trailing) {
          Rectangle()
            .fill(PinaxPalette.Settings.columnDivider)
            .frame(width: Metrics.columnDividerWidth)
        }
        .overlay(alignment: .trailing) { sidebarEdge }
        // Above the page, so the edge's page-side half still takes the drag.
        .zIndex(1)
      ZStack(alignment: .top) {
        // The page runs up under a bar on its ground, its top safe area set
        // to the band's height here rather than taken from the window, so
        // its scroll view insets its content by the band whatever size the
        // window ends up. Drawn over it, the band hides what scrolls past
        // and keeps its clicks.
        // Only while the window is open: the scene keeps its closed
        // window, and the page with it (Drop Zone's live previews).
        ClosedWindowContent { page }
          .safeAreaPadding(.top, Metrics.titleBarHeight)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        Text(app.settingsTab.title)
          .pinaxSettingsPageTitle()
          .padding(.horizontal, Metrics.pageInset)
          .frame(maxWidth: .infinity, minHeight: Metrics.titleBarHeight, maxHeight: Metrics.titleBarHeight, alignment: .leading)
          .background(PinaxPalette.Settings.window)
          .contentShape(Rectangle())
          .zIndex(1)
      }
      .background(PinaxPalette.Settings.window)
    }
    .ignoresSafeArea(.container, edges: .top)
    .frame(width: Metrics.windowWidth(for: app.settingsTab, sidebar: sidebarWidth))
    .frame(minHeight: Metrics.minHeight, idealHeight: Metrics.idealHeight, maxHeight: .infinity)
    .background(SettingsWindowChrome { [devices = app.devices] in devices.close() })
    // On the window, not a page: a Scan Now from Backends asks here too, and
    // empty-scan confirmations from Projects or Maintenance's doctor check land here.
    .commandApprovalSheet(app.usageSync, presenter: .settings)
    .usageEmptyScanConfirmation(app.usageSync, presenter: .settings)
  }

  /// A strip astride the sidebar's edge that drags its width.
  private var sidebarEdge: some View {
    Color.clear
      .frame(width: Metrics.sidebarEdgeHitWidth)
      .contentShape(Rectangle())
      .offset(x: Metrics.sidebarEdgeHitWidth / 2)
      .onHover { inside in
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
      }
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { drag in
            let start = dragStartWidth ?? sidebarWidth
            dragStartWidth = start
            sidebarWidth = min(
              max(start + drag.translation.width, Metrics.sidebarMinWidth), Metrics.sidebarMaxWidth)
          }
          .onEnded { _ in dragStartWidth = nil })
  }

  /// The selected page only: the others are not built until chosen.
  @ViewBuilder private var page: some View {
    switch app.settingsTab {
    case .general: GeneralSettingsPane(preferences: preferences, catalogURL: app.catalogURL)
    case .appearance: AppearanceSettingsPane(preferences: preferences)
    case .dropZone:
      DropZoneSettingsPane(
        preferences: preferences, projects: app.projects, libraryName: app.panelLibraryName,
        requestedZone: app.dropZoneSettingsZone)
    case .compress:
      CompressSettingsPane(
        preferences: preferences.localCompress, showHistory: app.onShowCompressHistory)
    case .gallery: GallerySettingsPane(preferences: preferences)
    case .libraries: LibrariesSettingsPane(app: app)
    case .projects: ProjectsSettingsPane(app: app)
    case .backends: BackendsSettingsPane(app: app)
    case .devices: DevicesSettingsPane(app: app, model: app.devices)
    case .maintenance: MaintenanceSettingsPane(app: app)
    }
  }
}

/// The Settings scene's window: content under a transparent title bar with no
/// title and no line under it; an empty unified toolbar makes that bar the
/// title band's 52 pt, which seats the traffic lights where the design has
/// them. The scene gives no resize edge; this adds one — each page fixes the
/// width, so only the height drags.
struct SettingsWindowChrome: NSViewRepresentable {
  /// The window closed. A page cannot tell: it goes as well when another one
  /// is chosen.
  let onClose: @MainActor () -> Void

  func makeNSView(context: Context) -> NSView {
    let probe = ChromeProbe()
    probe.onClose = onClose
    return probe
  }
  func updateNSView(_ nsView: NSView, context: Context) {
    (nsView as? ChromeProbe)?.onClose = onClose
  }

  static let required: NSWindow.StyleMask = [.fullSizeContentView, .resizable]

  static func apply(to window: NSWindow) {
    if !window.styleMask.isSuperset(of: required) {
      window.styleMask.formUnion(required)
    }
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.titlebarSeparatorStyle = .none
    if window.toolbar == nil {
      window.toolbar = NSToolbar(identifier: "pinax.settings")
    }
    window.toolbar?.showsBaselineSeparator = false
    window.toolbarStyle = .unified
  }

  private final class ChromeProbe: NSView {
    var onClose: @MainActor () -> Void = {}
    private var observation: NSKeyValueObservation?
    private var closing: AnyCancellable?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observation = nil
      closing = nil
      guard let window else { return }
      closing = NotificationCenter.default
        .publisher(for: NSWindow.willCloseNotification, object: window)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.onClose() } }
      SettingsWindowChrome.apply(to: window)
      // Turning the page re-fits the window and may reset the mask; put
      // the full-size content and the resize edge back.
      observation = window.observe(\.styleMask) { window, _ in
        guard !window.styleMask.isSuperset(of: SettingsWindowChrome.required) else { return }
        MainActor.assumeIsolated { SettingsWindowChrome.apply(to: window) }
      }
    }
  }
}

/// The Settings window's pages, in sidebar order.
public enum SettingsTab: Hashable, Sendable {
  case general, appearance, dropZone, compress, gallery, libraries, projects, backends, devices,
    maintenance
}

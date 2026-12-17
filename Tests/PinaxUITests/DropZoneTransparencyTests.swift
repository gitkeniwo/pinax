import AppKit
import Foundation
import SwiftUI
@testable import PinaxUI
import Testing

/// Settings ▸ Drop Zone ▸ Look ▸ Transparency and Compact, and the list
/// running under the header and the bottom pills with its edge bands.
@MainActor
@Suite(.serialized) struct DropZoneTransparencyTests {
  private typealias M = DesignMetrics.dropZone

  // MARK: Transparency

  @Test("Transparency maps 0, 50 and 100 to the panel's and the cards' strength, straight between")
  func factors() {
    func close(_ a: (panel: Double, card: Double), _ b: (Double, Double)) -> Bool {
      abs(a.panel - b.0) < 1e-9 && abs(a.card - b.1) < 1e-9
    }
    #expect(close(DropZoneTransparency.factors(0), (1.7, 1.5)))
    #expect(close(DropZoneTransparency.factors(25), (1.35, 1.25)))
    #expect(close(DropZoneTransparency.factors(50), (1, 1)))
    #expect(close(DropZoneTransparency.factors(75), (0.6, 0.675)))
    #expect(close(DropZoneTransparency.factors(100), (0.2, 0.35)))
    #expect(DropZoneTransparency.clamped(37) == 35)
    #expect(DropZoneTransparency.clamped(-10) == 0)
    #expect(DropZoneTransparency.clamped(120) == 100)
  }

  @Test("At 50 the palette is the standard one; at 0 the card fill stops at 95 %; Reduce Transparency keeps 50")
  func palette() {
    func opacity(_ color: Color) -> Double {
      Double(color.resolve(in: EnvironmentValues()).opacity)
    }
    for base in [DropZonePalette.light, .dark] {
      let standard = base.glass(DropZoneGlass(transparency: 50, reduceTransparency: false))
      #expect(opacity(standard.panelTint) == opacity(base.panelTint))
      #expect(opacity(standard.cardFill) == opacity(base.cardFill))
      #expect(opacity(standard.cardHoverFill) == opacity(base.cardHoverFill))
      #expect(DropZoneGlass(transparency: 0, reduceTransparency: true) == .standard)
    }
    let solid = DropZonePalette.light.glass(DropZoneGlass(transparency: 0, reduceTransparency: false))
    #expect(abs(opacity(solid.panelTint) - 0.42 * 1.7) < 0.001)
    #expect(abs(opacity(solid.cardFill) - 0.95) < 0.001)
    #expect(opacity(solid.cardHoverFill) <= 1)
    let clear = DropZonePalette.dark.glass(DropZoneGlass(transparency: 100, reduceTransparency: false))
    #expect(abs(opacity(clear.panelTint) - 0.52 * 0.2) < 0.001)
    #expect(abs(opacity(clear.cardFill) - 0.10 * 0.35) < 0.001)
    // Text and the pills keep their strength.
    #expect(clear.primary == DropZonePalette.dark.primary)
    #expect(clear.pillFill == DropZonePalette.dark.pillFill)
  }

  @Test("Each zone keeps its own transparency, on 5 % steps, across a restart")
  func persists() throws {
    let suite = "dropzone-transparency-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = PreferencesStore(defaults: defaults)
    let compress = LocalCompressPreferences(defaults: defaults)
    #expect(store.dropZoneTransparency == 50)
    #expect(compress.transparency == 50)
    store.dropZoneTransparency = 20
    compress.transparency = 83
    #expect(compress.transparency == 85)
    #expect(PreferencesStore(defaults: defaults).dropZoneTransparency == 20)
    #expect(LocalCompressPreferences(defaults: defaults).transparency == 85)
  }

  @Test("The slider takes 0 to 100 in steps of 5")
  func slider() {
    let scale = SettingsTransparencySlider.scale
    #expect(SettingsCapsuleSlider.x(for: 0, in: scale) == 0)
    #expect(SettingsCapsuleSlider.x(for: 100, in: scale) == DesignMetrics.settings.qualityCapsuleWidth)
    for value in stride(from: 0, through: 100, by: 5) {
      #expect(SettingsCapsuleSlider.value(forX: SettingsCapsuleSlider.x(for: value, in: scale), in: scale) == value)
    }
    let x52 = SettingsCapsuleSlider.x(for: 52, in: scale)
    #expect(SettingsCapsuleSlider.value(forX: x52, in: scale) == 50)
    #expect(SettingsCapsuleSlider.value(forX: -10, in: scale) == 0)
  }

  // MARK: Layout

  @Test("Layout offers List, Compact and Shelf")
  func layouts() {
    #expect(DropZoneLayout.allCases.map(\.label) == ["List", "Compact", "Shelf"])
    #expect(DropZoneLayout(rawValue: "compact") == .compact)
  }

  // MARK: Edges

  @Test("The blur is full to the bar's centre line and gone by the line where the list begins")
  func sigma() {
    let edges = DropZoneEdgeBlur.Edges(
      topFull: M.edgeTopFull, topClear: M.edgeTopClear,
      bottomFull: M.edgeBottomFull, bottomClear: M.edgeBottomClear, blurs: true)
    let height: CGFloat = 420
    #expect(M.listTopMargin == 40 && M.listBarMargin == 40)
    #expect(M.edgeTopFull == 21 && M.edgeTopClear == 40)
    #expect(M.edgeBottomFull == 21 && M.edgeBottomClear == 40)
    for y: CGFloat in [0, 10, 21] {
      #expect(DropZoneEdgeBlur.sigma(at: y, edges: edges, height: height) == 8)
      #expect(DropZoneEdgeBlur.sigma(at: height - y, edges: edges, height: height) == 8)
    }
    for y: CGFloat in [40, 41, 200, height - 40] {
      #expect(DropZoneEdgeBlur.sigma(at: y, edges: edges, height: height) == 0)
    }
    let mid = DropZoneEdgeBlur.sigma(at: 30.5, edges: edges, height: height)
    #expect(abs(mid - 4) < 1e-9)
    let top = stride(from: 0, through: 40, by: 0.5).map {
      DropZoneEdgeBlur.sigma(at: CGFloat($0), edges: edges, height: height)
    }
    #expect(zip(top, top.dropFirst()).allSatisfy { $0 >= $1 })
    // A card resting at either end of the list does not reach a band.
    #expect(!edges.reaches(minY: 40, maxY: 120, height: height))
    #expect(!edges.reaches(minY: 300, maxY: height - 40, height: height))
    #expect(edges.reaches(minY: 39, maxY: 120, height: height))
    let none = DropZoneEdgeBlur.Edges(topFull: M.edgeTopFull, topClear: M.edgeTopClear)
    #expect(DropZoneEdgeBlur.sigma(at: height, edges: none, height: height) == 0)
    #expect(!none.reaches(minY: 300, maxY: height, height: height))
  }

  @Test("Under Review's two rows the blur is full to the upper row's centre line and gone by the bar's top")
  func reviewSigma() {
    let edges = DropZoneEdgeBlur.Edges(
      topFull: M.edgeTopFull, topClear: M.edgeTopClear,
      bottomFull: M.edgeReviewFull, bottomClear: M.edgeReviewClear, blurs: true)
    let height: CGFloat = 420
    #expect(M.reviewBarHeight == 66 && M.listReviewMargin == 72)
    #expect(M.edgeReviewFull == 53 && M.edgeReviewClear == 72)
    for inset: CGFloat in [0, 30, 53] {
      #expect(DropZoneEdgeBlur.sigma(at: height - inset, edges: edges, height: height) == 8)
    }
    #expect(DropZoneEdgeBlur.sigma(at: height - 72, edges: edges, height: height) == 0)
    #expect(!edges.reaches(minY: 300, maxY: height - 72, height: height))
    #expect(edges.reaches(minY: 300, maxY: height - 71, height: height))
  }

  @Test("The cards measure the bands from the panel's edges, not from inside the list's margins")
  func visibleFrame() async throws {
    let box = Frames()
    let part = DropZoneLayoutKey.Part(card: nil, role: .card)
    let height: CGFloat = 420
    let root = VStack(spacing: 0) {
      Color.clear.frame(height: M.listTopMargin)
      ScrollView {
        LazyVStack(spacing: 8) {
          Color.gray.frame(height: 80)
            .onGeometryChange(for: CGRect.self) { proxy in
              // x: unused; y: the card's top; height: the visible frame's.
              let frame = proxy.frame(in: DropZoneEdgeBlur.space)
              let bounds = proxy.bounds(of: DropZoneEdgeBlur.space) ?? .zero
              return CGRect(x: 0, y: frame.minY, width: 0, height: bounds.height)
            } action: { box.frames[part] = $0 }
          ForEach(0..<8) { _ in Color.gray.frame(height: 80) }
        }
      }
      .dropZoneUnderBars(bottom: .bar)
      // As in the compress zone: the content stops 8 pt above the bottom.
      .padding(.bottom, M.panelBottomInset)
    }
    .frame(width: 300, height: height)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: height), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: root)
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline, box.frames[part] == nil {
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    let first = try #require(box.frames[part])
    // At rest the first card starts where the list begins, in a visible
    // frame as tall as the panel, so nothing of it blurs.
    #expect(abs(first.minY - M.listTopMargin) < 0.5, "\(first)")
    #expect(abs(first.height - height) < 0.5, "\(first)")
  }

  @Test("In List and Compact the compress zone's first card sits just below the header")
  func underBars() async throws {
    for layout in [DropZoneLayout.list, .compact] {
      let frames = try await hostCompressZone(layout: layout)
      let cards = frames.filter { $0.key.role == .card }.values.sorted { $0.minY < $1.minY }
      let first = try #require(cards.first, "\(layout)")
      #expect(abs(first.minY - M.listTopMargin) < 0.5, "\(layout): \(first)")
      #expect(Set(cards.map { ($0.minX * 2).rounded() }).count == 1, "\(layout)")
    }
  }

  private let size = CGSize(width: 340, height: 420)

  private func hostCompressZone(layout: DropZoneLayout) async throws -> [DropZoneLayoutKey.Part: CGRect] {
    let suite = "dropzone-edges-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("dropzone-edges-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let preview = CompressZonePreviewController(
      preferences: LocalCompressPreferences(defaults: defaults), directory: directory)
    preview.show(.results)
    preview.state.layout = layout
    preview.state.panelSize = size
    let box = Frames()
    let root = CompressZoneView(model: preview.model, state: preview.state, isPreview: true)
      .frame(width: size.width, height: size.height)
      .onPreferenceChange(DropZoneLayoutKey.self) { frames in
        MainActor.assumeIsolated { box.frames = frames }
      }
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: root)
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline, !box.frames.contains(where: { $0.key.role == .card }) {
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    try? await Task.sleep(nanoseconds: 300_000_000)
    return box.frames
  }
}

@MainActor
private final class Frames {
  var frames: [DropZoneLayoutKey.Part: CGRect] = [:]
}

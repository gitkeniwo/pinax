import AppKit
import CatalogCore
import Foundation
import SwiftUI
@testable import PinaxUI
import Testing

/// Renders the real panels, posed in set states, to 2x PNGs for a side by
/// side look against their designs. Runs only with `PINAX_CAPTURE_DIR`
/// set, and writes there.
@MainActor
@Suite(.serialized) struct DropZoneCaptureTests {
  static let directory = ProcessInfo.processInfo.environment["PINAX_CAPTURE_DIR"]

  @Test(
    "Captures the drop zone in its posed states",
    .enabled(if: directory != nil, "set PINAX_CAPTURE_DIR to capture"))
  func capture() async throws {
    let out = URL(fileURLWithPath: try #require(Self.directory), isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let wide = CGSize(width: 345, height: 480)
    let narrow = CGSize(width: 280, height: 480)
    let shots: [(String, CGSize, ColorScheme, DropZonePose?)] = [
      ("1-compress-light-rest", wide, .light, nil),
      (
        "2-compress-light-card2-finder-help", wide, .light,
        DropZonePose(card: "IMG_2817.jpg", symbol: "folder", help: "Show in Finder")
      ),
      (
        "3-compress-light-card3-format-open", wide, .light,
        DropZonePose(card: "scan-0412.jpg", format: "scan-0412.jpg")
      ),
      (
        "4-compress-light-280-narrow-fulltext", narrow, .light,
        DropZonePose(card: "hero-sunset.jpg", fullText: true)
      ),
      ("5-compress-dark-card2", wide, .dark, DropZonePose(card: "IMG_2817.jpg")),
      (
        "6-compress-light-settings-help-clear-all", wide, .light,
        DropZonePose(symbol: "gearshape", help: "Settings", bar: true)
      ),
    ]
    for (name, size, scheme, pose) in shots {
      let (preview, _) = try makeCompress()
      preview.state.panelSize = size
      try await render(
        CompressZoneView(model: preview.model, state: preview.state, isPreview: true),
        size: size, scheme: scheme, pose: pose, to: out.appendingPathComponent(name + ".png"))
    }
    // The upload zone's Results samples, the first card hovered.
    let upload = DropZonePreviewController(directory: Self.samples)
    upload.show(.results, projects: [], projectSlug: nil)
    upload.state.panelSize = wide
    let first = try #require(upload.model.cards.first?.filename)
    try await render(
      DropZoneView(model: upload.model, state: upload.state, isPreview: true),
      size: wide, scheme: .light, pose: DropZonePose(card: first),
      to: out.appendingPathComponent("7-upload-light-card1.png"))
  }

  // MARK: Rendering

  private static let samples = FileManager.default.temporaryDirectory
    .appendingPathComponent("PinaxDropZoneCapture-\(UUID().uuidString)", isDirectory: true)

  /// The panel on a wash like the designs' desk, with a margin round it.
  private func render(
    _ panel: some View, size: CGSize, scheme: ColorScheme, pose: DropZonePose?, to url: URL
  ) async throws {
    let margin: CGFloat = 40
    let shape = RoundedRectangle(cornerRadius: DesignMetrics.dropZone.panelRadius, style: .continuous)
    let root = ZStack {
      Desk(dark: scheme == .dark)
      panel
        .environment(\.dropZonePose, pose)
        .frame(width: size.width, height: size.height)
        .background(Desk(dark: scheme == .dark).blur(radius: 20, opaque: true).clipShape(shape))
        .clipShape(shape)
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
    }
    .frame(width: size.width + margin * 2, height: size.height + margin * 2)
    .environment(\.colorScheme, scheme)

    let host = NSHostingView(rootView: root)
    host.frame = NSRect(x: 0, y: 0, width: size.width + margin * 2, height: size.height + margin * 2)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    window.contentView = host
    // Layout, then the measured passes (cut-off lines, help placement).
    for _ in 0..<6 {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(120))
    }
    let bounds = host.bounds
    let rep = try #require(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = bounds.size
    host.cacheDisplay(in: bounds, to: rep)
    let data = try #require(rep.representation(using: .png, properties: [:]))
    try data.write(to: url)
    window.contentView = nil
  }

  /// A wash in the designs' desk colours: blue at the top right, pink at
  /// the bottom left.
  private struct Desk: View {
    let dark: Bool

    var body: some View {
      ZStack {
        LinearGradient(
          colors: dark
            ? [Color(hex: 0x1A2133), Color(hex: 0x2A2140), Color(hex: 0x35212C)]
            : [Color(hex: 0xCFE0F6), Color(hex: 0xE5D8F0), Color(hex: 0xF7D9C5)],
          startPoint: .topLeading, endPoint: .bottomTrailing)
        RadialGradient(
          colors: [dark ? Color(hex: 0x3F62A3) : Color(hex: 0x8DB6EE), .clear],
          center: UnitPoint(x: 0.82, y: 0.12), startRadius: 0, endRadius: 360)
        RadialGradient(
          colors: [dark ? Color(hex: 0x7D3A63) : Color(hex: 0xF0A9BB), .clear],
          center: UnitPoint(x: 0.12, y: 0.92), startRadius: 0, endRadius: 360)
      }
    }
  }

  // MARK: Samples

  /// The compress zone with the designs' five cards: a PNG saved as a JPEG
  /// beside it, a JPEG replaced in place, a TIFF saved as a JPEG, one
  /// already compressed and one more so the list scrolls.
  private func makeCompress() throws -> (CompressZonePreviewController, UserDefaults) {
    let suite = "dropzone-capture-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let preview = CompressZonePreviewController(
      preferences: LocalCompressPreferences(defaults: defaults), directory: Self.samples)
    preview.show(.empty)
    let pictures = DropZonePreviewSamples.pictures(in: Self.samples)
    typealias Picture = DropZonePreviewSamples.Picture
    func card(
      _ name: String, _ picture: Picture, _ ext: String, _ outcome: LocalCompressResult.Outcome,
      before: Int, after: Int? = nil, size: (Int, Int), outputExt: String? = nil,
      replaced: Bool = false
    ) -> CompressZoneModel.Card {
      let source = Self.samples.appendingPathComponent(name).appendingPathExtension(ext)
      let output =
        outputExt.map { Self.samples.appendingPathComponent(name).appendingPathExtension($0) }
        ?? (after == nil ? nil : source)
      let pixels = LocalPixelSize(width: size.0, height: size.1)
      func mime(_ ext: String) -> String {
        ext == "png" ? "image/png" : ext == "tiff" ? "image/tiff" : "image/jpeg"
      }
      let result = LocalCompressResult(
        source: source, outcome: outcome, output: output, sourceBytes: before, outputBytes: after,
        sourceSize: pixels, outputSize: after == nil ? nil : pixels,
        sourceFormat: mime(ext), outputFormat: mime(outputExt ?? ext), replacedOriginal: replaced,
        backup: after == nil ? nil : LocalBackupRef(runID: "20261211-093828-a1b2", index: 0))
      return CompressZoneModel.Card(
        original: source, phase: .done(result), thumbnail: pictures.images[picture],
        originalBytes: before, result: result)
    }
    preview.model.seedPreview(
      cards: [
        card(
          "hero-sunset", .sunset, "png", .compressed, before: 1_400_000, after: 250_000,
          size: (1920, 960), outputExt: "jpg"),
        card(
          "IMG_2817", .forest, "jpg", .compressed, before: 4_600_000, after: 1_100_000,
          size: (6000, 4000), replaced: true),
        card(
          "scan-0412", .cover, "tiff", .compressed, before: 6_500_000, after: 345_000,
          size: (1080, 1996), outputExt: "jpg"),
        card(
          "pier-dawn", .pier, "jpg", .skipped(.alreadyCompressed), before: 342_000,
          size: (2048, 1365)),
        card(
          "screenshot-2026-12-11-at-22-19-04", .screenshot, "png", .compressed,
          before: 2_200_000, after: 874_000, size: (1512, 982)),
      ],
      draggedFileURLs: [])
    return (preview, defaults)
  }
}

extension Color {
  fileprivate init(hex: Int) {
    self.init(
      red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
      blue: Double(hex & 0xFF) / 255)
  }
}

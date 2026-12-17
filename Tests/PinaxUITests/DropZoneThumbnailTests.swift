import AppKit
import SwiftUI
@testable import PinaxUI
import Testing

/// A card's picture and its status ring under the edge blur. A command-line
/// build has no compiled shader, so the blur never wraps a card here;
/// `drawingGroup()` stands in for it: like a layer effect, it never makes
/// an AppKit view inside it, and SwiftUI draws a yellow placeholder there.
@MainActor
@Suite(.serialized) struct DropZoneThumbnailTests {
  @Test("A card without a thumbnail shows a blank tile, never a symbol")
  func blankWithoutThumbnail() throws {
    #expect(DropZoneThumbnailImage.face(nil) == .blank)
    let context = try #require(
      CGContext(
        data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    #expect(DropZoneThumbnailImage.face(image) == .picture(image))
  }

  @Test("The blank tile is grey: light in light, dark in dark")
  func blankIsNeutral() {
    let environment = EnvironmentValues()
    let light = DropZoneThumbnailImage.blank(.light).resolve(in: environment)
    let dark = DropZoneThumbnailImage.blank(.dark).resolve(in: environment)
    for color in [light, dark] {
      #expect(color.red == color.green && color.green == color.blue)
      #expect(color.opacity == 1)
    }
    #expect(light.red > 0.8)
    #expect(dark.red < 0.3)
  }

  @Test("A lifted compressing ring is drawn even when its card is flattened")
  func liftedRingSurvivesFlattening() async {
    let card = CompressZoneModel.Card(
      original: URL(fileURLWithPath: "/pinax-thumb/c.png"), phase: .compressing,
      originalBytes: 1000)
    let lifted = host(FlattenedThumbnail(card: card).dropZoneStatusRings())
    let inline = host(FlattenedThumbnail(card: card))
    defer {
      lifted.window?.orderOut(nil)
      inline.window?.orderOut(nil)
    }
    await settle()
    #expect(ringViews(in: lifted).count == 1)
    // Without the lift the ring is inside the flattened card and never made.
    #expect(ringViews(in: inline).isEmpty)
  }

  private func host<Content: View>(_ view: Content) -> NSView {
    let host = NSHostingView(rootView: view)
    let window = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 120, height: 120),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    window.contentView = host
    window.orderFrontRegardless()
    return host
  }

  private func settle() async {
    for _ in 0..<10 {
      pumpRunLoop(until: Date().addingTimeInterval(0.02))
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  nonisolated private func pumpRunLoop(until date: Date) {
    RunLoop.main.run(until: date)
  }

  private func ringViews(in root: NSView) -> [StatusRingNSView] {
    var found: [StatusRingNSView] = root is StatusRingNSView ? [root as! StatusRingNSView] : []
    for child in root.subviews { found += ringViews(in: child) }
    return found
  }
}

private struct FlattenedThumbnail: View {
  let card: CompressZoneModel.Card

  var body: some View {
    CompressStatusThumbnail(
      card: card, kind: .compressing, width: 54, height: 54, radius: 9, knob: 20,
      reducesMotion: true
    )
    .padding(24)
    .drawingGroup()
  }
}

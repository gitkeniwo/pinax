import AppKit
import Foundation
import SwiftUI
@testable import PinaxUI
import Testing

/// The zones' tablets, their drag art, and the Settings preview's two
/// switches. Geometry is read from the shapes' paths; nothing is clicked.
@MainActor
struct DropZoneTabletTests {
  private typealias M = DesignMetrics.dropZone

  private func hex(_ color: Color, _ scheme: ColorScheme) -> String {
    var environment = EnvironmentValues()
    environment.colorScheme = scheme
    let resolved = color.resolve(in: environment)
    let channel = { (value: Float) in Int((value * 255).rounded()) }
    return String(
      format: "#%02X%02X%02X", channel(resolved.red), channel(resolved.green), channel(resolved.blue))
  }

  @Test("The zones differ from each other, and light from dark")
  func zoneTones() {
    let light = DropZonePalette.light, dark = DropZonePalette.dark
    #expect(hex(light.upload.zone, .light) != hex(light.compress.zone, .light))
    #expect(hex(dark.upload.zone, .dark) != hex(dark.compress.zone, .dark))
    #expect(hex(light.upload.zone, .light) != hex(dark.upload.zone, .dark))
    #expect(hex(light.compress.zone, .light) != hex(dark.compress.zone, .dark))
  }

  @Test("Empty: a 92 × 92 tablet, both signs centred on the face's middle; under a drag 92 × 180")
  func tabletSizesAndSigns() {
    #expect(ZoneTablet.height(at: 0) == 92)
    #expect(ZoneTablet.height(at: 1) == 180)
    let square = CGRect(x: 0, y: 0, width: 92, height: 92)
    let middle = 52 * 0.92
    for kind in DropZoneKind.allCases {
      let sign = ZoneSign(kind: kind, height: 0).path(in: square).boundingRect
      #expect(abs(sign.midY - middle) < 0.6, "\(kind): \(sign)")
      #expect(abs(sign.midX - 46 * 0.92) < 0.6, "\(kind): \(sign)")
    }
    let outline = ZoneTabletOutline(height: 0).path(in: square).boundingRect
    #expect(square.insetBy(dx: -0.01, dy: -0.01).contains(outline))
    // Tall: the outline fills the tall box; ˅ near the top, ˄ near the bottom.
    let tall = CGRect(x: 0, y: 0, width: 92, height: 180)
    let tallOutline = ZoneTabletOutline(height: 1).path(in: tall).boundingRect
    #expect(tallOutline.maxY > 170 && tallOutline.minY < 10)
    let cp = ZoneSign(kind: .compress, height: 1).path(in: tall).boundingRect
    #expect(cp.minY < 22 && cp.maxY > 160, "\(cp)")
  }

  @Test("Compress's photos sit centred between the tips of ˅ and ˄; upload's start below ● ^^")
  func dragLayout() {
    let scale = M.tabletTallHeight / M.tabletTallUnits
    let tipsMiddle = (ZoneSign.compressTips.top + ZoneSign.compressTips.bottom) / 2 * scale
    // The photos (badge excluded) run 53.7 pt either side of their middle.
    #expect(abs(ZoneDragArt.stackTop(.compress) + 53.7 - tipsMiddle) < 0.5)
    let tall = CGRect(x: 0, y: 0, width: 92, height: 180)
    let upSign = ZoneSign(kind: .upload, height: 1).path(in: tall).boundingRect
    #expect(upSign.maxY < ZoneDragArt.stackTop(.upload), "\(upSign)")
  }

  @Test("Under 290 pt of content the drag art is drawn at 85 %; from 290 at full size")
  func smallPanel() {
    #expect(ZoneDragArt.scale(forContentHeight: 258) == 0.85)
    #expect(ZoneDragArt.scale(forContentHeight: 289.5) == 0.85)
    #expect(ZoneDragArt.scale(forContentHeight: 290) == 1)
    #expect(ZoneDragArt.scale(forContentHeight: 330) == 1)
  }

  @Test("The drop is one move; Reduce Motion has none")
  func motion() {
    #expect(DropZonePanelMotion.tabletDrop(reducesMotion: false) != nil)
    #expect(DropZonePanelMotion.tabletDrop(reducesMotion: true) == nil)
  }

  @Test("Zone switch has coloured glyphs; states have ↻ on Results only")
  func previewSwitches() throws {
    let zones = DropZonePreviewSwitches.zoneSegments
    for segment in zones {
      let image = try #require(segment.image)
      #expect(!image.isTemplate)
    }
    let upload = DropZonePreviewSwitches.stateSegments(for: .upload)
    #expect(upload.map { $0.image != nil } == [false, false, false, true])
    let compress = DropZonePreviewSwitches.stateSegments(for: .compress)
    #expect(compress.last?.image != nil)
  }

  @Test("Choosing the shown Results again replays; any other choice shows that state")
  func replayRule() throws {
    #expect(DropZonePreviewColumn.replays(choosing: .results, shown: .results))
    #expect(!DropZonePreviewColumn.replays(choosing: .results, shown: .empty))
    #expect(!DropZonePreviewColumn.replays(choosing: .empty, shown: .empty))
  }
}

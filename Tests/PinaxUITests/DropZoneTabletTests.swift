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

  @Test("Each zone's colour, glaze and side facet, light and dark; the signs are ivory")
  func zoneTones() {
    let light = DropZonePalette.light, dark = DropZonePalette.dark
    #expect(hex(light.upload.zone, .light) == "#3D7C80")
    #expect(hex(dark.upload.zone, .dark) == "#7DB8BA")
    #expect(hex(light.compress.zone, .light) == "#B04A2C")
    #expect(hex(dark.compress.zone, .dark) == "#E08C66")
    #expect(hex(light.upload.zoneDeep, .light) == "#2A5D60")
    #expect(hex(dark.compress.zoneDeep, .dark) == "#72341E")
    #expect(hex(light.compress.glazeTop, .light) == "#D47C50")
    #expect(hex(dark.upload.glazeBottom, .dark) == "#326769")
    #expect(hex(light.tabletSign, .light) == "#F6EFE2")
    #expect(light.tone(.compress).zone == light.compress.zone)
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

  @Test("The drop is one 0.2 s move; Reduce Motion has none")
  func motion() {
    #expect(DropZonePanelMotion.tabletDropDuration == 0.2)
    #expect(DropZonePanelMotion.tabletDrop(reducesMotion: false) != nil)
    #expect(DropZonePanelMotion.tabletDrop(reducesMotion: true) == nil)
  }

  @Test("Both zones draw the tablet; the box drawing is gone")
  func boxDrawingGone() throws {
    for file in ["DropZone/DropZoneEmpty.swift", "DropZone/CompressZoneView.swift"] {
      let source = try String(contentsOf: DropZoneLookTests.source(file), encoding: .utf8)
      #expect(!source.contains("DropBoxIllustration"), "\(file)")
      #expect(source.contains("ZoneTablet(kind:"), "\(file)")
    }
  }

  @Test("Zone switch: Upload | Compress with coloured glyphs; states with ↻ on Results only")
  func previewSwitches() throws {
    let zones = DropZonePreviewSwitches.zoneSegments
    #expect(zones.map(\.label) == ["Upload", "Compress"])
    for segment in zones {
      let image = try #require(segment.image)
      #expect(!image.isTemplate)
    }
    let upload = DropZonePreviewSwitches.stateSegments(for: .upload)
    #expect(upload.map(\.label) == ["Empty", "Dragging", "Review", "Results"])
    #expect(upload.map { $0.image != nil } == [false, false, false, true])
    let compress = DropZonePreviewSwitches.stateSegments(for: .compress)
    #expect(compress.map(\.label) == ["Empty", "Dragging", "Results"])
    #expect(compress.last?.image != nil)
  }

  @Test("Choosing the shown Results again replays; any other choice shows that state")
  func replayRule() throws {
    #expect(DropZonePreviewColumn.replays(choosing: .results, shown: .results))
    #expect(!DropZonePreviewColumn.replays(choosing: .results, shown: .empty))
    #expect(!DropZonePreviewColumn.replays(choosing: .empty, shown: .empty))
    let source = try String(
      contentsOf: DropZoneLookTests.source("Settings/DropZonePreviewColumn.swift"), encoding: .utf8)
    #expect(!source.contains("Preview only"))
    #expect(!source.contains("DropZoneReplayButton"))
  }
}

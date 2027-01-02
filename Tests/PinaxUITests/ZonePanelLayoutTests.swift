import CoreGraphics
@testable import PinaxUI
import Testing

/// How the zone panels lay themselves out as they get small.
@MainActor
@Suite struct ZonePanelLayoutTests {
  private func layout(_ width: CGFloat, _ height: CGFloat) -> ZonePanelLayout {
    ZonePanelLayout(size: CGSize(width: width, height: height))
  }

  @Test("A panel at least 260 on both sides is the regular one")
  func regular() {
    for panel in [layout(260, 260), layout(340, 420), layout(560, 800)] {
      #expect(!panel.collapsesHeader && !panel.isNarrow && !panel.isSmall)
      #expect(panel.bracketLength == 30 && panel.bracketRadius == 14 && panel.bracketInset == 6)
      #expect(panel.illustrationGap == 14)
      #expect(panel.tabletSide == 92)
    }
  }

  @Test("The header, title and brackets each have their own threshold")
  func thresholds() {
    #expect(layout(259, 300).collapsesHeader)
    #expect(!layout(259, 300).isSmall)
    #expect(layout(240, 300).collapsesHeader && !layout(240, 300).isNarrow)
    #expect(layout(239, 420).isNarrow && layout(239, 420).isSmall)
    let short = layout(320, 259)
    #expect(short.isSmall && !short.collapsesHeader && !short.isNarrow)
    #expect(short.bracketLength == 16 && short.bracketRadius == 10 && short.bracketInset == 2)
    #expect(short.illustrationGap == 10)
  }

  @Test("The empty tablet follows the height between 48 and 92")
  func tablet() {
    #expect(layout(200, 180).tabletSide == 48)
    #expect(layout(200, 200).tabletSide == 68)
    #expect(layout(240, 224).tabletSide == 92)
  }

  @Test("A small panel's drag art fits above its words, at most 0.9")
  func dragArt() {
    let smallest = layout(200, 180)
    #expect(abs(smallest.smallDragScale(forContentHeight: 164) - 97.0 / 180) < 0.001)
    #expect(layout(200, 420).smallDragScale(forContentHeight: 404) == 0.9)
    #expect(smallest.smallDragScale(forContentHeight: 40) == 0)
  }
}

import CoreGraphics
import Testing

@testable import PinaxUI

@Suite struct WeightedRowTests {
  private func widths(in width: CGFloat, ideals: [CGFloat]) -> [CGFloat]? {
    WeightedRow.widths(in: width, spacing: 6, ideals: ideals, weights: [1, 1.5, 1])
  }

  @Test("The width is shared by weight")
  func sharesByWeight() {
    #expect(widths(in: 362, ideals: [60, 100, 60]) == [100, 150, 100])
  }

  @Test("Content wider than its share keeps its own width; the others share the rest")
  func contentWins() {
    #expect(widths(in: 262, ideals: [60, 120, 50]) == [65, 120, 65])
    // Pinning the middle one leaves the first short in turn.
    #expect(widths(in: 262, ideals: [68, 130, 40]) == [68, 130, 52])
  }

  @Test("A row too narrow for its content does not stay on one line")
  func tooNarrow() {
    #expect(widths(in: 262, ideals: [80, 90, 80]) == [80, 90, 80])
    #expect(widths(in: 261, ideals: [80, 90, 80]) == nil)
  }
}

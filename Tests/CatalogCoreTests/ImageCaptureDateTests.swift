import Foundation
import Testing

@testable import CatalogCore

@Suite struct ImageCaptureDateTests {
  @Test("The date taken honours its offset and fraction, and falls back to the zone given")
  func parsing() throws {
    let utc = try #require(TimeZone(secondsFromGMT: 0))
    func seconds(_ text: String?, _ fraction: String? = nil, _ offset: String? = nil) -> Double? {
      ImageCaptureDate.date(text, fraction: fraction, offset: offset, timeZone: utc)?
        .timeIntervalSince1970
    }
    let base = 1_787_407_509.0  // 2026-08-22 14:05:09 UTC
    #expect(seconds("2026:08:22 14:05:09") == base)
    #expect(seconds("2026:08:22 14:05:09", "250", "+08:00") == base - 8 * 3600 + 0.25)
    #expect(seconds("2026:08:22 14:05:09", "5", "-03:30") == base + 3.5 * 3600 + 0.5)
    #expect(seconds("2026:08:22 14:05:09", "  ", "Z") == base)
    #expect(seconds("0000:00:00 00:00:00") == nil)
    #expect(seconds("    :  :     :  :  ") == nil)
    #expect(seconds(nil) == nil)
  }
}

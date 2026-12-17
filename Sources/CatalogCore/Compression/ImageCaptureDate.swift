import Foundation
import ImageIO

/// When a photo was taken, from its EXIF data.
public enum ImageCaptureDate {
  public static func read(_ url: URL) -> Date? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    return CGImageSourceCreateWithURL(url as CFURL, options).flatMap(read)
  }

  public static func read(_ data: Data) -> Date? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    return CGImageSourceCreateWithData(data as CFData, options).flatMap(read)
  }

  private static func read(_ source: CGImageSource) -> Date? {
    guard
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
    else { return nil }
    func text(_ key: CFString) -> String? { exif[key] as? String }
    return date(
      text(kCGImagePropertyExifDateTimeOriginal),
      fraction: text(kCGImagePropertyExifSubsecTimeOriginal),
      offset: text(kCGImagePropertyExifOffsetTimeOriginal))
      ?? date(
        text(kCGImagePropertyExifDateTimeDigitized),
        fraction: text(kCGImagePropertyExifSubsecTimeDigitized),
        offset: text(kCGImagePropertyExifOffsetTimeDigitized))
  }

  /// `2026:08:22 14:05:09` with `123` and `+08:00`. Without an offset the
  /// time is read in `timeZone`.
  static func date(
    _ text: String?, fraction: String?, offset: String?, timeZone: TimeZone = .current
  ) -> Date? {
    guard let text else { return nil }
    let parts = text.split(whereSeparator: { ": ".contains($0) }).compactMap { Int($0) }
    guard parts.count == 6, parts[0] > 0, (1...12).contains(parts[1]), (1...31).contains(parts[2])
    else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = offset.flatMap(zone) ?? timeZone
    let components = DateComponents(
      year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4],
      second: parts[5])
    let digits = (fraction ?? "").trimmingCharacters(in: .whitespaces)
    let seconds = digits.allSatisfy(\.isNumber) ? Double("0.\(digits)0") ?? 0 : 0
    return calendar.date(from: components)?.addingTimeInterval(seconds)
  }

  /// `+08:00`, `-03:30` or `Z`.
  private static func zone(_ text: String) -> TimeZone? {
    let text = text.trimmingCharacters(in: .whitespaces)
    if text == "Z" { return TimeZone(secondsFromGMT: 0) }
    let parts = text.dropFirst().split(separator: ":").compactMap { Int($0) }
    guard let sign = text.first, sign == "+" || sign == "-", parts.count == 2 else { return nil }
    return TimeZone(secondsFromGMT: (sign == "-" ? -1 : 1) * (parts[0] * 3600 + parts[1] * 60))
  }
}

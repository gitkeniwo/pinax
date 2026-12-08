import Foundation
import UniformTypeIdentifiers

/// Every string a view shows a number or a date as comes from here. Pure
/// functions, no state, so each one is directly testable.
public enum PinaxFormat {
  /// How much of a timestamp to show.
  public enum DateStyle {
    /// "Mar 3, 2026"
    case day
    /// "Mar 3, 2026, 14:05"
    case dayTime
    /// "March 2026"
    case month
  }

  private enum ThreadKey {
    static let internetDate = "PinaxUI.PinaxFormat.internetDate"
    static let internetDateFraction = "PinaxUI.PinaxFormat.internetDateFraction"
    static let rfc1123 = "PinaxUI.PinaxFormat.rfc1123"
    static let gregorianCalendar = "PinaxUI.PinaxFormat.gregorianCalendar"
    static let relativeFormatters = "PinaxUI.PinaxFormat.relativeFormatters"
    static let dateMemo = "PinaxUI.PinaxFormat.dateMemo"
    static let monthTitleMemo = "PinaxUI.PinaxFormat.monthTitleMemo"
  }

  private final class ThreadBox<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
  }

  private struct DateMemoKey: Hashable {
    let iso: String
    let style: DateStyle
    let localeIdentifier: String
    let timeZoneIdentifier: String
    let timeZoneOffset: Int
  }

  private struct MonthMemoKey: Hashable {
    let yyyyMM: String
    let localeIdentifier: String
    let timeZoneIdentifier: String
  }

  private static func threadCached<T: AnyObject>(key: String, make: () -> T) -> T {
    let dictionary = Thread.current.threadDictionary
    if let existing = dictionary[key] as? T {
      return existing
    }
    let created = make()
    dictionary[key] = created
    return created
  }

  private static var internetDate: ISO8601DateFormatter {
    threadCached(key: ThreadKey.internetDate) {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime]
      return formatter
    }
  }

  private static var internetDateWithFraction: ISO8601DateFormatter {
    threadCached(key: ThreadKey.internetDateFraction) {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      return formatter
    }
  }

  /// Formats a stored ISO 8601 timestamp for display.
  ///
  /// Anything that does not parse comes back unchanged: a row showing a
  /// strange timestamp is a smaller failure than a row showing nothing.
  ///
  /// Each style is one `.dateTime` call, so the locale picks the field order
  /// and the separators. `locale` exists for the tests; call sites omit it.
  public static func date(_ iso: String, style: DateStyle, locale: Locale = .current) -> String {
    let tz = TimeZone.current
    let cache = threadCached(key: ThreadKey.dateMemo) { ThreadBox([DateMemoKey: String]()) }
    let key = DateMemoKey(
      iso: iso,
      style: style,
      localeIdentifier: locale.identifier,
      timeZoneIdentifier: tz.identifier,
      timeZoneOffset: tz.secondsFromGMT()
    )
    if let cached = cache.value[key] {
      return cached
    }
    guard let parsed = parseISO8601(iso) else { return iso }
    let formatted: String
    switch style {
    case .day:
      formatted = parsed.formatted(.dateTime.locale(locale).month(.abbreviated).day().year())
    case .dayTime:
      // `.minute()` is the shortest form: paired with an explicit hour width
      // it wrote 14:05 as "14:5". `.minute(.twoDigits)` asks for the two
      // digits rather than inheriting them from the locale's own pattern.
      // `.hour()` keeps the AM/PM marker, without which 15:05 and 03:05 look
      // the same on a twelve-hour clock.
      formatted = parsed.formatted(
        .dateTime.locale(locale).month(.abbreviated).day().year().hour().minute(.twoDigits))
    case .month:
      formatted = parsed.formatted(.dateTime.locale(locale).month(.wide).year())
    }
    if cache.value.count >= 2048 {
      cache.value.removeAll(keepingCapacity: true)
    }
    cache.value[key] = formatted
    return formatted
  }

  /// "2 days ago", from a stored ISO 8601 time; the string as stored when
  /// it does not parse.
  public static func relativeDate(_ iso: String, now: Date = Date(), locale: Locale = .current)
    -> String
  {
    guard let date = parseISO8601(iso) else { return iso }
    let formatters = threadCached(key: ThreadKey.relativeFormatters) {
      ThreadBox([String: RelativeDateTimeFormatter]())
    }
    let formatter: RelativeDateTimeFormatter
    if let existing = formatters.value[locale.identifier] {
      formatter = existing
    } else {
      let created = RelativeDateTimeFormatter()
      created.locale = locale
      created.unitsStyle = .full
      if formatters.value.count >= 16 {
        formatters.value.removeAll(keepingCapacity: true)
      }
      formatters.value[locale.identifier] = created
      formatter = created
    }
    return formatter.localizedString(for: date, relativeTo: now)
  }

  /// "22:04" today, "yesterday", otherwise "3 Dec" (with the year when it is
  /// not this one).
  public static func checkedLabel(
    _ date: Date,
    now: Date = Date(),
    locale: Locale = .current,
    calendar: Calendar = .current
  ) -> String {
    if calendar.isDate(date, inSameDayAs: now) {
      var style = Date.FormatStyle.dateTime.locale(locale).hour().minute(.twoDigits)
      style.calendar = calendar
      style.timeZone = calendar.timeZone
      return date.formatted(style)
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      return "yesterday"
    }
    var style = Date.FormatStyle.dateTime.locale(locale).day().month(.abbreviated)
    if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
    style.calendar = calendar
    style.timeZone = calendar.timeZone
    return date.formatted(style)
  }

  /// "today at 21:10", "yesterday at 9:05", or "23 Sep 2024 at 0:45".
  public static func checkedTime(
    _ date: Date,
    now: Date = Date(),
    locale: Locale = .current,
    calendar: Calendar = .current
  ) -> String {
    var timeStyle = Date.FormatStyle.dateTime.locale(locale).hour().minute(.twoDigits)
    timeStyle.calendar = calendar
    timeStyle.timeZone = calendar.timeZone
    let time = date.formatted(timeStyle)
    if calendar.isDate(date, inSameDayAs: now) {
      return "today at \(time)"
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      return "yesterday at \(time)"
    }
    var dayStyle = Date.FormatStyle.dateTime.locale(locale).day().month(.abbreviated).year()
    dayStyle.calendar = calendar
    dayStyle.timeZone = calendar.timeZone
    let day = date.formatted(dayStyle)
    return "\(day) at \(time)"
  }

  /// Parses an ISO 8601 timestamp (including fractional seconds) or HTTP RFC 1123 date.
  public static func parseTimestamp(_ value: String?) -> Date? {
    guard let value else { return nil }
    return parseISO8601(value) ?? rfc1123.date(from: value)
  }

  private static var rfc1123: DateFormatter {
    threadCached(key: ThreadKey.rfc1123) {
      let formatter = DateFormatter()
      formatter.calendar = Calendar(identifier: .gregorian)
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(secondsFromGMT: 0)
      formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
      formatter.isLenient = false
      return formatter
    }
  }

  static func parseISO8601(_ iso: String) -> Date? {
    internetDate.date(from: iso) ?? internetDateWithFraction.date(from: iso)
  }

  static func isoString(from date: Date) -> String {
    internetDate.string(from: date)
  }

  /// Splits a `yyyy-MM` bucket (what `availableMonths` returns) into the two
  /// pieces a month header draws at different weights.
  ///
  /// Anything that does not parse comes back as its own month with no year.
  public static func monthTitle(_ yyyyMM: String) -> (month: String, year: String) {
    let locale = Locale.current
    let tz = TimeZone.current
    let cache = threadCached(key: ThreadKey.monthTitleMemo) {
      ThreadBox([MonthMemoKey: (month: String, year: String)]())
    }
    let key = MonthMemoKey(
      yyyyMM: yyyyMM, localeIdentifier: locale.identifier, timeZoneIdentifier: tz.identifier)
    if let cached = cache.value[key] {
      return cached
    }
    let parts = yyyyMM.split(separator: "-")
    let calendarBox = threadCached(key: ThreadKey.gregorianCalendar) {
      ThreadBox(Calendar(identifier: .gregorian))
    }
    if calendarBox.value.timeZone != tz {
      calendarBox.value.timeZone = tz
    }
    guard parts.count == 2,
      let year = Int(parts[0]),
      let month = Int(parts[1]),
      let date = calendarBox.value.date(
        from: DateComponents(year: year, month: month, day: 1)
      )
    else {
      return (yyyyMM, "")
    }
    let result = (date.formatted(.dateTime.month(.wide)), String(year))
    if cache.value.count >= 512 {
      cache.value.removeAll(keepingCapacity: true)
    }
    cache.value[key] = result
    return result
  }

  /// A human name for a MIME type ("PNG image"), falling back to the subtype
  /// in capitals when the system does not know the type.
  public static func kind(mime: String) -> String {
    if let type = UTType(mimeType: mime), let description = type.localizedDescription {
      return description
    }
    let subtype = mime.split(separator: "/").last.map(String.init) ?? mime
    return subtype.uppercased()
  }

  /// The short name a grid cell's format chip and the table's Kind column
  /// show ("JPEG"): the MIME subtype in capitals.
  public static func shortKind(mime: String) -> String {
    mime.split(separator: "/").last.map(String.init)?.uppercased() ?? "—"
  }

  /// "1920 × 1080", or nil when either side is missing or nonsensical.
  public static func dimensions(width: Int?, height: Int?) -> String? {
    guard let width, let height, width > 0, height > 0 else { return nil }
    return "\(width) × \(height)"
  }

  /// "1.2 MB", the way Finder writes it; "0 bytes", not "Zero kB".
  public static func fileSize(_ bytes: Int64) -> String {
    fileSize(bytes, locale: .current)
  }

  static func fileSize(_ bytes: Int64, locale: Locale) -> String {
    bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
  }

  /// An image this size or over is large — decimal,
  /// as `fileSize` writes it, so "1 MB" on screen is the line. The size
  /// marks use it now; a compression entry will later.
  public static let largeImageBytes: Int64 = 1_000_000

  public static func isLarge(_ bytes: Int64) -> Bool { bytes >= largeImageBytes }

  /// "1 asset" / "38 assets". `plural` defaults to `singular` + "s".
  public static func count(_ n: Int, singular: String, plural: String? = nil) -> String {
    let noun = n == 1 ? singular : (plural ?? singular + "s")
    return "\(n.formatted()) \(noun)"
  }
}

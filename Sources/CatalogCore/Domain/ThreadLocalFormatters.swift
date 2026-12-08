import Foundation

/// Thread-safe, zero-lock access to thread-local cached `ISO8601DateFormatter`
/// and `DateFormatter` instances.
enum ThreadLocalFormatters {
  private enum Key {
    static let internetISO8601 = "CatalogCore.Formatters.internetISO8601"
    static let fractionalISO8601 = "CatalogCore.Formatters.fractionalISO8601"
    static let rfc1123 = "CatalogCore.Formatters.rfc1123"
    static let httpIMF = "CatalogCore.Formatters.httpIMF"
  }

  private static func cached<T: AnyObject>(key: String, make: () -> T) -> T {
    let dictionary = Thread.current.threadDictionary
    if let existing = dictionary[key] as? T {
      return existing
    }
    let created = make()
    dictionary[key] = created
    return created
  }

  static func internetISO8601String(from date: Date) -> String {
    internetISO8601.string(from: date)
  }

  static var internetISO8601: ISO8601DateFormatter {
    cached(key: Key.internetISO8601) {
      ISO8601DateFormatter()
    }
  }

  static var fractionalISO8601: ISO8601DateFormatter {
    cached(key: Key.fractionalISO8601) {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      return formatter
    }
  }

  static var rfc1123: DateFormatter {
    cached(key: Key.rfc1123) {
      let formatter = DateFormatter()
      formatter.calendar = Calendar(identifier: .gregorian)
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(secondsFromGMT: 0)
      formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
      formatter.isLenient = false
      return formatter
    }
  }

  static var httpIMF: DateFormatter {
    cached(key: Key.httpIMF) {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(identifier: "GMT")
      formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
      return formatter
    }
  }
}

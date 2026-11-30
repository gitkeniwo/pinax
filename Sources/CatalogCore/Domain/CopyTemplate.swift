import Foundation

/// The values a template can name, for one asset.
public struct CopyFields: Equatable, Sendable {
  public var url: String
  public var filename: String
  public var width: Int?
  public var height: Int?
  public var key: String
  /// Slugs of the projects the asset belongs to, in the order to print.
  public var projects: [String]

  public init(
    url: String, filename: String, width: Int?, height: Int?, key: String, projects: [String]
  ) {
    self.url = url
    self.filename = filename
    self.width = width
    self.height = height
    self.key = key
    self.projects = projects
  }

  /// Filename stem: last path component with its extension removed.
  public var name: String {
    Self.name(fromFilename: filename)
  }

  /// Strips any leading path components and the final extension.
  public static func name(fromFilename filename: String) -> String {
    ((filename as NSString).lastPathComponent as NSString).deletingPathExtension
  }
}

extension CopyFields {
  /// What a catalogued asset offers a template. An asset with no original
  /// filename is named after its key.
  public init(item: CatalogAssetItem, projects: [String]) {
    self.init(
      url: item.url,
      filename: item.asset.originalFilename ?? (item.asset.key as NSString).lastPathComponent,
      width: item.asset.width, height: item.asset.height,
      key: item.asset.key, projects: projects)
  }

  /// What an upload outcome offers a template or built-in link formatter.
  public init(upload outcome: UploadOutcome, projects: [String] = []) {
    let filename =
      outcome.originalFilename == outcome.key
      ? (outcome.key as NSString).lastPathComponent : outcome.originalFilename
    self.init(
      url: outcome.url, filename: filename, width: outcome.width, height: outcome.height,
      key: outcome.key, projects: projects)
  }
}

/// Template rendering, a pure function of the template and the fields.
public enum CopyTemplate {
  public static let placeholders = [
    "url", "filename", "name", "width", "height", "key", "project",
  ]

  /// Replaces every known `{placeholder}`; anything else in braces is left
  /// exactly as written, so a typo shows up in the output instead of
  /// vanishing. A missing width or height renders empty.
  public static func render(_ template: String, fields: CopyFields) -> String {
    tokens(in: template).map { token in
      switch token {
      case let .text(text): return text
      case let .placeholder(name, raw): return value(of: name, in: fields) ?? raw
      }
    }.joined()
  }

  /// One rendered line per asset, in the order given — the text ⌘C, Copy As
  /// and a drag out of the grid or table all carry.
  public static func render(_ template: String, lines fields: [CopyFields]) -> String {
    fields.map { render(template, fields: $0) }.joined(separator: "\n")
  }

  /// The `{word}` tokens in `template` that `render` will leave untouched,
  /// in order of appearance, for the caller to flag.
  public static func unknownPlaceholders(in template: String) -> [String] {
    tokens(in: template).compactMap { token in
      guard case let .placeholder(name, raw) = token, !placeholders.contains(name) else {
        return nil
      }
      return raw
    }
  }

  private enum Token {
    case text(String)
    /// `{word}`: the word and the braces as written.
    case placeholder(String, String)
  }

  /// Splits on `{word}` where word is letters, digits or `_`; any other
  /// brace (`{}`, an unclosed `{`, `{a b}`) is plain text.
  private static func tokens(in template: String) -> [Token] {
    var tokens: [Token] = []
    var rest = Substring(template)
    while let open = rest.firstIndex(of: "{") {
      let after = rest.index(after: open)
      let word = rest[after...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
      guard !word.isEmpty, word.endIndex < rest.endIndex, rest[word.endIndex] == "}" else {
        tokens.append(.text(String(rest[...open])))
        rest = rest[after...]
        continue
      }
      tokens.append(.text(String(rest[..<open])))
      let close = rest.index(after: word.endIndex)
      tokens.append(.placeholder(String(word), String(rest[open..<close])))
      rest = rest[close...]
    }
    tokens.append(.text(String(rest)))
    return tokens
  }

  private static func value(of placeholder: String, in fields: CopyFields) -> String? {
    switch placeholder {
    case "url": return fields.url
    case "filename": return fields.filename
    case "name": return fields.name
    case "width": return fields.width.map(String.init) ?? ""
    case "height": return fields.height.map(String.init) ?? ""
    case "key": return fields.key
    case "project": return fields.projects.joined(separator: ", ")
    default: return nil
    }
  }
}

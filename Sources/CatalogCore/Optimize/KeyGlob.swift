import Foundation

public enum KeyGlobError: Error, Equatable, CustomStringConvertible {
  public enum Reason: String, Sendable {
    case empty = "it is empty"
    case unclosedClass = "a [ has no closing ]"
    case trailingEscape = "it ends in a lone \\"
    case emptyClass = "a class has no members; write \\] for a ] inside one"
    case reversedRange = "a range in a class runs backwards"
    case caretClass = "negate a class with [!…]; write \\^ for a ^ that is a member"
  }

  case badPattern(String, Reason)

  public var description: String {
    switch self {
    case let .badPattern(pattern, reason):
      return "Bad pattern \"\(pattern)\": \(reason.rawValue)."
    }
  }
}

/// A pattern that a whole object key either matches or doesn't.
///
/// - `*` is any run of characters without a `/`.
/// - `**` is any run of characters. As `**/` at the start of the pattern or
///   after a `/`, it is also no directory at all: `a/**/b` matches `a/b`.
/// - `?` is one character other than `/`.
/// - `[abc]` and `[a-z]` are one of those characters, `[!abc]` one of the
///   others. No class matches `/`.
/// - `\` makes the next character stand for itself.
///
/// Everything else, braces included, stands for itself. A character is a
/// Unicode scalar and nothing is normalized or case-folded, so literal text
/// matches exactly when its UTF-8 bytes do.
public struct KeyGlob: Sendable {
  private enum Token: Sendable {
    case literal(Unicode.Scalar)
    case anyOne
    case oneOf([ClosedRange<Unicode.Scalar>], negated: Bool)
    case star
    case globstar
    /// `**/`: nothing, or anything that ends in `/`.
    case directories
  }

  private let tokens: [Token]

  public init(_ pattern: String) throws {
    func bad(_ reason: KeyGlobError.Reason) -> KeyGlobError { .badPattern(pattern, reason) }
    let scalars = Array(pattern.unicodeScalars)
    guard !scalars.isEmpty else { throw bad(.empty) }
    var tokens: [Token] = []
    var index = 0

    /// The next scalar of a class, and whether a `\` came before it.
    func member() throws -> (Unicode.Scalar, escaped: Bool) {
      guard index < scalars.count else { throw bad(.unclosedClass) }
      var scalar = scalars[index]
      index += 1
      guard scalar == "\\" else { return (scalar, false) }
      guard index < scalars.count else { throw bad(.trailingEscape) }
      scalar = scalars[index]
      index += 1
      return (scalar, true)
    }

    /// The class whose `[` has just been passed.
    func characterClass() throws -> Token {
      let negated = index < scalars.count && scalars[index] == "!"
      if negated { index += 1 }
      if !negated, index < scalars.count, scalars[index] == "^" { throw bad(.caretClass) }
      var ranges: [ClosedRange<Unicode.Scalar>] = []
      while true {
        let (low, escaped) = try member()
        if low == "]", !escaped {
          guard !ranges.isEmpty else { throw bad(.emptyClass) }
          return .oneOf(ranges, negated: negated)
        }
        var high = low
        // A `-` just before the closing `]` is a member, not a range.
        if index + 1 < scalars.count, scalars[index] == "-", scalars[index + 1] != "]" {
          index += 1
          high = try member().0
        }
        guard low <= high else { throw bad(.reversedRange) }
        ranges.append(low...high)
      }
    }

    // Whether the pattern so far is empty or ends in a `/`.
    var atSegmentStart = true
    while index < scalars.count {
      let scalar = scalars[index]
      index += 1
      var endsSegment = false
      switch scalar {
      case "*":
        var stars = 1
        while index < scalars.count, scalars[index] == "*" {
          stars += 1
          index += 1
        }
        if stars == 1 {
          tokens.append(.star)
        } else if atSegmentStart, index < scalars.count, scalars[index] == "/" {
          index += 1
          tokens.append(.directories)
          endsSegment = true
        } else {
          tokens.append(.globstar)
        }
      case "?":
        tokens.append(.anyOne)
      case "[":
        tokens.append(try characterClass())
      case "\\":
        guard index < scalars.count else { throw bad(.trailingEscape) }
        tokens.append(.literal(scalars[index]))
        endsSegment = scalars[index] == "/"
        index += 1
      default:
        tokens.append(.literal(scalar))
        endsSegment = scalar == "/"
      }
      atSegmentStart = endsSegment
    }
    self.tokens = tokens
  }

  /// Whether the pattern covers the whole of `key`. The time taken grows with
  /// the pattern's length times the key's, however many stars there are.
  public func matches(_ key: String) -> Bool {
    let key = Array(key.unicodeScalars)
    // `reached[n]`: the tokens so far can cover exactly the first n scalars.
    var reached = [Bool](repeating: false, count: key.count + 1)
    reached[0] = true
    for token in tokens {
      var next = [Bool](repeating: false, count: key.count + 1)
      /// Moves past one scalar wherever `accepts` takes it.
      func step(_ accepts: (Unicode.Scalar) -> Bool) {
        for index in key.indices where reached[index] && accepts(key[index]) {
          next[index + 1] = true
        }
      }
      switch token {
      case let .literal(scalar):
        step { $0 == scalar }
      case .anyOne:
        step { $0 != "/" }
      case let .oneOf(ranges, negated):
        step { scalar in
          scalar != "/" && ranges.contains { $0.contains(scalar) } != negated
        }
      case .star:
        var open = false
        for index in 0...key.count {
          if index > 0, key[index - 1] == "/" { open = false }
          open = open || reached[index]
          next[index] = open
        }
      case .globstar:
        var open = false
        for index in 0...key.count {
          open = open || reached[index]
          next[index] = open
        }
      case .directories:
        var open = false
        for index in 0...key.count {
          next[index] = reached[index] || (open && key[index - 1] == "/")
          open = open || reached[index]
        }
      }
      guard next.contains(true) else { return false }
      reached = next
    }
    return reached[key.count]
  }
}

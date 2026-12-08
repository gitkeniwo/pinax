import Foundation

/// A unified diff between two texts, line by line, in the
/// format `git diff` prints. A last line without a newline is marked
/// `\ No newline at end of file`.
public enum RewriteDiff {
  public static func unified(
    label: String, path: String, old: String, new: String, context: Int = 3
  ) -> String {
    let a = lines(old)
    let b = lines(new)
    guard a != b else { return "" }
    let script = editScript(a, b)
    var output = "--- a/\(label)/\(path)\n+++ b/\(label)/\(path)\n"
    for hunk in hunks(script, context: context) {
      let slice = script[hunk]
      let oldLines = slice.filter { $0.kind != .insert }
      let newLines = slice.filter { $0.kind != .delete }
      let oldStart = slice.first.map { $0.oldIndex } ?? 0
      let newStart = slice.first.map { $0.newIndex } ?? 0
      output +=
        "@@ -\(range(start: oldStart, count: oldLines.count)) "
        + "+\(range(start: newStart, count: newLines.count)) @@\n"
      for step in slice {
        let line: Line
        switch step.kind {
        case .equal:
          line = a[step.oldIndex]
          output += " "
        case .delete:
          line = a[step.oldIndex]
          output += "-"
        case .insert:
          line = b[step.newIndex]
          output += "+"
        }
        output += line.text + "\n"
        if !line.terminated { output += "\\ No newline at end of file\n" }
      }
    }
    return output
  }

  struct Line: Equatable {
    let text: String
    let terminated: Bool
  }

  enum Kind { case equal, delete, insert }

  /// One line of the edit script. `oldIndex` / `newIndex` are where the
  /// step sits in each text (for an insert, `oldIndex` is the next old line).
  struct Step {
    let kind: Kind
    let oldIndex: Int
    let newIndex: Int
  }

  static func lines(_ text: String) -> [Line] {
    var result = text.split(separator: "\n", omittingEmptySubsequences: false).map {
      Line(text: String($0), terminated: true)
    }
    if result.last?.text.isEmpty == true {
      result.removeLast()
    } else if let last = result.popLast() {
      result.append(Line(text: last.text, terminated: false))
    }
    return result
  }

  /// "start,count" with git's conventions: 1-based, `,1` left out, and an
  /// empty range named by the line before it.
  private static func range(start: Int, count: Int) -> String {
    switch count {
    case 0: return "\(start),0"
    case 1: return "\(start + 1)"
    default: return "\(start + 1),\(count)"
    }
  }

  /// Index ranges into `script` covering every change plus `context`
  /// equal lines each side; changes closer than twice the context share
  /// one hunk.
  private static func hunks(_ script: [Step], context: Int) -> [Range<Int>] {
    var result: [Range<Int>] = []
    for (index, step) in script.enumerated() where step.kind != .equal {
      let lower = max(0, index - context)
      let upper = min(script.count, index + context + 1)
      if let last = result.last, lower <= last.upperBound {
        result[result.count - 1] = last.lowerBound..<max(last.upperBound, upper)
      } else {
        result.append(lower..<upper)
      }
    }
    return result
  }

  /// Myers' O(ND) shortest edit script, deletions before insertions within
  /// a change. Strips matching prefix and suffix lines first and stores only
  /// the active diagonals in the trace (`O(D^2)` trace memory).
  static func editScript(_ a: [Line], _ b: [Line]) -> [Step] {
    var prefix = 0
    while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] {
      prefix += 1
    }
    var suffix = 0
    while (prefix + suffix) < a.count, (prefix + suffix) < b.count,
      a[a.count - 1 - suffix] == b[b.count - 1 - suffix]
    {
      suffix += 1
    }

    let n = a.count - prefix - suffix
    let m = b.count - prefix - suffix

    var steps: [Step] = []
    steps.reserveCapacity(a.count + b.count)
    for i in 0..<prefix {
      steps.append(Step(kind: .equal, oldIndex: i, newIndex: i))
    }

    if n > 0 || m > 0 {
      let maximum = n + m
      let offset = maximum + 1
      var v = Array(repeating: 0, count: 2 * maximum + 3)
      // trace[d] stores the `d` active diagonals from step `d - 1`:
      // `-(d - 1), -(d - 1) + 2, ..., (d - 1)` mapped to `0..<d` via `(diag + d - 1) >> 1`.
      var trace: [[Int]] = []
      search: for d in 0...maximum {
        if d == 0 {
          trace.append([])
        } else {
          var snapshot: [Int] = []
          snapshot.reserveCapacity(d)
          for diag in stride(from: -(d - 1), through: d - 1, by: 2) {
            snapshot.append(v[offset + diag])
          }
          trace.append(snapshot)
        }
        for k in stride(from: -d, through: d, by: 2) {
          var x: Int
          if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
            x = v[offset + k + 1]
          } else {
            x = v[offset + k - 1] + 1
          }
          var y = x - k
          while x < n, y < m, a[prefix + x] == b[prefix + y] {
            x += 1
            y += 1
          }
          v[offset + k] = x
          if x >= n, y >= m { break search }
        }
      }

      var middle: [Step] = []
      middle.reserveCapacity(trace.count + min(n, m))
      var x = n
      var y = m
      for d in stride(from: trace.count - 1, through: 0, by: -1) {
        if d == 0 {
          while x > 0, y > 0 {
            x -= 1
            y -= 1
            middle.append(Step(kind: .equal, oldIndex: prefix + x, newIndex: prefix + y))
          }
          break
        }
        let prev = trace[d]
        let k = x - y
        let previousK: Int
        if k == -d
          || (k != d && prev[(k - 1 + d - 1) >> 1] < prev[(k + 1 + d - 1) >> 1])
        {
          previousK = k + 1
        } else {
          previousK = k - 1
        }
        let previousX = prev[(previousK + d - 1) >> 1]
        let previousY = previousX - previousK
        while x > previousX, y > previousY {
          x -= 1
          y -= 1
          middle.append(Step(kind: .equal, oldIndex: prefix + x, newIndex: prefix + y))
        }
        if x == previousX {
          y -= 1
          middle.append(Step(kind: .insert, oldIndex: prefix + x, newIndex: prefix + y))
        } else {
          x -= 1
          middle.append(Step(kind: .delete, oldIndex: prefix + x, newIndex: prefix + y))
        }
        x = previousX
        y = previousY
      }
      steps.append(contentsOf: middle.reversed())
    }

    let suffixOldStart = a.count - suffix
    let suffixNewStart = b.count - suffix
    for i in 0..<suffix {
      steps.append(Step(kind: .equal, oldIndex: suffixOldStart + i, newIndex: suffixNewStart + i))
    }
    return steps
  }
}

import ArgumentParser
import CatalogCore
import Foundation

struct BackendCheckCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "check",
    abstract: "Check that a backend's endpoint, access key, bucket, and public URL work.",
    discussion: "Only reads: one page of the bucket's list, and one object's public URL."
  )

  @Option(help: "Backend to check.")
  var slug: String
  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() async throws {
    let backend = try CatalogConfiguration.backend(slug: slug, in: openCatalogDatabase())
    let report = try await BackendConnectionCheck().run(
      BackendConnection(backend), credentials: try reindexCredentials(for: backend))
    print(try output(report), terminator: "")
    if report.hasFailures { throw ExitCode(CLIExit.remote) }
  }

  func output(_ report: BackendCheckReport) throws -> String {
    if format == .json {
      return try encodedJSON(BackendCheckDocument(backend: slug, report: report)) + "\n"
    }
    return report.results.map { Self.line($0) + "\n" }.joined()
  }

  /// `STATUS<tab>ITEM<tab>DETAIL`, as `doctor` prints its checks.
  static func line(_ result: BackendCheckResult) -> String {
    let item = result.item.rawValue
    switch result.outcome {
    case let .passed(detail): return "PASS\t\(item)\t\(detail)"
    case let .failed(reason, fix): return "FAIL\t\(item)\t\(reason) \(fix)"
    case let .notChecked(reason): return "SKIP\t\(item)\t\(reason)"
    }
  }
}

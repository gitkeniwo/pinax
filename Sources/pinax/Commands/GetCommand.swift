import ArgumentParser
import CatalogCore
import Foundation

struct GetCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "get",
    abstract: "Download originals into a folder.",
    discussion: """
      Each file is fetched from its public URL, checked against the catalog's SHA-256, and \
      saved under its original filename. An existing file is never overwritten: a taken name \
      gets the suffix " 2", " 3", and so on. The path of each saved file is printed.
      """
  )

  @Argument(help: "Exact asset keys or unambiguous SHA-256 prefixes.")
  var identifiers: [String]

  @Option(name: [.short, .long], help: "The folder to save into; created if missing.")
  var output: String

  @Option(name: .long)
  var format: OutputFormat = .table

  mutating func run() async throws {
    let folder = URL(
      fileURLWithPath: (output as NSString).expandingTildeInPath, isDirectory: true
    ).standardizedFileURL
    let database = try openCatalogDatabase()
    if format == .json {
      let (document, result) = try await GetCommandOperations.downloadJSON(
        identifiers, to: folder, in: database, with: OriginalDownloader())
      print(try encodedJSON(document))
      if result != 0 {
        throw ExitCode(result)
      }
      return
    }
    let result = try await GetCommandOperations.download(
      identifiers,
      to: folder,
      in: database, with: OriginalDownloader(),
      saved: { print($0.path) },
      failed: { FileHandle.standardError.write(Data("\($0)\n".utf8)) })
    if result != 0 {
      throw ExitCode(result)
    }
  }
}

enum GetCommandOperations {
  /// Saves each asset's original into `folder` concurrently (up to 8 in flight)
  /// while preserving deterministic naming and output order. Nothing is fetched
  /// unless every identifier resolves; after that one asset's failure does not
  /// stop the rest.
  static func download(
    _ identifiers: [String], to folder: URL, in database: CatalogDatabasePool,
    with downloader: OriginalDownloader, saved: (URL) -> Void, failed: (String) -> Void
  ) async throws -> Int32 {
    let items = try CatalogAssets.resolveAll(identifiers, in: database)
    let outcomes = await fetchAndSaveAll(items, to: folder, with: downloader)
    var failures: [Error] = []
    for (item, result) in zip(items, outcomes) {
      switch result {
      case let .success(url):
        saved(url)
      case let .failure(error):
        failures.append(error)
        failed("\(item.asset.key): \(error.localizedDescription)")
      }
    }
    return failures.isEmpty ? 0 : CLIExit.code(forAll: failures)
  }

  /// Same download flow as `download`, collecting per-item results into a
  /// `GetDocument` (`pinax.get.v1`) instead of streaming text output.
  static func downloadJSON(
    _ identifiers: [String], to folder: URL, in database: CatalogDatabasePool,
    with downloader: OriginalDownloader
  ) async throws -> (document: GetDocument, status: Int32) {
    let items = try CatalogAssets.resolveAll(identifiers, in: database)
    let outcomes = await fetchAndSaveAll(items, to: folder, with: downloader)
    var failures: [Error] = []
    var results: [GetItemJSON] = []
    results.reserveCapacity(items.count)
    for (item, result) in zip(items, outcomes) {
      switch result {
      case let .success(savedURL):
        results.append(
          GetItemJSON(
            sha256: item.asset.sha256,
            key: item.asset.key,
            path: savedURL.path,
            bytes: item.asset.byteSize,
            error: nil
          ))
      case let .failure(error):
        failures.append(error)
        results.append(
          GetItemJSON(
            sha256: item.asset.sha256,
            key: item.asset.key,
            path: nil,
            bytes: nil,
            error: error.localizedDescription
          ))
      }
    }
    let status: Int32 = failures.isEmpty ? 0 : CLIExit.code(forAll: failures)
    return (GetDocument(outputDir: folder.path, items: results), status)
  }

  private static func fetchAndSaveAll(
    _ items: [CatalogAssetItem], to folder: URL, with downloader: OriginalDownloader
  ) async -> [Result<URL, Error>] {
    guard !items.isEmpty else { return [] }
    let requests: [(filename: String, request: Result<DownloadRequest, Error>)] = items.map { item in
      guard let source = URL(string: item.url) else {
        return ("", .failure(OriginalDownloadError.invalidURL))
      }
      let name = OriginalDownloader.downloadFilename(
        CopyFields(item: item, projects: []).filename, key: item.asset.key)
      return (name, .success(DownloadRequest(sha256: item.asset.sha256, sourceURL: source, filename: name)))
    }
    var fetched = [Result<Data, Error>?](repeating: nil, count: items.count)
    let concurrency = min(8, items.count)
    await withTaskGroup(of: (Int, Result<Data, Error>).self) { group in
      var nextIndex = 0
      func submitNext() {
        while nextIndex < requests.count {
          let index = nextIndex
          nextIndex += 1
          switch requests[index].request {
          case let .failure(error):
            fetched[index] = .failure(error)
          case let .success(req):
            group.addTask {
              do {
                return (index, .success(try await downloader.fetchVerified(req)))
              } catch {
                return (index, .failure(error))
              }
            }
            return
          }
        }
      }
      for _ in 0..<concurrency {
        submitNext()
      }
      while let (index, result) = await group.next() {
        fetched[index] = result
        submitNext()
      }
    }
    return fetched.enumerated().map { index, result in
      switch result {
      case let .success(data):
        do {
          return .success(
            try downloader.saveVerified(data, filename: requests[index].filename, to: folder))
        } catch {
          return .failure(error)
        }
      case let .failure(error):
        return .failure(error)
      case nil:
        return .failure(OriginalDownloadError.fetch("download did not complete"))
      }
    }
  }
}

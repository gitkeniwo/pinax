import CatalogCore

/// The words of adding a backend that the models choose between.
enum SetupCopy {
  static let connectTitle = "Connect a Bucket"
  static let importFromPicGoTitle = "Import from PicGo"
  static let newBackendTitle = "New Backend"
  static let fromPicGo = "Settings from PicGo. Enter the keys."
  static let r2 = "Cloudflare R2"
  static let otherS3 = "Other S3"
  static let bucketFilledIn = "Filled in from the pasted URL."
  static let startWithHTTPS = "Start with https://"
  static let checking = "Checking Connection…"
  static let connectionOK = "Connection OK"
  static let checkFailed = "Check Failed"
  static let readOnly = "Read-only. Nothing is written to the bucket."
  static let emptyBucket = "The bucket is empty, so there’s no file to open."
  static let couldNotAdd = "The backend could not be added."
  static let bucketHasImages = "This bucket already has images"
  static let reindexHint = "Reindex bucket adds the ones Pinax uploaded."
  static let picGoHint = "Import PicGo gallery adds its uploads."
  static let picGoGalleryTitle = "Import PicGo Gallery"
  static let picGoGallerySubtitle = "Optional. Adds the images PicGo uploaded to this bucket."
  static let picGoGalleryDefaultSubtitle = "PicGo’s gallery"
  static let picGoGalleryFootnote = "Reads the bucket. Nothing is written to it."
  static let picGoGalleryNotAGallery = "This file isn’t a PicGo gallery. Choose another one."
}

/// One line of the check as it is drawn.
public struct BackendCheckRow: Identifiable, Equatable, Sendable {
  public enum Mark: Equatable, Sendable {
    case passed, failed, checking, waiting, notChecked
  }

  public let item: BackendCheckItem
  public let mark: Mark
  public let word: String
  /// How to fix it, or why it was not checked.
  public var note: String?
  /// What the server said.
  public var help: String?
  public var id: BackendCheckItem { item }

  public var title: String {
    switch item {
    case .endpoint: return "Endpoint"
    case .credentials: return "Access keys"
    case .bucket: return "Bucket"
    case .publicURL: return "Public URL"
    }
  }

  static func rows(for report: BackendCheckReport) -> [BackendCheckRow] {
    report.results.map { result in
      var row = settled(result)
      // Only an empty bucket needs words; the others wait for a failed row
      // that has its own.
      if result.item == .publicURL, case let .notChecked(reason) = result.outcome,
        case .passed? = report[.bucket]
      {
        row.note = report.bucketHasImages == false ? SetupCopy.emptyBucket : reason
      }
      return row
    }
  }

  /// The first item that is not settled is the one being checked.
  static func rows(whileRunning settled: [BackendCheckResult]) -> [BackendCheckRow] {
    var isNext = true
    return BackendCheckItem.allCases.map { item in
      if let result = settled.first(where: { $0.item == item }) { return self.settled(result) }
      defer { isNext = false }
      return isNext
        ? BackendCheckRow(item: item, mark: .checking, word: "Checking…")
        : BackendCheckRow(item: item, mark: .waiting, word: "Waiting")
    }
  }

  private static func settled(_ result: BackendCheckResult) -> BackendCheckRow {
    switch result.outcome {
    case let .passed(detail):
      return BackendCheckRow(
        item: result.item, mark: .passed, word: passedWord(result.item), help: detail)
    case let .failed(reason, fix):
      return BackendCheckRow(
        item: result.item, mark: .failed,
        word: result.item == .credentials ? "Rejected" : "Failed", note: fix, help: reason)
    case let .notChecked(reason):
      return BackendCheckRow(
        item: result.item, mark: .notChecked, word: "Not checked", help: reason)
    }
  }

  private static func passedWord(_ item: BackendCheckItem) -> String {
    switch item {
    case .endpoint: return "Reachable"
    case .credentials: return "Accepted"
    case .bucket: return "Can be listed"
    case .publicURL: return "Opens"
    }
  }
}

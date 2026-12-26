import Foundation

/// An iPhone the synced library was paired with, as the sync tool lists it.
struct SyncDevice: Decodable, Equatable, Identifiable, Sendable {
  enum Kind: String, Decodable, Sendable { case view, edit }

  var id: String
  /// The user's name for it, or its model.
  var name: String
  var kind: Kind
  /// False for a code no iPhone has answered yet. One that only views cannot.
  var isSeen: Bool
  var model: String?
  var system: String?
  var app: String?
  var pairedAt: Date?
  var lastSeenAt: Date?
  /// Nil when the bucket could not be asked.
  var waiting: Int?
  var isPaused: Bool
  /// The last characters of its access key IDs.
  var keyHint: String?
  var uploadKeyHint: String?
}

struct SyncDeviceList: Decodable, Equatable, Sendable {
  var devices: [SyncDevice]
  /// Why the list is as last known.
  var problem: String?
}

/// What a run of the sync tool did.
struct SyncRun: Decodable, Equatable, Sendable {
  var startedAt: Date
  var duration: Double
  /// Changes from iPhones.
  var applied: Int
  var refused: Int
  /// Not applied yet; the next run tries again.
  var left: Int
  var published: Bool
  var error: String?
}

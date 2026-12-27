import Foundation

public enum SyncToolFailureReason: String, Equatable, Sendable {
  case refused
  case offline
  case locked
  case cancelled
  case noToken
}

public enum SyncToolError: Error, Equatable, LocalizedError {
  case notInstalled
  /// The installed tool does not know what the app asks of it.
  case needsUpdate
  case notSetUp
  case timedOut
  /// The tool's own words, put plainly.
  case failed(String)
  /// A failure the tool named a reason for.
  case refusal(String, reason: SyncToolFailureReason)

  public var reason: SyncToolFailureReason? {
    if case .refusal(_, let reason) = self { reason } else { nil }
  }

  public var errorDescription: String? {
    switch self {
    case .notInstalled: "The sync tool is not installed."
    case .needsUpdate: "The sync tool needs an update."
    case .notSetUp: "Syncing is not set up yet."
    case .timedOut: "No answer from the bucket. Try again."
    case .failed(let message), .refusal(let message, _): message
    }
  }
}

/// What the tool says is published.
struct SyncStatus: Decodable, Equatable, Sendable {
  enum Agent: String, Decodable, Sendable {
    case notInstalled, notLoaded, loaded
    /// Loaded, but it only publishes: it applies nothing from an iPhone.
    case outdated
  }

  struct Snapshot: Decodable, Equatable, Sendable {
    var seq: Int
    var byteSize: Int64
    var createdAt: Date
  }

  struct PhoneToken: Decodable, Equatable, Sendable {
    enum State: String, Decodable, Sendable { case none, saved, locked }

    var state: State
    var keyHint: String?
    var uploadKeyHint: String?
    var backend: String?
    var canEdit: Bool?
    var savedAt: Date?
  }

  var libraryName: String
  var catalogPath: String
  var bucket: String
  // What an older tool does not tell is nil, and what needs it is hidden.
  var endpoint: String?
  /// "missing" or "refused".
  var tokenState: String?
  /// Image buckets this Mac may not delete from.
  var noDeleteAccess: [String]?
  var logPath: String?
  var backupsPath: String?
  /// The last characters of the Mac's Access Key ID. Nil from a tool that does
  /// not tell, or without a token.
  var keyHint: String?
  /// Nil from an older tool that does not keep a saved iPhone token.
  var phoneToken: PhoneToken?
  var agent: Agent
  var snapshot: Snapshot?
  var checkedAt: Date?
  var waiting: Int?
  var problem: String?
  /// Whoever asked for it. Nil from a tool that does not keep it.
  var lastRun: SyncRun?
}

struct SyncSetupRequest: Encodable, Sendable {
  var library: String
  var endpoint: String
  var bucket: String
  var accessKeyID: String
  var secretAccessKey: String
}

struct SyncPairingRequest: Encodable, Sendable {
  struct Upload: Encodable, Sendable {
    var backend: String?
    var accessKeyID: String
    var secretAccessKey: String
  }

  var accessKeyID: String
  var secretAccessKey: String
  var upload: Upload?
  var remember: Bool?
}

struct SyncPhoneTokenHints: Decodable, Equatable, Sendable {
  var keyHint: String
  var uploadKeyHint: String?
}

/// The sync tool's commands. It keeps its own configuration and keys; the app
/// only asks.
struct SyncToolClient: Sendable {
  /// Seconds. A first sync uploads the whole catalog, so `run` gets long.
  private enum Timeout {
    static let status: TimeInterval = 60
    static let answers: TimeInterval = 90
    static let agent: TimeInterval = 30
    static let sync: TimeInterval = 30 * 60
    /// A person has to answer macOS.
    static let keychain: TimeInterval = 10 * 60
  }

  /// Nil where there is no tool to run.
  let tool: (any SyncToolRunning)?

  func status() async throws -> SyncStatus {
    try await ask(["status"], timeout: Timeout.status)
  }

  func setUp(_ request: SyncSetupRequest) async throws {
    struct Done: Decodable { var libraryName: String }
    let _: Done = try await ask(
      ["setup"], request, secrets: [request.secretAccessKey, request.accessKeyID],
      timeout: Timeout.answers)
  }

  /// The pairing code, which holds the phone's keys.
  func pair(_ request: SyncPairingRequest) async throws -> String {
    struct Answer: Decodable { var code: String }
    let answer: Answer = try await ask(
      ["pair"], request,
      secrets: [
        request.secretAccessKey, request.accessKeyID, request.upload?.secretAccessKey,
        request.upload?.accessKeyID,
      ].compactMap { $0 },
      timeout: Timeout.answers)
    return answer.code
  }

  /// Issues a pairing code from the saved iPhone token after the tool verifies
  /// access.
  func pairSaved() async throws -> String {
    struct SavedRequest: Encodable { var saved = true }
    struct Answer: Decodable { var code: String }
    let answer: Answer = try await ask(
      ["pair"], SavedRequest(), secrets: [], timeout: Timeout.keychain)
    return answer.code
  }

  /// Saves a new iPhone token in the Keychain via the sync tool.
  @discardableResult
  func setPhoneToken(_ request: SyncPairingRequest) async throws -> SyncPhoneTokenHints {
    var tokenRequest = request
    tokenRequest.remember = nil
    return try await ask(
      ["token", "set"], tokenRequest,
      secrets: [
        tokenRequest.secretAccessKey, tokenRequest.accessKeyID,
        tokenRequest.upload?.secretAccessKey, tokenRequest.upload?.accessKeyID,
      ].compactMap { $0 },
      timeout: Timeout.answers)
  }

  /// Removes the saved iPhone token from the Keychain via the sync tool.
  func removePhoneToken() async throws {
    struct Done: Decodable { var removed: Bool }
    let _: Done = try await ask(["token", "remove"], timeout: Timeout.answers)
  }

  /// Applies the iPhones' changes and publishes. It waits for a run under way.
  func sync() async throws {
    let run: SyncRun = try await ask(["run"], timeout: Timeout.sync)
    if let error = run.error { throw Self.failure(error) }
  }

  /// Has macOS ask for the image buckets' credentials, in the tool's own name.
  func allowDeletes() async throws {
    struct Answer: Decodable { var noDeleteAccess: [String] }
    let _: Answer = try await ask(["allow-deletes"], timeout: Timeout.keychain)
  }

  /// Removes the agent, the tool's settings and the Mac's token.
  func reset() async throws {
    struct Done: Decodable { var reset: Bool }
    let _: Done = try await ask(["reset"], timeout: Timeout.answers)
  }

  var isInstalled: Bool { tool?.isInstalled ?? false }
  var canInstall: Bool { tool?.canInstall ?? false }
  var hasSource: Bool { tool?.hasSource ?? false }
  var isDownload: Bool { tool?.isDownload ?? false }
  var downloadSize: Int64? { tool?.downloadSize }
  var requiredSystem: String? { tool?.requiredSystem }
  var isHomebrewManaged: Bool { tool?.isHomebrewManaged ?? false }
  var isOlderThanSource: Bool { tool?.isOlderThanSource ?? false }

  /// Puts the tool in place, new or over an old one.
  func install() async throws {
    guard let tool, tool.canInstall else { throw SyncToolError.notInstalled }
    try await tool.install()
  }

  // MARK: - iPhones

  func devices() async throws -> SyncDeviceList {
    try await ask(["devices"], timeout: Timeout.status)
  }

  func rename(_ id: String, to name: String) async throws {
    try await change("rename", [id, name])
  }

  func setPaused(_ isPaused: Bool, _ id: String) async throws {
    try await change(isPaused ? "pause" : "resume", [id])
  }

  /// `droppingChanges`: also when some are not applied yet.
  func forget(_ id: String, droppingChanges: Bool) async throws {
    try await change("forget", [id], options: droppingChanges ? ["--force"] : [])
  }

  /// After `--`, a name may begin with a hyphen.
  private func change(_ command: String, _ operands: [String], options: [String] = []) async throws {
    struct Done: Decodable { var id: String }
    let _: Done = try await ask(
      ["devices", command] + options, operands: operands, timeout: Timeout.answers)
  }

  func installAgent() async throws { try await perform("install", timeout: Timeout.agent) }
  func uninstallAgent() async throws { try await perform("uninstall", timeout: Timeout.agent) }

  // MARK: - Running

  private struct Refusal: Decodable {
    var error: String
    var reason: String?
  }

  private func installed() throws -> any SyncToolRunning {
    guard let tool, tool.isInstalled else { throw SyncToolError.notInstalled }
    return tool
  }

  private func perform(_ command: String, timeout: TimeInterval) async throws {
    let result = try await installed().run([command], input: nil, timeout: timeout)
    guard result.status != 0 else { return }
    throw Self.failure(Self.lastLine(result.output) ?? Self.errorLine(result.errorOutput))
  }

  private func ask<Answer: Decodable>(
    _ command: [String], operands: [String] = [], timeout: TimeInterval
  ) async throws -> Answer {
    try await ask(command, operands: operands, String?.none, secrets: [], timeout: timeout)
  }

  private func ask<Answer: Decodable>(
    _ command: [String], operands: [String] = [], _ request: (some Encodable)?, secrets: [String],
    timeout: TimeInterval
  ) async throws -> Answer {
    let input = try request.map { try JSONEncoder().encode($0) }
    let arguments = command + ["--json"] + (operands.isEmpty ? [] : ["--"] + operands)
    let result = try await installed().run(arguments, input: input, timeout: timeout)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let data = Data(result.output.utf8)
    if result.status == 0 {
      guard let answer = try? decoder.decode(Answer.self, from: data) else {
        throw SyncToolError.needsUpdate
      }
      return answer
    }
    guard let refusal = try? decoder.decode(Refusal.self, from: data) else {
      // Its argument parser refuses what it does not know.
      throw result.status == EX_USAGE ? SyncToolError.needsUpdate : Self.failure(nil)
    }
    // The tool never repeats a key; this holds even if it one day does. A
    // few letters are no key, and would only blot out the words.
    let message = secrets.filter { $0.count >= 8 }
      .reduce(refusal.error) { $0.replacingOccurrences(of: $1, with: "…") }
    let reason = refusal.reason.flatMap(SyncToolFailureReason.init(rawValue:))
    throw Self.failure(message, reason: reason)
  }

  // MARK: - Words

  /// The last line without its time: "2026-12-23T10:00:00Z Offline.".
  private static func lastLine(_ output: String) -> String? {
    guard let line = output.split(whereSeparator: \.isNewline).last else { return nil }
    let parts = line.split(separator: " ", maxSplits: 1)
    guard parts.count == 2, (try? Date(String(parts[0]), strategy: .iso8601)) != nil else {
      return String(line)
    }
    return String(parts[1])
  }

  private static func errorLine(_ output: String) -> String? {
    output.split(whereSeparator: \.isNewline).first { $0.hasPrefix("Error: ") }
      .map { String($0.dropFirst("Error: ".count)) }
  }

  private static func failure(_ message: String?, reason: SyncToolFailureReason? = nil)
    -> SyncToolError
  {
    let resolved = message.flatMap { $0.isEmpty ? nil : $0 }
    if let reason {
      return .refusal(resolved.map(plain) ?? "The sync tool stopped unexpectedly.", reason: reason)
    }
    guard let resolved else {
      return .failed("The sync tool stopped unexpectedly.")
    }
    return resolved.contains("Not set up yet") ? .notSetUp : .failed(plain(resolved))
  }

  static let macToken = "This is the token this Mac uses. Create a new one for the iPhone."

  static func cannotRead(_ bucket: String) -> String {
    "This token cannot read \(bucket). Add the bucket to it in Cloudflare."
  }

  static func cannotWrite(_ bucket: String) -> String {
    "This token cannot write to \(bucket). It needs Object Read & Write."
  }

  /// What the tool says before the name of a bucket a token may not use.
  private static let bucketRefusals: [(String, @Sendable (String) -> String)] = [
    ("sync token cannot read the bucket ", cannotRead),
    ("sync token needs Object Read & Write on the bucket ", cannotWrite),
    ("upload token cannot read the image bucket ", cannotRead),
  ]

  /// The tool speaks to someone at a terminal; these are the same answers for
  /// someone in Settings.
  static func plain(_ message: String) -> String {
    for (marker, say) in bucketRefusals {
      if let found = message.range(of: marker) {
        var bucket = message[found.upperBound...]
        if bucket.hasSuffix(".") { bucket = bucket.dropLast() }
        return say(String(bucket))
      }
    }
    let words = [
      ("That is the Mac's token", macToken),
      ("Offline.", "No connection to the bucket."),
      ("syncToolOutdated", "This library is newer than the sync tool. Update the tool."),
      ("Rebuild pinax-sync", "This library is newer than the sync tool. Update the tool."),
      ("refused the access key", "The bucket refused the access key."),
      ("No token in the Keychain", "This Mac’s token is missing. Change it under Syncing."),
      ("Nothing is published yet", "Nothing is published yet. Sync once, then pair."),
      ("Not a usable endpoint", "This endpoint or bucket name cannot be used."),
      ("There is no catalog at", "The library was not found."),
    ]
    if let known = words.first(where: { message.contains($0.0) }) { return known.1 }
    return message.hasPrefix("Failed: ") ? String(message.dropFirst("Failed: ".count)) : message
  }
}

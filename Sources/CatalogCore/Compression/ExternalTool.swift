import Darwin
import Foundation
import os

/// A command-line encoder the compressor runs when it can find it: `cjpeg` and
/// `jpegoptim` for JPEG, `pngquant` and `oxipng` for PNG, and `cwebp` for WebP.
///
/// Each is looked for, in order:
///
/// 1. The environment variable (`PINAX_CJPEG`, `PINAX_JPEGOPTIM`,
///    `PINAX_PNGQUANT`, `PINAX_OXIPNG`, `PINAX_CWEBP`). When it is set and not
///    empty, nothing else is tried: a path that is not an executable file
///    means the tool is not used.
/// 2. `Contents/Helpers/` inside the app bundle.
/// 3. Next to the command-line executable, then `../libexec/pinax/`.
/// 4. Homebrew, under `/opt/homebrew` and then `/usr/local`.
///
/// When none is found, the compressor falls back to built-in encoding where
/// supported.
enum ExternalTool: String, CaseIterable, Sendable {
  case cjpeg
  case jpegoptim
  case oxipng
  case pngquant
  case cwebp

  var environmentKey: String {
    switch self {
    case .cjpeg: return "PINAX_CJPEG"
    case .jpegoptim: return "PINAX_JPEGOPTIM"
    case .oxipng: return "PINAX_OXIPNG"
    case .pngquant: return "PINAX_PNGQUANT"
    case .cwebp: return "PINAX_CWEBP"
    }
  }

  var homebrewPaths: [String] {
    switch self {
    case .cjpeg:
      // mozjpeg is keg-only: it would shadow the system's libjpeg tools.
      return ["/opt/homebrew/opt/mozjpeg/bin/cjpeg", "/usr/local/opt/mozjpeg/bin/cjpeg"]
    case .jpegoptim, .oxipng, .pngquant, .cwebp:
      return ["/opt/homebrew/bin/\(rawValue)", "/usr/local/bin/\(rawValue)"]
    }
  }

  /// Where this tool is for this process, looked up once.
  var location: URL? {
    switch self {
    case .cjpeg: return Self.cjpegLocation
    case .jpegoptim: return Self.jpegoptimLocation
    case .oxipng: return Self.oxipngLocation
    case .pngquant: return Self.pngquantLocation
    case .cwebp: return Self.cwebpLocation
    }
  }

  private static let cjpegLocation = ExternalTool.cjpeg.locate()
  private static let jpegoptimLocation = ExternalTool.jpegoptim.locate()
  private static let oxipngLocation = ExternalTool.oxipng.locate()
  private static let pngquantLocation = ExternalTool.pngquant.locate()
  private static let cwebpLocation = ExternalTool.cwebp.locate()

  /// The first executable in the search order, or nil.
  func locate(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    bundleURL: URL = Bundle.main.bundleURL,
    executableURL: URL? = Bundle.main.executableURL,
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> URL? {
    if let path = environment[environmentKey], !path.isEmpty {
      return isExecutable(path) ? URL(fileURLWithPath: path) : nil
    }
    for path in candidatePaths(bundleURL: bundleURL, executableURL: executableURL)
    where isExecutable(path) {
      return URL(fileURLWithPath: path)
    }
    return nil
  }

  /// Steps 2–4 of the search order.
  func candidatePaths(bundleURL: URL, executableURL: URL?) -> [String] {
    var paths: [String] = []
    if bundleURL.pathExtension == "app" {
      paths.append(
        bundleURL.appendingPathComponent("Contents/Helpers/\(rawValue)").path)
    }
    if let executable = executableURL?.resolvingSymlinksInPath() {
      let folder = executable.deletingLastPathComponent()
      paths.append(folder.appendingPathComponent(rawValue).path)
      paths.append(
        folder.deletingLastPathComponent()
          .appendingPathComponent("libexec/pinax/\(rawValue)").standardizedFileURL.path)
    }
    return paths + homebrewPaths
  }
}

/// Runs an external encoder: bytes in on stdin, bytes out on stdout. Each
/// run takes a slot in its `Lane`, which limits how many run at once in the
/// whole process, whoever asks (uploads, Optimize, local compression); a
/// caller over the limit waits for a slot.
///
/// The calling thread does all the work: it starts the process with
/// `posix_spawn` and moves stdin, stdout and stderr through one `poll`
/// loop, so a run needs no other thread that a busy pool could hold back.
enum ExternalProcess {
  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  /// The two lanes are independent: a full one does not hold up the other.
  enum Lane {
    /// Encoders that need much memory or use several threads themselves.
    case general
    /// `jpegoptim`, which is single-threaded and works on the compressed
    /// bytes, so more of it can run.
    case jpegoptim

    var maximumConcurrent: Int {
      switch self {
      case .general: return 2
      case .jpegoptim: return 4
      }
    }
  }

  /// A run that takes longer is stopped and counts as failed.
  static let timeout: TimeInterval = 120

  private static let generalSlots = DispatchSemaphore(value: Lane.general.maximumConcurrent)
  private static let jpegoptimSlots = DispatchSemaphore(value: Lane.jpegoptim.maximumConcurrent)

  /// Runs `executable` with `arguments`, feeding stdin from `input`, which
  /// calls its argument with each chunk in turn and stops when that returns
  /// false. Returns stdout when the process exits with status 0.
  static func run(
    _ executable: URL,
    arguments: [String],
    lane: Lane = .general,
    timeout: TimeInterval = timeout,
    input: (_ write: (UnsafeRawBufferPointer) -> Bool) -> Void
  ) -> Result<Data, Failure> {
    let slots =
      switch lane {
      case .general: generalSlots
      case .jpegoptim: jpegoptimSlots
      }
    slots.wait()
    defer { slots.signal() }

    var pipes: [Int32] = []
    defer { pipes.forEach { if $0 >= 0 { close($0) } } }
    func makePipe() -> (read: Int32, write: Int32)? {
      var fds: [Int32] = [-1, -1]
      guard pipe(&fds) == 0 else { return nil }
      pipes += fds
      for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
      return (fds[0], fds[1])
    }
    guard let stdin = makePipe(), let stdout = makePipe(), let stderr = makePipe() else {
      return .failure(Failure(description: "could not make pipes"))
    }
    func closeOwn(_ fd: Int32) {
      close(fd)
      if let index = pipes.firstIndex(of: fd) { pipes[index] = -1 }
    }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, stdin.read, 0)
    posix_spawn_file_actions_adddup2(&actions, stdout.write, 1)
    posix_spawn_file_actions_adddup2(&actions, stderr.write, 2)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // Only 0, 1 and 2 reach the child; everything else open here closes.
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

    let argv: [UnsafeMutablePointer<CChar>?] =
      ([executable.path] + arguments).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let spawned = posix_spawn(&pid, executable.path, &actions, &attributes, argv, environ)
    guard spawned == 0 else {
      return .failure(Failure(description: "could not start: \(String(cString: strerror(spawned)))"))
    }
    closeOwn(stdin.read)
    closeOwn(stdout.write)
    closeOwn(stderr.write)

    // A process that exits early must not take this one down with SIGPIPE.
    _ = fcntl(stdin.write, F_SETNOSIGPIPE, 1)
    for fd in [stdin.write, stdout.read, stderr.read] {
      _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    var io = PipeLoop(
      stdout: stdout.read, stderr: stderr.read, deadline: Date().addingTimeInterval(timeout))
    var inputFailed = false
    input { chunk in
      guard !inputFailed else { return false }
      if !io.write(chunk, to: stdin.write) { inputFailed = true }
      return !inputFailed
    }
    closeOwn(stdin.write)
    io.drain()

    if io.timedOut { kill(pid, SIGKILL) }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}

    if io.timedOut {
      return .failure(Failure(description: "took longer than \(Int(timeout)) s"))
    }
    // WIFSIGNALED / WEXITSTATUS, which Swift does not import.
    let signal = status & 0x7F
    if signal != 0 {
      return .failure(Failure(description: "stopped by signal \(signal)"))
    }
    let exitStatus = (status >> 8) & 0xFF
    guard exitStatus == 0 else {
      let message = String(decoding: io.error.prefix(300), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return .failure(Failure(description: "exit status \(exitStatus): \(message)"))
    }
    return .success(io.output)
  }

  /// Reads stdout and stderr while stdin is written, so no pipe fills up
  /// and stalls the process.
  private struct PipeLoop {
    var stdout: Int32
    var stderr: Int32
    let deadline: Date
    var output = Data()
    var error = Data()
    var timedOut = false
    private var buffer = [UInt8](repeating: 0, count: 1 << 16)

    init(stdout: Int32, stderr: Int32, deadline: Date) {
      self.stdout = stdout
      self.stderr = stderr
      self.deadline = deadline
    }

    /// Writes all of `chunk` to `fd`, reading the outputs meanwhile. False
    /// when the process stopped reading or the time ran out.
    mutating func write(_ chunk: UnsafeRawBufferPointer, to fd: Int32) -> Bool {
      var offset = 0
      while offset < chunk.count {
        let written = Darwin.write(fd, chunk.baseAddress! + offset, chunk.count - offset)
        if written > 0 {
          offset += written
          continue
        }
        if written < 0 && errno != EAGAIN && errno != EINTR { return false }
        guard wait(for: fd) else { return false }
      }
      return true
    }

    /// Reads until both outputs are closed.
    mutating func drain() {
      while stdout >= 0 || stderr >= 0 {
        guard wait(for: nil) else { return }
      }
    }

    /// Polls the outputs and `writable`, reads whatever is ready, and
    /// returns when `writable` can take more or an output has news. False
    /// when the time ran out.
    private mutating func wait(for writable: Int32?) -> Bool {
      var fds: [pollfd] = []
      if let writable { fds.append(pollfd(fd: writable, events: Int16(POLLOUT), revents: 0)) }
      for fd in [stdout, stderr] where fd >= 0 {
        fds.append(pollfd(fd: fd, events: Int16(POLLIN), revents: 0))
      }
      let remaining = deadline.timeIntervalSinceNow
      guard remaining > 0 else {
        timedOut = true
        return false
      }
      let ready = poll(&fds, nfds_t(fds.count), Int32(min(remaining * 1000, 60_000)) + 1)
      if ready < 0 { return errno == EINTR }
      for entry in fds where entry.revents != 0 && entry.fd != writable {
        read(entry.fd)
      }
      return true
    }

    private mutating func read(_ fd: Int32) {
      while true {
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
          if fd == stdout {
            output.append(contentsOf: buffer[0..<count])
          } else {
            error.append(contentsOf: buffer[0..<count])
          }
          continue
        }
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
        // End of file, or an error: either way this output is done.
        if fd == stdout { stdout = -1 } else { stderr = -1 }
        return
      }
    }
  }
}

/// Logs why the compressor fell back to ImageIO: once per tool and reason
/// in a process, so a batch of hundreds does not repeat it.
enum EncoderLog {
  private static let logger = Logger(subsystem: "app.pinax", category: "compression")
  private static let lock = NSLock()
  nonisolated(unsafe) private static var logged: Set<String> = []

  /// `reason` is short and fixed, such as `failed`; `detail` says more
  /// about the first time it happened.
  static func fallback(_ tool: ExternalTool, _ reason: String, detail: String = "") {
    let key = "\(tool.rawValue): \(reason)"
    let isNew = lock.withLock { logged.insert(key).inserted }
    if isNew {
      logger.notice(
        "\(tool.rawValue, privacy: .public) \(reason, privacy: .public), using the built-in encoder: \(detail, privacy: .public)"
      )
    }
  }
}

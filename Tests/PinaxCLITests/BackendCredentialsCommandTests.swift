import Darwin
import Foundation
import Testing

@Suite(.timeLimit(.minutes(2))) struct BackendCredentialsCommandTests {
  private final class BundleToken {}

  private struct PTYResult {
    let status: Int32
    let transcript: String
    let accessKeyEchoEnabled: Bool
    let secretEchoDisabled: Bool
  }

  private func runSetCredentialsOnPTY(
    accessKeyID: String,
    secretAccessKey: String
  ) throws -> PTYResult {
    let (_, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }

    var masterFD: Int32 = -1
    var slaveFD: Int32 = -1
    guard openpty(&masterFD, &slaveFD, nil, nil, nil) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer {
      if masterFD >= 0 { close(masterFD) }
      if slaveFD >= 0 { close(slaveFD) }
    }

    let process = Process()
    process.executableURL = Bundle(for: BundleToken.self).bundleURL
      .deletingLastPathComponent().appendingPathComponent("pinax")
    process.arguments = ["backend", "set-credentials", "--slug", "r2"]
    process.environment = [
      "PATH": "/usr/bin:/bin",
      "HOME": directory.path,
      "PINAX_DB": directory.appendingPathComponent("catalog.sqlite").path,
    ]
    let slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: false)
    process.standardInput = slaveHandle
    process.standardOutput = slaveHandle
    process.standardError = slaveHandle
    try process.run()
    close(slaveFD)
    slaveFD = -1

    let flags = fcntl(masterFD, F_GETFL)
    _ = fcntl(masterFD, F_SETFL, flags | O_NONBLOCK)

    var transcript = ""
    let deadline = Date().addingTimeInterval(5)

    func readAvailable() -> Bool {
      var pfd = pollfd(fd: masterFD, events: Int16(POLLIN), revents: 0)
      let ready = poll(&pfd, 1, 50)
      if ready > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(masterFD, &buffer, buffer.count)
        if count > 0 {
          transcript += String(decoding: buffer[..<count], as: UTF8.self)
          return true
        }
        return false
      }
      if (pfd.revents & Int16(POLLHUP)) != 0 {
        return false
      }
      return true
    }

    func writeAll(_ text: String) {
      let bytes = Array(text.utf8)
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < bytes.count {
          let written = write(masterFD, base.advanced(by: offset), bytes.count - offset)
          if written > 0 {
            offset += written
          } else {
            break
          }
        }
      }
    }

    func echoEnabled() -> Bool {
      var settings = termios()
      guard tcgetattr(masterFD, &settings) == 0 else { return false }
      return (settings.c_lflag & tcflag_t(ECHO)) != 0
    }

    while !transcript.contains("Access key ID: ") && Date() < deadline {
      if !readAvailable() { break }
    }
    let accessKeyEchoEnabled = echoEnabled()
    writeAll(accessKeyID + "\n")

    while !transcript.contains("Secret access key: ") && Date() < deadline {
      if !readAvailable() { break }
    }
    while echoEnabled() && Date() < deadline {
      _ = readAvailable()
      usleep(10_000)
    }
    let secretEchoDisabled = !echoEnabled()
    writeAll(secretAccessKey + "\n")

    while Date() < deadline {
      if !readAvailable() { break }
      if !process.isRunning {
        // Drain any trailing output after process exit.
        while readAvailable() && Date() < deadline {
          var pfd = pollfd(fd: masterFD, events: Int16(POLLIN), revents: 0)
          if poll(&pfd, 1, 20) <= 0 || (pfd.revents & Int16(POLLIN)) == 0 { break }
        }
        break
      }
    }

    process.waitUntilExit()
    return PTYResult(
      status: process.terminationStatus,
      transcript: transcript,
      accessKeyEchoEnabled: accessKeyEchoEnabled,
      secretEchoDisabled: secretEchoDisabled
    )
  }

  @Test("CLI prompts Access key ID with echo enabled and keeps Secret access key hidden")
  func accessKeyEchoesAndSecretStaysHidden() throws {
    let visibleAccessKey = "AKIA-VISIBLE-TEST-KEY"
    let first = try runSetCredentialsOnPTY(
      accessKeyID: visibleAccessKey,
      secretAccessKey: ""
    )
    #expect(first.status == 78)
    #expect(first.accessKeyEchoEnabled)
    #expect(first.secretEchoDisabled)
    #expect(first.transcript.contains("Access key ID: "))
    #expect(first.transcript.contains(visibleAccessKey))
    #expect(first.transcript.contains("Secret access key: "))
    #expect(first.transcript.contains("Credentials must not be empty."))

    let hiddenSecret = "SENTINEL-HIDDEN-CLI-SECRET"
    let second = try runSetCredentialsOnPTY(
      accessKeyID: "",
      secretAccessKey: hiddenSecret
    )
    #expect(second.status == 78)
    #expect(second.accessKeyEchoEnabled)
    #expect(second.secretEchoDisabled)
    #expect(second.transcript.contains("Secret access key: "))
    #expect(!second.transcript.contains(hiddenSecret))
    #expect(second.transcript.contains("Credentials must not be empty."))
  }
}

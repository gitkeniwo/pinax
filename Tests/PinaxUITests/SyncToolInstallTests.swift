import Foundation
@testable import PinaxUI
import Testing

/// The tool the app carries, in folders of its own. Its tools are small
/// programs compiled here, with a build number linked in as the real one has.
@Suite struct SyncToolInstallTests {
  private let root: URL
  private let installed: URL
  private let carried: URL

  init() throws {
    root = FileManager.default.temporaryDirectory.appending(path: "tool-\(UUID().uuidString)")
    installed = root.appending(path: "bin/pinax-sync")
    carried = root.appending(path: "app/pinax-sync")
    for folder in [installed, carried].map({ $0.deletingLastPathComponent() }) {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  private var tool: SyncToolProcess { SyncToolProcess(executable: installed, bundled: carried) }

  private func build(_ url: URL, version: String?) throws {
    let folder = url.deletingLastPathComponent()
    let source = folder.appending(path: "tool.c")
    try "int main(void) { return 0; }".write(to: source, atomically: true, encoding: .utf8)
    var arguments = ["clang", source.path, "-o", url.path]
    if let version {
      let plist = folder.appending(path: "info.plist")
      try PropertyListSerialization.data(
        fromPropertyList: ["CFBundleVersion": version], format: .xml, options: 0
      ).write(to: plist)
      arguments += ["-Wl,-sectcreate,__TEXT,__info_plist,\(plist.path)"]
    }
    let compiler = Process()
    compiler.executableURL = URL(filePath: "/usr/bin/xcrun")
    compiler.arguments = arguments
    try compiler.run()
    compiler.waitUntilExit()
    try #require(compiler.terminationStatus == 0)
  }

  private func bytes(_ url: URL) throws -> Data { try Data(contentsOf: url) }

  @Test("Install copies the carried tool as it is")
  func install() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try build(carried, version: "12")
    #expect(tool.isBundled && tool.canInstall && !tool.isInstalled)
    #expect(try await tool.install().status == 0)
    #expect(try bytes(installed) == bytes(carried))
    #expect(SyncToolProcess.version(of: installed) == .build(12))
    let permissions = try FileManager.default.attributesOfItem(atPath: installed.path)
    #expect(permissions[.posixPermissions] as? Int == 0o755)
    // Nothing is left beside it.
    let folder = installed.deletingLastPathComponent()
    #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".") })
  }

  @Test("An older tool is replaced, one without a number too", arguments: ["11", nil])
  func update(old: String?) async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try build(carried, version: "12")
    try build(installed, version: old)
    #expect(tool.canInstall)
    try await tool.updateIfOlder()
    #expect(try bytes(installed) == bytes(carried))
    #expect(!tool.canInstall)
  }

  @Test("A tool as new, newer, or with a number that cannot be read stays", arguments: ["12", "13", "1.2"])
  func noDowngrade(old: String) async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try build(carried, version: "12")
    try build(installed, version: old)
    let before = try bytes(installed)
    #expect(!tool.canInstall)
    try await tool.updateIfOlder()
    _ = try await tool.install()
    #expect(try bytes(installed) == before)
  }

  @Test("Updating installs nothing where there is no tool")
  func notInstalled() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try build(carried, version: "12")
    try await tool.updateIfOlder()
    #expect(!FileManager.default.fileExists(atPath: installed.path))
  }

  @Test("Without a carried tool nothing is updated, and installing needs the script")
  func noCarriedTool() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try build(installed, version: nil)
    let before = try bytes(installed)
    #expect(!tool.isBundled && !tool.canInstall)
    try await tool.updateIfOlder()
    #expect(try bytes(installed) == before)
    let script = root.appending(path: "install.sh")
    try "exit 0".write(to: script, atomically: true, encoding: .utf8)
    let scripted = SyncToolProcess(executable: installed, installer: script, bundled: carried)
    #expect(scripted.canInstall && !scripted.isBundled)
    #expect(try await scripted.install().status == 0)
  }

  @Test("A folder that cannot be written keeps the old tool, and the page offers the update")
  @MainActor
  func unwritable() async throws {
    let folder = installed.deletingLastPathComponent()
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
      try? FileManager.default.removeItem(at: root)
    }
    try build(carried, version: "12")
    try build(installed, version: "11")
    let before = try bytes(installed)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)

    let model = DevicesModel(tool: tool)
    await model.refresh()
    #expect(model.state == .outdatedTool && model.canInstall && model.isBundled)
    #expect(DevicesSummary(model).title == "Update the sync tool")
    #expect(DevicesSummary(model).subtitle.hasPrefix("Pinax could not write to "))
    await model.install()
    #expect(model.state == .outdatedTool && model.failure?.work == .installing)
    #expect(DevicesSummary(model).title == "Update the sync tool")
    #expect(try bytes(installed) == before)
    // Removed by hand, it is missing rather than old.
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    try FileManager.default.removeItem(at: installed)
    await model.refresh()
    #expect(model.state == .missingTool && model.updateProblem == nil)
  }
}

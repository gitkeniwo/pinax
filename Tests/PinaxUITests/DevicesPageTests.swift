import AppKit
@testable import PinaxUI
import SwiftUI
import Testing

/// Settings ▸ Devices in a window: what opens in the page stays in its column,
/// is scrolled to, and outlives everything but the window.
@MainActor
@Suite(.serialized) struct DevicesPageTests {
  private let width = DesignMetrics.settings.contentWidth

  private func model(
    phoneToken: [String: Any?]? = nil,
    pairResult: SyncToolOutput = SyncToolOutput(status: 0, output: #"{"code":"pinax-pair:1:abc"}"#)
  ) async -> DevicesModel {
    var fields: [String: Any?] = [
      "endpoint": "https://account.r2.cloudflarestorage.com", "keyHint": "7f51",
    ]
    if let phoneToken { fields["phoneToken"] = phoneToken }
    let status = FakeSyncTool.status(fields)
    let model = DevicesModel(
      tool: FakeSyncTool { call in
        switch call.arguments.first {
        case "status": status
        case "devices": FakeSyncTool.devices([[:]])
        case "pair": pairResult
        default: SyncToolOutput(status: 0, output: "Done.")
        }
      })
    await model.refresh()
    return model
  }

  private func scrollView(in view: NSView) -> NSScrollView? {
    (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
  }

  /// Until two looks in a row are alike, animations over.
  private func settled(_ scroll: NSScrollView) async throws -> NSRect {
    var last = NSRect.null
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(100))
      let now = scroll.documentVisibleRect.union(scroll.documentView?.frame ?? .zero)
      if now == last { break }
      last = now
    }
    return scroll.documentVisibleRect
  }

  @Test("Each thing that opens keeps the page's width and is scrolled to in the smallest window")
  func openings() async throws {
    let model = await model()
    let library = SyncLibrary(name: "Pinax", path: "/tmp/library/catalog.sqlite")
    let backend = BackendListRow(slug: "r2", kind: "s3", bucket: "images", urlPrefix: "")
    let host = NSHostingView(
      rootView: DevicesSettingsContent(model: model, openLibrary: library, backends: [backend]))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: DesignMetrics.settings.minHeight),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(300))
    let scroll = try #require(scrollView(in: host))
    let document = try #require(scroll.documentView)
    func isInColumn() -> Bool { document.frame.width == scroll.contentSize.width }

    let closed = document.frame.height
    model.selectedDeviceID = "phone"
    #expect(try await settled(scroll).minY <= 0)
    #expect(document.frame.height > closed && isInColumn())
    model.selectedDeviceID = nil
    _ = try await settled(scroll)
    #expect(document.frame.height == closed)

    model.beginPairing(backends: [backend])
    let form = try await settled(scroll).minY
    #expect(form > 0 && isInColumn())
    model.pairing?.accessKeyID = "phone-id"
    model.pairing?.secretAccessKey = "phone-secret"
    await model.pairing?.makeCode(listed: model.devices) { true }
    #expect(try await settled(scroll).minY == form)
    #expect(isInColumn())
    model.endPairing()
    _ = try await settled(scroll)
    #expect(document.frame.height == closed)

    model.beginTokenChange()
    #expect(try await settled(scroll).minY > form)
    #expect(isInColumn())
    model.close()
  }

  @Test("iPhone token inline form and saved-token failure card keep the page width and scroll")
  func savedPhoneTokenOpenings() async throws {
    let model = await model(
      phoneToken: ["state": "saved", "keyHint": "3f8a", "uploadKeyHint": "3f8a", "canEdit": true],
      pairResult: FakeSyncTool.refusal("Refused.", reason: "refused"))
    let library = SyncLibrary(name: "Pinax", path: "/tmp/library/catalog.sqlite")
    let backend = BackendListRow(slug: "r2", kind: "s3", bucket: "images", urlPrefix: "")
    let host = NSHostingView(
      rootView: DevicesSettingsContent(model: model, openLibrary: library, backends: [backend]))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: DesignMetrics.settings.minHeight),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(300))
    let scroll = try #require(scrollView(in: host))
    let document = try #require(scroll.documentView)
    func isInColumn() -> Bool { document.frame.width == scroll.contentSize.width }

    await model.pairWithSavedToken(backends: [backend]) { true }
    let failureY = try await settled(scroll).minY
    #expect(failureY > 0 && isInColumn())

    model.changeRefusedPhoneToken(backends: [backend])
    let tokenFormY = try await settled(scroll).minY
    #expect(tokenFormY > failureY && isInColumn())
    model.close()
  }

  @Test("Closing the settings window ends its forms")
  func windowCloses() async throws {
    var closed = 0
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled, .closable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: Color.clear.background(SettingsWindowChrome { closed += 1 }))
    window.orderFront(nil)
    try await Task.sleep(for: .milliseconds(200))
    #expect(closed == 0)
    window.close()
    #expect(closed == 1)
  }
}

import AppKit
import CatalogCore
import SwiftUI
@testable import PinaxUI
import Testing

@MainActor
@Suite struct MaintenanceTests {
  @Test("Production doctor detects credentials without exposing their secret")
  func productionReaderKeepsCredentialSecretOutOfReportAndView() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let reference = "backend.r2"
    let keychain = Keychain(service: "tech.gitkeniwo.pinax.tests.\(UUID())")
    let sentinel = "SENTINEL-DOCTOR-SECRET"
    try keychain.store(
      BackendCredentials(accessKeyID: "sentinel-access-key", secretAccessKey: sentinel),
      for: reference)
    defer { try? keychain.delete(for: reference) }

    let reader = CatalogMaintenanceReader(
      database: database,
      databaseURL: directory.appendingPathComponent("catalog.sqlite"),
      keychain: keychain)
    let report = try await reader.doctorReport()

    let credentialCheck = try #require(
      report.checks.first { $0.name == "backend-credentials" })
    #expect(credentialCheck.status == .pass)
    #expect(credentialCheck.detail == "All backend credentials are available.")
    for check in report.checks {
      #expect(check.name.contains(sentinel) == false)
      #expect(check.detail.contains(sentinel) == false)
    }

    let model = MaintenanceModel(reader: reader)
    await model.load()
    #expect(String(describing: model).contains(sentinel) == false)

    let host = NSHostingView(rootView: MaintenanceSettingsContent(model: model))
    host.frame = NSRect(x: 0, y: 0, width: 480, height: 470)
    host.layoutSubtreeIfNeeded()
    let text = renderedText(in: host)
    // The check in words; its id is the row's help tag.
    #expect(text.contains("Backend credentials"))
    #expect(text.contains(sentinel) == false)
  }

  @Test("Doctor renders each check and never publishes a credential value")
  func rendersChecksWithoutCredential() async throws {
    let sentinel = "SENTINEL-SECRET"
    let report = DoctorReport(checks: [
      DoctorCheck(name: "database-location", status: .pass, detail: "Location is safe"),
      DoctorCheck(name: "usage-scans", status: .warning, detail: "One project needs a scan"),
      DoctorCheck(name: "integrity-check", status: .failure, detail: "Integrity failed"),
    ])
    let reader = CredentialProbeMaintenanceReader(secret: sentinel, report: report)
    let model = MaintenanceModel(reader: reader)

    await model.load()

    #expect(reader.credentialChecks == 1)
    #expect(String(describing: model).contains(sentinel) == false)
    #expect(model.report == report)
    #expect(model.loadError == nil)

    let host = NSHostingView(rootView: MaintenanceSettingsContent(model: model))
    host.frame = NSRect(x: 0, y: 0, width: 480, height: 470)
    host.layoutSubtreeIfNeeded()
    let text = renderedText(in: host) + "\n" + accessibilityText(in: host)
    for expected in [
      "Database location", "Location is safe",
      "Usage scans", "One project needs a scan",
      "Integrity check", "Integrity failed",
    ] {
      #expect(text.contains(expected), "Missing rendered doctor text: \(expected)")
    }
    #expect(text.contains(sentinel) == false)
  }

  @Test("Maintenance no longer hosts Usage sync section")
  func maintenanceOmitsUsageSyncSection() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let report = DoctorReport(checks: [
      DoctorCheck(name: "database-location", status: .pass, detail: "Location is safe")
    ])
    let model = MaintenanceModel(reader: StaticMaintenanceReader(report: report))
    await model.load()
    let usageSync = UsageSyncModel(
      synchronizer: CatalogUsageSynchronizer(database: database), chooseSource: { nil })
    await usageSync.loadProjects()

    let content = MaintenanceSettingsContent(model: model, usageSync: usageSync)
    let titles = sectionTitles(in: content)
    #expect(Set(titles) == ["Checks", "Backup"])
    #expect(!titles.contains("Usage sync"))
    let rows = collectViews(content, as: SettingsRowLabel.self)
    #expect(!rows.contains { $0.title == "Usage document" })
    #expect(!rows.contains { $0.subtitle?.contains("Import usage recorded outside Pinax") == true })
  }

  private func sectionTitles(in root: Any) -> [String] {
    var titles: [String] = []
    var stack: [Any] = [root]
    while let value = stack.popLast() {
      if String(describing: type(of: value)).hasPrefix("SettingsSection<"),
        let title = Mirror(reflecting: value).descendant("title") as? String
      {
        titles.append(title)
      }
      if Swift.type(of: value) is AnyClass { continue }
      if let view = value as? any View, let body = viewBody(view) {
        stack.append(body)
      }
      stack.append(contentsOf: Mirror(reflecting: value).children.map(\.value))
    }
    return titles
  }

  private func viewBody<V: View>(_ view: V) -> Any? {
    guard String(reflecting: V.self).hasPrefix("PinaxUI."), V.Body.self != Never.self else {
      return nil
    }
    return view.body
  }

  @Test("Doctor usage-membership warning parses project slugs and jumps to Settings ▸ Projects")
  func usageMembershipWarningNavigation() async throws {
    let pass = DoctorCheck(
      name: "usage-membership", status: .pass,
      detail: "Every referenced asset is a member of its referencing project.")
    #expect(!DoctorCheckRow.showsUsageMembershipAction(pass))
    #expect(DoctorCheckRow.usageMembershipProjects(pass).isEmpty)
    #expect(DoctorCheckRow.usageMembershipTargetSlug(pass) == nil)

    let single = DoctorCheck(
      name: "usage-membership", status: .warning,
      detail:
        "Projects reference assets that are not members of the project; their manifests "
          + "omit these images while the site still uses them: astro: 3. Re-add membership to repair.")
    #expect(DoctorCheckRow.showsUsageMembershipAction(single))
    #expect(DoctorCheckRow.usageMembershipProjects(single) == ["astro"])
    #expect(DoctorCheckRow.usageMembershipTargetSlug(single) == "astro")

    let multiple = DoctorCheck(
      name: "usage-membership", status: .warning,
      detail:
        "Projects reference assets that are not members of the project; their manifests "
          + "omit these images while the site still uses them: astro: 3, blog: 1. Re-add membership to repair.")
    #expect(DoctorCheckRow.usageMembershipProjects(multiple) == ["astro", "blog"])
    #expect(DoctorCheckRow.usageMembershipTargetSlug(multiple) == nil)

    let unspecified = DoctorCheck(
      name: "usage-membership", status: .warning, detail: "Membership warning")
    #expect(DoctorCheckRow.showsUsageMembershipAction(unspecified))
    #expect(DoctorCheckRow.usageMembershipProjects(unspecified).isEmpty)
    #expect(DoctorCheckRow.usageMembershipTargetSlug(unspecified) == nil)

    // Wire through PinaxAppModel + MaintenanceSettingsPane for a single project and multiple projects.
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z", projectSlug: "blog")
    // Asset is in blog, not notes; add a usage reference from notes to trigger usage-membership for notes.
    let assetID = try #require(
      try await database.read { try Int64.fetchOne($0, sql: "SELECT id FROM asset LIMIT 1") })
    let notesID = try #require(
      try await database.read {
        try Int64.fetchOne($0, sql: "SELECT id FROM project WHERE slug = 'notes'")
      })
    let scanID = try await database.write { db -> Int64 in
      try db.execute(
        sql: """
          INSERT INTO scan (project_id, started_at, finished_at, found_count)
          VALUES (?, '2026-08-02T00:00:00Z', '2026-08-02T00:00:01Z', 1)
          """,
        arguments: [notesID])
      return db.lastInsertedRowID
    }
    try await database.write { db in
      try db.execute(
        sql: "UPDATE project SET last_scan_id = ? WHERE id = ?",
        arguments: [scanID, notesID])
      try db.execute(
        sql: """
          INSERT INTO usage
            (project_id, asset_id, raw_url, source_ref, kind, first_seen, last_seen, last_scan_id)
          VALUES
            (?, ?, 'https://img.example.com/blog/asset-0.png', 'notes/post.md', 'markdown',
             '2026-08-02T00:00:00Z', '2026-08-02T00:00:01Z', ?)
          """,
        arguments: [notesID, assetID, scanID])
    }

    let defaults = try #require(UserDefaults(suiteName: "pinaxui-maintenance-\(UUID().uuidString)"))
    let app = PinaxAppModel(dockIcon: inertDockIcon, defaults: defaults, databaseOpener: { database })
    await app.start()
    app.settingsTab = .maintenance
    let maintenance = try #require(app.maintenance)
    await maintenance.load()
    let check = try #require(maintenance.report?.checks.first { $0.name == "usage-membership" })
    #expect(check.status == .warning)
    #expect(DoctorCheckRow.usageMembershipTargetSlug(check) == "notes")

    let pane = MaintenanceSettingsPane(app: app)
    let content = try #require(
      collectViews(pane.body, as: MaintenanceSettingsContent.self).first)
    let membershipRow = DoctorCheckRow(
      check: check, usageSync: app.usageSync, openProjectSettings: content.openProjectSettings)
    let action = try #require(
      buttonAction(in: membershipRow.body) {
        String(describing: $0).contains("Open Project Settings…")
      })
    action()
    #expect(app.settingsTab == .projects)
    #expect(app.projectSettings?.requestedSlug == "notes")

    // Multiple projects: opens Projects pane without selecting a stale project.
    app.settingsTab = .maintenance
    let multiRow = DoctorCheckRow(
      check: multiple, usageSync: nil,
      openProjectSettings: { slug in
        if let slug {
          app.showProjectSettings(slug: slug)
        } else {
          app.projectSettings?.requestedSlug = nil
          app.settingsTab = .projects
        }
      })
    let multiAction = try #require(
      buttonAction(in: multiRow.body) { String(describing: $0).contains("Open Project Settings…") })
    multiAction()
    #expect(app.settingsTab == .projects)
    #expect(app.projectSettings?.requestedSlug == nil)
  }

  private func renderedText(in view: NSView) -> String {
    var values: [String] = []
    if let field = view as? NSTextField, !field.stringValue.isEmpty {
      values.append(field.stringValue)
    }
    for child in view.subviews {
      values.append(renderedText(in: child))
    }
    return values.joined(separator: "\n")
  }

  private func accessibilityText(in view: NSView) -> String {
    var values = [view.accessibilityLabel()].compactMap { $0 }
    for child in view.subviews {
      values.append(accessibilityText(in: child))
    }
    return values.joined(separator: "\n")
  }
}

private final class CredentialProbeMaintenanceReader: MaintenanceReading, @unchecked Sendable {
  let secret: String
  let report: DoctorReport
  private let lock = NSLock()
  private var checks = 0

  init(secret: String, report: DoctorReport) {
    self.secret = secret
    self.report = report
  }

  var credentialChecks: Int {
    lock.withLock { checks }
  }

  func doctorReport() async throws -> DoctorReport {
    let exists = credentialExists("backend.r2")
    #expect(exists)
    return report
  }

  private func credentialExists(_ reference: String) -> Bool {
    let loadedSecret = reference == "backend.r2" ? secret : nil
    lock.withLock { checks += 1 }
    return loadedSecret != nil
  }
}

private struct StaticMaintenanceReader: MaintenanceReading {
  let report: DoctorReport

  func doctorReport() async throws -> DoctorReport {
    report
  }
}

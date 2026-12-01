import AppKit
import CatalogCore
import Foundation
import GRDB
@testable import PinaxUI
import SwiftUI
import Testing

@Suite(.serialized) struct ActivityPanelModelTests {
  private static func seedApplyRun(
    in database: CatalogDatabasePool,
    optimized: Int = 91,
    skipped: Int = 8,
    failed: Int = 1,
    eventPairs: Int = 0
  ) throws -> Int64 {
    let params = OptimizeRunParams(
      backend: "pipeline", prefix: "media/", names: [], options: .default, sample: 50, seed: 1)
    let runID = try RunLog.start(
      kind: .optimize, backendID: nil, dryRun: false, fromRunID: nil, params: params, in: database)

    if eventPairs > 0 {
      try database.write { db in
        var seq = 1
        for idx in 1...eventPairs {
          let key = "media/2026/03/img-\(idx).jpg"
          let planned = RunEvent.objectPlanned(
            ObjectPlannedEvent(
              assetID: Int64(idx), key: key, etag: "\"e\(idx)\"",
              sha256Before: "before\(idx)", sha256After: "after\(idx)",
              bytesBefore: 2_000_000, bytesAfter: 500_000,
              widthBefore: 3000, heightBefore: 2000,
              widthAfter: 2048, heightAfter: 1365, sourceMime: "image/jpeg"))
          let committed = RunEvent.objectCommitted(
            ObjectCommittedEvent(
              assetID: Int64(idx), key: key,
              sha256Before: "before\(idx)", sha256After: "after\(idx)",
              bytesBefore: 2_000_000, bytesAfter: 500_000))
          for event in [planned, committed] {
            let data = try event.dataJSON()
            try db.execute(
              sql: "INSERT INTO run_event (run_id, seq, at, level, type, data) VALUES (?, ?, ?, ?, ?, ?)",
              arguments: [runID, seq, "2026-12-01T14:06:00Z", event.level.rawValue, event.type, data]
            )
            seq += 1
          }
        }
      }
    }

    let applyReport = OptimizeApplyReport(
      fromRunID: 1,
      params: params,
      limit: 100,
      originalsDir: "/tmp/originals",
      optimized: optimized,
      bytesBefore: 112_000_000,
      bytesAfter: 25_600_000,
      skipped: [
        OptimizeApplySkipReason.changedInBucket.rawValue: max(0, skipped - 2),
        OptimizeApplySkipReason.notSmaller.rawValue: min(2, skipped),
      ],
      failed: failed
    )
    var summary = RewriteRunSummary(errors: failed)
    summary.optimizeApply = applyReport
    try RunLog.finish(runID, state: .finished, summary: summary, in: database)
    return runID
  }

  @Test @MainActor func optimizeTalliesAndEventStyling() throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }

    let runID = try Self.seedApplyRun(in: database, optimized: 91, skipped: 8, failed: 1)
    let run = try #require(try RunLog.run(runID, in: database))
    let tallies = ActivityPanelModel.tallies(of: run)
    #expect(tallies.map(\.kind) == [.optimized, .skipped, .failed])
    #expect(tallies.map(\.count) == [91, 8, 1])

    let planned = RunEvent.objectPlanned(
      ObjectPlannedEvent(
        assetID: 1, key: "media/a.jpg", etag: "\"e\"",
        sha256Before: "a", sha256After: "b",
        bytesBefore: 1000, bytesAfter: 500,
        widthBefore: 2000, heightBefore: 1000,
        widthAfter: 1000, heightAfter: 500, sourceMime: "image/jpeg"))
    let failed = RunEvent.objectFailed(
      ObjectFailedEvent(assetID: 2, key: "media/b.jpg", bytesBefore: 2000, error: "HTTP 500"))
    #expect(ActivityPanelModel.isPlanned(planned))
    #expect(ActivityPanelModel.hasErrorDetail(failed))
  }

  @Test @MainActor func threeThousandEventRunOpensAndPaginatesQuickly() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }

    _ = try Self.seedApplyRun(
      in: database, optimized: 1_500, skipped: 0, failed: 0, eventPairs: 1_500)

    let model = ActivityPanelModel(reader: ReadOnlyCatalog(database: database))
    let clock = ContinuousClock()
    let elapsed = await clock.measure {
      await model.refresh()
      let sections = model.pagedEventSections
      for section in sections {
        for rec in section.records {
          _ = ActivityPanelModel.eventTime(rec.at)
        }
      }
      _ = model.pagedRawRows
    }

    #expect(model.events.count == 3_000)
    #expect(model.pagedEvents.count == ActivityPanelModel.eventPageSize)
    #expect(model.hasMoreEvents)
    #expect(model.remainingEventCount == 2_800)
    #expect(model.pagedRawRows.count == ActivityPanelModel.eventPageSize)
    #expect(model.hasMoreRawRows)

    model.loadMoreEvents()
    #expect(model.pagedEvents.count == ActivityPanelModel.eventPageSize * 2)

    // Opening and building the initial paged view for 3,000 events must stay well under 1 second.
    #expect(elapsed < .seconds(1), "3,000-event open + paged log build took \(elapsed)")
  }

  @Test @MainActor func longDetailRowFitsWithinContainerWithoutHorizontalOverflow() throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }

    let runID = try RunLog.start(
      kind: .doctor, backendID: nil, dryRun: false, fromRunID: nil,
      params: ActivityRunParams(subject: "catalog"), in: database)
    let longDetail =
      "/Users/example/Library/Application Support/Pinax/nested/very/long/path/to/catalog.sqlite — "
      + String(repeating: "usage-membership warning detail ", count: 8)
    let record = try RunLog.append(
      .maintenanceItem(
        MaintenanceItemEvent(
          verb: "Passed",
          object: "database-location",
          detail: longDetail,
          level: .info)),
      to: runID, in: database)

    let containerWidth: CGFloat = 360
    let host = NSHostingView(
      rootView: ActivityLogRow(record: record, selected: false)
        .padding(.horizontal, 8)
        .frame(width: containerWidth, height: 22))
    host.frame = NSRect(x: 0, y: 0, width: containerWidth, height: 22)
    host.layoutSubtreeIfNeeded()

    #expect(host.fittingSize.width <= containerWidth + 1)
    #expect(host.frame.width == containerWidth)
  }
}

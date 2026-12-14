import AppKit
import CatalogCore
import Combine
import Foundation
@testable import PinaxUI
import SwiftUI
import Testing

@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct BackendsLinkHealthTests {
  private actor StubProber: PublicLinkProbing {
    private var nextResult: PublicLinkCheckResult
    private var gated = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var probedURLs: [URL] = []

    init(_ result: PublicLinkCheckResult) {
      self.nextResult = result
    }

    func setResult(_ result: PublicLinkCheckResult) {
      nextResult = result
    }

    func setGated(_ value: Bool) {
      gated = value
    }

    func release() {
      gated = false
      let pending = waiters
      waiters.removeAll()
      for waiter in pending {
        waiter.resume()
      }
    }

    func probe(url: URL, testedKey: String?) async -> PublicLinkCheckResult {
      probedURLs.append(url)
      if gated {
        await withCheckedContinuation { continuation in
          waiters.append(continuation)
        }
      }
      return nextResult
    }
  }

  private struct StubBackendsReader: BackendsReading {
    let details: BackendDetails

    func backends() async throws -> [BackendListRow] {
      [
        BackendListRow(
          slug: details.slug,
          kind: details.kind,
          bucket: details.bucket,
          urlPrefix: details.urlPrefix
        )
      ]
    }

    func backend(slug: String) async throws -> BackendDetails {
      details
    }
  }

  private func sampleDetails(oldDomains: [String] = []) -> BackendDetails {
    BackendDetails(
      slug: "r2",
      kind: "s3",
      endpoint: "https://storage.example.com",
      bucket: "image-hosting",
      region: "auto",
      urlPrefix: "https://img.example.com",
      keychainReference: "backend.r2",
      credentialsConfigured: true,
      oldDomains: oldDomains
    )
  }

  @Test("All five states A-E produce exact copy and button states")
  func statesAtoEFormatting() {
    let fixedNow = Date(timeIntervalSince1970: 1_700_000_120)
    let twoMinutesAgo = fixedNow.addingTimeInterval(-120)

    // A. Not checked yet
    let stateA = BackendLinkCheckPresentation(
      state: .unchecked,
      host: "img.example.com",
      bucket: "image-hosting",
      backendSlug: "r2",
      canCheck: true,
      now: fixedNow
    )
    #expect(stateA.kind == .unchecked)
    #expect(stateA.title == "Public link not checked yet.")
    #expect(stateA.detailPrefix == nil)
    #expect(stateA.subtitle == nil)
    #expect(stateA.buttonTitle == "Check")
    #expect(!stateA.isButtonDisabled)

    // B. Checking
    let stateB = BackendLinkCheckPresentation(
      state: .checking,
      host: "img.example.com",
      bucket: "image-hosting",
      backendSlug: "r2",
      canCheck: true,
      now: fixedNow
    )
    #expect(stateB.kind == .checking)
    #expect(stateB.title == "Checking img.example.com…")
    #expect(stateB.buttonTitle == "Check")
    #expect(stateB.isButtonDisabled)

    // C. Opens (with sample key)
    let stateC = BackendLinkCheckPresentation(
      state: .checked(
        .reachable(latencyMs: 142, testedKey: "202611/hero-sunset-3fa9c2e1.jpg"),
        checkedAt: fixedNow
      ),
      host: "img.example.com",
      bucket: "image-hosting",
      backendSlug: "r2",
      canCheck: true,
      now: fixedNow
    )
    #expect(stateC.kind == .reachable(hasSampleKey: true))
    #expect(stateC.title == "Public link opens")
    #expect(stateC.detailPrefix == " · 142 ms · just now")
    #expect(stateC.subtitle == "Tested with 202611/hero-sunset-3fa9c2e1.jpg")
    #expect(stateC.buttonTitle == "Check")
    #expect(!stateC.isButtonDisabled)

    // D. Doesn't open
    let stateD = BackendLinkCheckPresentation(
      state: .checked(.unreachable(failure: .dnsFailed, testedKey: "202611/a.jpg"), checkedAt: twoMinutesAgo),
      host: "img.example.com",
      bucket: "image-hosting",
      backendSlug: "r2",
      canCheck: true,
      now: fixedNow
    )
    #expect(stateD.kind == .unreachable(.dnsFailed))
    #expect(stateD.title == "Can't resolve img.example.com")
    #expect(
      stateD.subtitle
        == "The domain may be suspended or its DNS isn't set up. Fix it at your registrar, or use Move to New Domain…. Checked 2 min ago."
    )
    #expect(stateD.buttonTitle == "Check Again")
    #expect(!stateD.isButtonDisabled)

    // E. Empty bucket (domain only)
    let stateE = BackendLinkCheckPresentation(
      state: .checked(.reachable(latencyMs: 96, testedKey: nil), checkedAt: fixedNow),
      host: "img.example.com",
      bucket: "image-hosting",
      backendSlug: "r2",
      canCheck: true,
      now: fixedNow
    )
    #expect(stateE.kind == .reachable(hasSampleKey: false))
    #expect(stateE.title == "Domain responds")
    #expect(stateE.detailPrefix == " · 96 ms · just now")
    #expect(stateE.subtitle == "No images yet, so only the domain was checked.")
    #expect(stateE.buttonTitle == "Check")
    #expect(!stateE.isButtonDisabled)
  }

  @Test("State D renders exact title and next-step message for all 6 failure kinds")
  func stateDSixErrorMessages() {
    let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
    let cases: [(PublicLinkFailureKind, String, String)] = [
      (
        .dnsFailed,
        "Can't resolve img.example.com",
        "The domain may be suspended or its DNS isn't set up. Fix it at your registrar, or use Move to New Domain…. Checked just now."
      ),
      (
        .http403,
        "HTTP 403 Forbidden",
        "The bucket isn't public on this domain. Turn on public access for image-hosting. Checked just now."
      ),
      (
        .http404,
        "HTTP 404 Not Found",
        "Nothing at this address. Check the URL prefix for r2. Checked just now."
      ),
      (
        .tlsError,
        "TLS error",
        "The certificate isn't valid for img.example.com. Checked just now."
      ),
      (
        .timedOut,
        "No response in 10 s",
        "img.example.com didn't answer. Try again later. Checked just now."
      ),
      (
        .http5xx(statusCode: 502, phrase: "Bad Gateway"),
        "HTTP 502 Bad Gateway",
        "The server in front of the bucket returned an error. Checked just now."
      ),
    ]

    for (failure, expectedTitle, expectedSubtitle) in cases {
      let presentation = BackendLinkCheckPresentation(
        state: .checked(.unreachable(failure: failure, testedKey: "a.jpg"), checkedAt: fixedNow),
        host: "img.example.com",
        bucket: "image-hosting",
        backendSlug: "r2",
        canCheck: true,
        now: fixedNow
      )
      #expect(presentation.title == expectedTitle)
      #expect(presentation.subtitle == expectedSubtitle)
    }
  }

  @Test("checkCurrentPublicLink updates shared linkHealth store and BackendsSettingsPane shows only Current row check")
  func checkCurrentPublicLinkUpdatesSharedStoreAndView() async throws {
    let prober = StubProber(.unreachable(failure: .http403, testedKey: "202611/latest.jpg"))
    await prober.setGated(true)
    let store = PublicLinkHealthStore(
      prober: prober,
      sampleKeyProvider: { slug in slug == "r2" ? "202611/latest.jpg" : nil }
    )
    let details = sampleDetails(oldDomains: ["https://cdn.example.net"])
    let model = BackendsModel(
      reader: StubBackendsReader(details: details),
      linkHealth: store
    )
    await model.load()

    var modelChangeCount = 0
    let cancellable = model.objectWillChange.sink { _ in
      modelChangeCount += 1
    }
    defer { cancellable.cancel() }

    // Only Current domain row gets a Public link check row; Old/Unused rows stay untouched
    let rows = model.domainRows
    #expect(rows.count == 2)
    #expect(rows.map(\.isCurrent) == [true, false])
    #expect(rows.map { BackendDomainsSection.showsPublicLinkCheck(for: $0) } == [true, false])

    let observedRow = ObservedBackendCurrentLinkCheckRow(
      details: details,
      host: "img.example.com",
      linkHealth: store
    ) {
      Task { await model.checkCurrentPublicLink() }
    }

    // Initial state A (.unchecked)
    let initialRow = observedRow.makeRow()
    #expect(initialRow.state == .unchecked)
    #expect(initialRow.presentation.title == "Public link not checked yet.")
    #expect(initialRow.presentation.buttonTitle == "Check")
    #expect(buttonIsEnabled(in: initialRow.body, label: { _ in true }) == true)

    // Start check -> state B (.checking)
    let changesBeforeCheck = modelChangeCount
    let checkTask = Task {
      await model.checkCurrentPublicLink()
    }
    await waitUntil { store.entry(forBackendSlug: "r2")?.state == .checking }
    #expect(modelChangeCount > changesBeforeCheck)
    let checkingRow = observedRow.makeRow()
    #expect(checkingRow.state == .checking)
    #expect(checkingRow.presentation.title == "Checking img.example.com…")
    #expect(buttonIsEnabled(in: checkingRow.body, label: { _ in true }) == false)

    // Finish check -> state D (.http403)
    await prober.release()
    await checkTask.value

    let entry = try #require(store.entry(forBackendSlug: "r2"))
    #expect(entry.state.result == .unreachable(failure: .http403, testedKey: "202611/latest.jpg"))
    #expect(await prober.probedURLs == [URL(string: "https://img.example.com/202611/latest.jpg")!])

    let failedRow = observedRow.makeRow()
    #expect(failedRow.state.result == .unreachable(failure: .http403, testedKey: "202611/latest.jpg"))
    #expect(failedRow.presentation.title == "HTTP 403 Forbidden")
    #expect(failedRow.presentation.buttonTitle == "Check Again")
    #expect(buttonIsEnabled(in: failedRow.body, label: { _ in true }) == true)

    // Subsequent reachable result updates the same Current row back to State C
    await prober.setResult(.reachable(latencyMs: 118, testedKey: "202611/latest.jpg"))
    await model.checkCurrentPublicLink()
    let recoveredRow = observedRow.makeRow()
    #expect(recoveredRow.state.result == .reachable(latencyMs: 118, testedKey: "202611/latest.jpg"))
    #expect(recoveredRow.presentation.title == "Public link opens")
    #expect(recoveredRow.presentation.subtitle == "Tested with 202611/latest.jpg")
    #expect(recoveredRow.presentation.buttonTitle == "Check")
    #expect(buttonIsEnabled(in: recoveredRow.body, label: { _ in true }) == true)
  }

  private func waitUntil(_ condition: @escaping () async -> Bool) async {
    for _ in 0..<200 {
      if await condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}

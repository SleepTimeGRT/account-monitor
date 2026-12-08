import Foundation
import MonitorCore
import XCTest
@testable import MonitorApp

@MainActor
final class CacheOnlyMonitorTests: XCTestCase {
    func testHostAccountsUseOnlyMatchingCachedObservations() async {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let usage = UsageSnapshot(windows: [.init(id: "session", title: "5 hours", usedPercent: 25)],
                                  observedAt: observedAt, source: "orca-cache", email: nil)
        let snapshot = OrcaSnapshot(
            accounts: [
                .init(id: "a", email: "one@example.test", needsSignIn: false, runtime: "host"),
                .init(id: "b", email: "", needsSignIn: true, runtime: "host"),
                .init(id: "c", email: "remote@example.test", needsSignIn: false, runtime: "remote")
            ],
            usageByAccountID: ["a": usage, "c": usage], systemUsage: nil, selectedAccountID: "a",
            warnings: []
        )
        let requests = RequestCounter()
        let model = MonitorModel(orcaExecutable: "/fixture/orca", readSnapshot: { _ in snapshot },
                                 requestSnapshot: { _ in await requests.record(); return snapshot },
                                 now: { observedAt })

        await model.refreshAutomatically()

        XCTAssertEqual(model.rows.count, 2)
        XCTAssertEqual(model.selectedAccount?.usage?.observedAt, observedAt)
        XCTAssertEqual(model.selectedAccount?.usage?.windows.first?.remainingPercent, 75)
        XCTAssertTrue(model.selectedAccount?.quotaNeedsRefresh(at: observedAt + 601) == true)
        XCTAssertEqual(model.selectedAccount?.chromeEmail, "one@example.test")
        XCTAssertNil(model.rows.last?.chromeEmail)
        XCTAssertNil(model.rows.last?.usage)
        let requestCount = await requests.count
        XCTAssertEqual(requestCount, 0)
    }

    func testAutomaticRequestsOnLaunchAndWhenStaleWithCooldown() async {
        let originalDate = Date(timeIntervalSince1970: 1_800_000_000)
        var currentDate = originalDate
        let usage = UsageSnapshot(windows: [.init(id: "session", title: "5 hours", usedPercent: 25)],
                                  observedAt: originalDate, source: "orca-cache")
        let snapshot = OrcaSnapshot(accounts: [], usageByAccountID: [:], systemUsage: usage,
                                    selectedAccountID: nil, warnings: [])
        let requests = RequestCounter()
        let model = MonitorModel(
            orcaExecutable: "/fixture/orca", readSnapshot: { _ in snapshot },
            requestSnapshot: { _ in await requests.record(); throw URLError(.timedOut) },
            now: { currentDate }
        )

        await model.refreshAutomatically(onLaunch: true)
        currentDate = originalDate + 301
        await model.refreshAutomatically()
        currentDate = originalDate + 601
        await model.refreshAutomatically()
        currentDate = originalDate + 602
        await model.refreshAutomatically()
        let automaticCount = await requests.count
        XCTAssertEqual(automaticCount, 2)

        await model.requestOrcaRefresh()
        let totalCount = await requests.count
        XCTAssertEqual(totalCount, 3)
        XCTAssertEqual(model.selectedAccount?.usage?.observedAt, originalDate)
        XCTAssertNotNil(model.notice)
    }

    func testCacheFailureDoesNotPublishAccountDetailsFromErrors() async {
        struct SensitiveError: LocalizedError {
            var errorDescription: String? { "raw runtime reply" }
        }
        let model = MonitorModel(orcaExecutable: "/fixture/orca", readSnapshot: { _ in throw SensitiveError() })

        await model.refreshAutomatically()

        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertNotNil(model.notice)
        XCTAssertFalse(model.notice?.contains("raw runtime reply") == true)
        XCTAssertNil(model.lastCheckedAt)
    }
}

private actor RequestCounter {
    private(set) var count = 0

    func record() { count += 1 }
}
